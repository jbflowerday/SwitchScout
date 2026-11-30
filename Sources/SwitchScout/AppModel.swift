import Foundation
import SwiftUI
import AppKit

enum Phase: Equatable {
    case idle, running, done, failed(String)
    var isRunning: Bool { self == .running }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var interfaces: [NetInterface] = []
    @Published var selected: String = "" {
        didSet {
            guard oldValue != selected else { return }
            resetResults()
            dhcpTiming = nil
            link = LinkStatus()
            linkKnown = false
            startDiscovery()
            Task { await refreshLink(forceMedia: true) }
        }
    }
    @AppStorage("autoRunOnLinkUp") var autoRunOnLinkUp = true
    @AppStorage("autoSave") var autoSave = true
    @AppStorage("showMenuBar") var showMenuBar = true
    @Published var portLabel = ""
    @Published var lastSaved: Date?

    /// `--demo` fills the UI with sample data (used for README screenshots) and touches no real network.
    static let isDemo = CommandLine.arguments.contains("--demo")
    let history = AppModel.isDemo ? HistoryStore(demoRecords: []) : HistoryStore()

    @Published var link = LinkStatus()

    // Switch discovery runs continuously while an interface is selected.
    @Published var discoveryPhase: Phase = .idle
    @Published var listeningSince = Date()
    @Published var lastHeard: Date?
    @Published var lldpInfo: SwitchInfo?
    @Published var cdpInfo: SwitchInfo?
    @Published var stpByVLAN: [Int: STPInfo] = [:]
    @Published var observedTags: [Int] = []
    @Published var permissionDenied = false

    /// LLDP is the primary source; CDP fills any gaps.
    var switchInfo: SwitchInfo? {
        switch (lldpInfo, cdpInfo) {
        case (var l?, let c?): l.fillGaps(from: c); l.protocolName = "LLDP + CDP"; return l
        case (let l?, nil): return l
        case (nil, let c?): return c
        default: return nil
        }
    }

    /// IEEE (untagged) BPDU first, then PVST+ per VLAN.
    var stp: [STPInfo] { stpByVLAN.values.sorted { $0.key < $1.key } }

    @Published var ipPhase: Phase = .idle
    @Published var ip = IPConfig()
    @Published var dhcp: DHCPInfo?
    @Published var dhcpTiming: DHCPTiming?
    @Published var dhcpTimingRunning = false
    /// Every DHCP server that answered a probe discover (nil = not probed yet).
    @Published var dhcpServers: [DHCPServerSeen]?

    @Published var dnsPhase: Phase = .idle
    @Published var dns: [DNSServerResult] = []
    @Published var customDNSName = ""

    @Published var pingPhase: Phase = .idle
    @Published var pings: [PingResult] = []
    @Published var customPingTarget = ""

    @Published var publicPhase: Phase = .idle
    @Published var publicIP = PublicIPResult()

    @Published var speedPhase: Phase = .idle
    @Published var speed: SpeedtestResult?

    @Published var runningAll = false

    private var capture: DiscoveryCapture?
    private var pollTask: Task<Void, Never>?
    private var autoSaveTask: Task<Void, Never>?
    private var tick = 0
    /// False until the first link reading after selecting an interface (that isn't a "plug-in" event).
    private var linkKnown = false

    init() {
        if Self.isDemo { loadDemo(); return }
        reloadInterfaces()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                await self?.pollLink()
            }
        }
    }

    // MARK: Interfaces & link

    func reloadInterfaces() {
        interfaces = NetworkInfo.interfaces()
        guard !interfaces.contains(where: { $0.bsdName == selected }) else { return }
        pickBestInterface()
    }

    /// Selects the best available interface when the current one is missing.
    private func pickBestInterface() {
        Task {
            // Interfaces are sorted wired-first, so this picks wired with link, then Wi-Fi with link.
            for i in interfaces {
                if await NetworkInfo.linkStatus(i.bsdName).active { selected = i.bsdName; return }
            }
            selected = interfaces.first(where: \.isWired)?.bsdName ?? interfaces.first?.bsdName ?? "en0"
        }
    }

    /// Fast (4 Hz) carrier check so DHCP timing starts close to the real link-up moment;
    /// full ifconfig details are refreshed on change and every few seconds.
    private func pollLink() async {
        guard !Self.isDemo else { return }
        tick += 1
        if tick % 8 == 0 { checkInterfaces() }   // every 2 s
        let fast = NetworkInfo.linkActive(selected)
        if let fast, fast != link.active {
            await refreshLink(forceMedia: true, fastActive: fast)
        } else if tick % 12 == 0 {
            await refreshLink(forceMedia: true)
        }
    }

    /// Picks up network adapters plugged in or removed while the app is running.
    private func checkInterfaces() {
        let new = NetworkInfo.interfaces()
        guard new != interfaces else { return }
        let old = interfaces
        interfaces = new
        if !new.contains(where: { $0.bsdName == selected }) {
            // The selected adapter was unplugged.
            pickBestInterface()
            return
        }
        let selectedIsWired = new.first { $0.bsdName == selected }?.isWired ?? false
        if let pick = Self.interfaceToSelect(old: old, new: new,
                                             selectedHasWiredLink: selectedIsWired && link.active) {
            selected = pick
        }
    }

    /// A newly plugged-in wired adapter is selected automatically, unless the app is
    /// already on a wired adapter that has link (so a working test isn't interrupted).
    nonisolated static func interfaceToSelect(old: [NetInterface], new: [NetInterface],
                                              selectedHasWiredLink: Bool) -> String? {
        guard !old.isEmpty, !selectedHasWiredLink else { return nil }
        return new.first { $0.isWired && !old.contains($0) }?.bsdName
    }

    func refreshLink(forceMedia: Bool = false, fastActive: Bool? = nil) async {
        guard !Self.isDemo else { return }
        guard !selected.isEmpty else { return }
        let iface = selected
        let upAt = Date()
        var new = await NetworkInfo.linkStatus(iface)
        guard iface == selected else { return }
        if let fastActive { new.active = fastActive }
        guard linkKnown else {
            // Just switched interface: nothing was plugged in, so there's no DHCP time to measure.
            linkKnown = true
            link = new
            if new.active, autoRunOnLinkUp { runAll() }
            return
        }
        let cameUp = !link.active && new.active
        link = new
        guard cameUp else { return }

        // New connection, possibly a different switch port: start everything fresh.
        resetResults()
        startDiscovery()
        Task {
            await measureDHCP(iface: iface, since: upAt)
            if autoRunOnLinkUp, link.active, iface == selected { runAll() }
        }
    }

    /// Time from link up until a usable (non-169.254) IPv4 address appears.
    private func measureDHCP(iface: String, since start: Date) async {
        dhcpTiming = nil
        dhcpTimingRunning = true
        defer { dhcpTimingRunning = false }
        // Addresses still present from before the link came up would give a false 0 s; ignore them briefly.
        let stale = Set(NetworkInfo.ipv4Addresses(iface))
        while Date().timeIntervalSince(start) < 30 {
            guard iface == selected, link.active else { return }
            let addrs = NetworkInfo.ipv4Addresses(iface)
            if let good = addrs.first(where: { !$0.hasPrefix("169.254.") }),
               !stale.contains(good) || Date().timeIntervalSince(start) > 1.5 {
                dhcpTiming = DHCPTiming(seconds: Date().timeIntervalSince(start))
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let selfAssigned = NetworkInfo.ipv4Addresses(iface).contains { $0.hasPrefix("169.254.") }
        dhcpTiming = DHCPTiming(seconds: nil, selfAssigned: selfAssigned, timedOut: true)
    }

    private func resetResults() {
        ip = IPConfig(); dhcp = nil; ipPhase = .idle
        dns = []; dnsPhase = .idle
        dhcpServers = nil
        pings = []; pingPhase = .idle
        publicIP = PublicIPResult(); publicPhase = .idle
        speed = nil; speedPhase = .idle
        lastSaved = nil
        autoSaveTask?.cancel()
    }

    // MARK: Run all

    func runAll() {
        guard !Self.isDemo else { return }
        if capture == nil { startDiscovery() }
        runningAll = true
        Task {
            await runIP()
            async let p: Void = runPings()
            async let pub: Void = runPublicIP()
            async let d: Void = runDNS()
            async let servers: Void = runDHCPServerProbe()
            _ = await (p, pub, d, servers)
            runningAll = false
            if autoSave { scheduleAutoSave() }
        }
    }

    /// Saves once switch details have arrived (or after waiting ~70 s for them).
    private func scheduleAutoSave() {
        autoSaveTask?.cancel()
        let iface = selected
        autoSaveTask = Task {
            while switchInfo == nil, Date().timeIntervalSince(listeningSince) < 70 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled || iface != selected { return }
            }
            if !Task.isCancelled, iface == selected { saveRecord() }
        }
    }

    // MARK: Discovery

    /// (Re)starts continuous LLDP/CDP/STP listening on the selected interface, clearing old results.
    func startDiscovery() {
        guard !Self.isDemo else { return }
        capture?.stop()
        lldpInfo = nil
        cdpInfo = nil
        stpByVLAN = [:]
        lastHeard = nil
        observedTags = []
        permissionDenied = false
        guard !selected.isEmpty else { capture = nil; discoveryPhase = .idle; return }
        discoveryPhase = .running
        listeningSince = Date()
        let cap = DiscoveryCapture()
        capture = cap
        cap.start(interface: selected) { [weak self] event in
            Task { @MainActor in self?.handle(event, from: cap) }
        }
    }

    private func handle(_ event: DiscoveryCapture.Event, from cap: DiscoveryCapture) {
        guard cap === capture else { return }
        switch event {
        case .discovered(let info):
            if info.protocolName == "CDP" { cdpInfo = info } else { lldpInfo = info }
            lastHeard = Date()
        case .stp(let s):
            stpByVLAN[s.key] = s
        case .vlanTag(let v):
            if !observedTags.contains(v) { observedTags.append(v); observedTags.sort() }
        case .failed(let msg, let denied):
            capture = nil
            permissionDenied = denied
            discoveryPhase = .failed(denied ? "No permission to capture packets (BPF)." : msg)
        case .finished:
            break
        }
    }

    func grantCaptureAccess() {
        Task {
            if let err = await DiscoveryCapture.grantCaptureAccess() {
                discoveryPhase = .failed(err)
            } else {
                startDiscovery()
            }
        }
    }

    // MARK: Individual tests

    func runIP() async {
        ipPhase = .running
        let iface = selected
        async let c = NetworkInfo.ipConfig(iface)
        async let d = NetworkInfo.dhcp(iface)
        let (cfg, dh) = await (c, d)
        guard iface == selected else { return }
        ip = cfg
        dhcp = dh
        ipPhase = .done
    }

    /// Broadcasts a DHCP discover (no lease taken) to find any extra DHCP servers on the port.
    func runDHCPServerProbe() async {
        guard link.active, let mac = link.mac else { return }
        let iface = selected
        let r = await DHCPProbe.servers(interface: iface, mac: mac)
        guard iface == selected else { return }
        dhcpServers = r
    }

    var additionalDHCPServers: [DHCPServerSeen] { currentRecord().additionalDHCPServers }

    func runDNS() async {
        dnsPhase = .running
        let iface = selected
        var servers: [(String, String)] = ip.dnsServers.map { ($0, "Configured") }
        for s in dhcp?.dns ?? [] where !servers.contains(where: { $0.0 == s }) { servers.append((s, "DHCP")) }
        if !servers.contains(where: { $0.0 == "1.1.1.1" }) { servers.append(("1.1.1.1", "Reference")) }
        let custom = customDNSName.trimmingCharacters(in: .whitespaces)
        let source = ip.ipv4.first { !$0.address.hasPrefix("169.254.") }?.address
        let r = await Diagnostics.dnsTest(servers: servers, customName: custom.isEmpty ? nil : custom, sourceIP: source)
        guard iface == selected else { return }
        dns = r
        dnsPhase = .done
    }

    func runPings() async {
        pingPhase = .running
        let iface = selected
        var targets: [(String, String)] = []
        if let gw = ip.gateway4 ?? dhcp?.routers.first { targets.append(("Gateway", gw)) }
        if let dns = ip.dnsServers.first(where: { !$0.contains(":") }) { targets.append(("DNS server", dns)) }
        targets.append(("Cloudflare", "1.1.1.1"))
        targets.append(("Google", "8.8.8.8"))
        targets.append(("DNS lookup", "apple.com"))
        if ip.ipv6.contains(where: { $0.scope == "global" }) { targets.append(("IPv6 Google", "2001:4860:4860::8888")) }
        let custom = customPingTarget.trimmingCharacters(in: .whitespaces)
        if !custom.isEmpty { targets.append(("Custom", custom)) }

        pings = targets.map { PingResult(label: $0.0, target: $0.1) }
        await withTaskGroup(of: PingResult.self) { group in
            for (label, target) in targets {
                group.addTask { await Diagnostics.ping(label: label, target: target, iface: iface) }
            }
            for await r in group {
                guard iface == selected else { continue }
                if let i = pings.firstIndex(where: { $0.id == r.id }) { pings[i] = r }
            }
        }
        if iface == selected { pingPhase = .done }
    }

    func runPublicIP() async {
        publicPhase = .running
        let iface = selected
        let r = await Diagnostics.publicIP(iface: iface)
        guard iface == selected else { return }
        publicIP = r
        publicPhase = r.ipv4 == nil && r.ipv6 == nil ? .failed("Could not reach the internet") : .done
    }

    func runSpeedtest() {
        Task {
            speedPhase = .running
            let iface = selected
            do {
                let r = try await Diagnostics.speedtest(iface: iface)
                guard iface == selected else { return }
                speed = r
                speedPhase = .done
            } catch {
                speedPhase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Record, checks, report

    func currentRecord() -> TestRecord {
        let r = TestRecord(
            label: portLabel.trimmingCharacters(in: .whitespaces),
            interface: selected,
            interfaceName: interfaces.first { $0.bsdName == selected }?.label ?? selected,
            link: link, switchInfo: switchInfo, stp: stp, observedTags: observedTags,
            ip: ip, dhcp: dhcp, dhcpTiming: dhcpTiming, dhcpServers: dhcpServers,
            pings: pings, dns: dns, publicIP: publicIP, speed: speed)
        return r
    }

    var warnings: [String] { currentRecord().warnings }
    var hasResults: Bool { ipPhase == .done }

    func saveRecord() {
        history.add(currentRecord())
        lastSaved = Date()
    }

    func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Report.text(currentRecord()), forType: .string)
    }

    func autoNegSummary(_ s: SwitchInfo) -> String? {
        guard s.autoNegSupported != nil || s.autoNegEnabled != nil else { return nil }
        let sup = s.autoNegSupported == true ? "supported" : "not supported"
        let en = s.autoNegEnabled == true ? "enabled" : "disabled"
        return "\(sup), \(en)"
    }
}
