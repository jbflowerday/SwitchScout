import Foundation
import AppKit

/// A complete snapshot of one port test.
struct TestRecord: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var label = ""
    var interface = ""
    var interfaceName = ""
    var link = LinkStatus()
    var switchInfo: SwitchInfo?
    var stp: [STPInfo] = []
    var observedTags: [Int] = []
    var ip = IPConfig()
    var dhcp: DHCPInfo?
    var dhcpTiming: DHCPTiming?
    var dhcpServers: [DHCPServerSeen]?
    var pings: [PingResult] = []
    var dns: [DNSServerResult] = []
    var publicIP = PublicIPResult()
    var speed: SpeedtestResult?

    var warnings: [String] { Warnings.list(self) }

    /// DHCP servers that answered besides the one that issued the Mac's lease.
    var additionalDHCPServers: [DHCPServerSeen] {
        guard let all = dhcpServers else { return [] }
        if let leaseServer = dhcp?.server { return all.filter { $0.serverID != leaseServer } }
        return all.count > 1 ? all : []
    }
    var title: String { label.isEmpty ? (switchInfo.map { "\($0.systemName ?? "?") \($0.portID ?? "")" } ?? interfaceName) : label }
}

// MARK: - Store

@MainActor
final class HistoryStore: ObservableObject {
    @Published var records: [TestRecord] = []
    private var persistent = true

    private let url: URL = {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("SwitchScout", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("history.json")
        // Carry over results saved before the app was renamed from "Ethernet Tester".
        let legacy = support.appendingPathComponent("EthernetTester/history.json")
        if !fm.fileExists(atPath: file.path), fm.fileExists(atPath: legacy.path) {
            try? fm.copyItem(at: legacy, to: file)
        }
        return file
    }()

    /// In-memory store for demo mode: never reads or writes the real history file.
    init(demoRecords: [TestRecord]) {
        persistent = false
        records = demoRecords
    }

    init() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: url), let r = try? dec.decode([TestRecord].self, from: d) { records = r }
    }

    func add(_ r: TestRecord) { records.insert(r, at: 0); persist() }
    func delete(_ ids: Set<UUID>) { records.removeAll { ids.contains($0.id) }; persist() }
    func setLabel(_ id: UUID, _ label: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].label = label
        persist()
    }

    private func persist() {
        guard persistent else { return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        if let d = try? enc.encode(records) { try? d.write(to: url, options: .atomic) }
    }
}

// MARK: - Report text

enum Report {
    static func text(_ r: TestRecord) -> String {
        var lines: [String] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { lines.append("\(k): \(v)") } }
        func section(_ t: String) { lines.append("\n[\(t)]") }

        lines.append("SwitchScout report — \(r.date.formatted(date: .abbreviated, time: .standard))")
        add("Label", r.label)
        add("Interface", r.interfaceName)
        let warnings = r.warnings
        if !warnings.isEmpty {
            section("Warnings")
            for w in warnings { lines.append("! \(w)") }
        }

        section("Link")
        add("Status", r.link.active ? "Up" : "Down")
        add("Speed / duplex", r.link.media)
        add("Auto-negotiation", r.link.autoselect ? "Enabled" : "Manual")
        add("MTU", r.link.mtu.map(String.init))
        add("MAC", r.link.mac)

        section("Switch")
        if let s = r.switchInfo {
            add("Protocol", s.protocolName)
            add("Untagged VLAN", s.untaggedVLAN.map(String.init))
            add("Tagged VLANs", s.taggedVLANs.map { v in v.name.map { "\(v.id) (\($0))" } ?? "\(v.id)" }.joined(separator: ", "))
            add("Voice VLAN", s.voiceVLAN.map(String.init))
            add("Switch port", s.portID)
            add("Port description", s.portDescription)
            add("Hostname", s.systemName)
            add("Management IP", s.managementAddresses.joined(separator: ", "))
            add("Chassis ID", s.chassisID)
            add("Description", s.systemDescription)
            add("Platform", s.platform)
            if let sup = s.autoNegSupported, let en = s.autoNegEnabled {
                add("Auto-negotiation", "\(sup ? "supported" : "not supported"), \(en ? "enabled" : "disabled")")
            }
            add("Negotiated", s.operationalMAU ?? s.duplex)
            add("Max frame size", s.maxFrameSize.map(String.init))
            add("PoE", s.poe)
        } else {
            lines.append("No LLDP/CDP data")
        }
        if !r.observedTags.isEmpty { add("802.1Q tags seen", r.observedTags.map(String.init).joined(separator: ", ")) }

        if !r.stp.isEmpty {
            section("Spanning tree")
            for s in r.stp {
                lines.append("\(s.protocolName)\(s.vlan.map { " VLAN \($0)" } ?? ""): root \(s.rootID), cost \(s.rootPathCost), "
                             + "switch \(s.bridgeID) port \(s.portID)\(s.portRole.map { ", \($0)" } ?? "")\(s.topologyChange ? ", TOPOLOGY CHANGE" : "")")
            }
        }

        section("IP")
        for a in r.ip.ipv4 { add("IPv4", "\(a.address)/\(a.prefix) (mask \(a.netmask))") }
        for a in r.ip.ipv6 { add("IPv6", "\(a.address)/\(a.prefix) [\(a.scope)]") }
        add("Gateway", r.ip.gateway4)
        add("IPv6 gateway", r.ip.gateway6)
        add("DNS", r.ip.dnsServers.joined(separator: ", "))
        add("Search domains", r.ip.searchDomains.joined(separator: ", "))

        section("DHCP")
        if let d = r.dhcp {
            add("Server", d.server)
            add("Domain", d.domain)
            add("Lease", d.leaseSeconds.map { NetworkInfo.formatDuration($0) })
            add("Lease start", d.leaseStart)
            add("Lease expires", d.leaseExpires)
            for o in d.options { lines.append("  \(o.name): \(o.value)") }
        } else {
            lines.append("No DHCP lease")
        }
        if let t = r.dhcpTiming { add("Time to address", t.seconds.map { String(format: "%.1f s", $0) } ?? "none") }
        for s in r.additionalDHCPServers { add("! Additional DHCP server", "\(s.name) (\(s.serverMAC)) offered \(s.offeredIP)") }

        if !r.dns.isEmpty {
            section("DNS")
            for s in r.dns {
                lines.append("\(s.server) (\(s.source)): " + (s.allOK ? String(format: "OK, avg %.0f ms", s.avgMs ?? 0)
                    : s.lookups.filter { !$0.ok }.map { "\($0.name) \($0.status)" }.joined(separator: ", ")))
            }
        }

        section("Ping")
        for p in r.pings {
            lines.append("\(p.label) \(p.target): " + (p.ok
                ? String(format: "%d/%d, avg %.1f ms, loss %.0f%%", p.received, p.sent, p.avg ?? 0, p.lossPercent)
                : (p.error ?? "failed")))
        }

        section("Internet")
        add("Public IPv4", r.publicIP.ipv4)
        add("Public IPv6", r.publicIP.ipv6)
        add("ISP", r.publicIP.isp)
        add("Location", r.publicIP.location)
        if let s = r.speed {
            add("Download", String(format: "%.1f Mbps", s.downloadMbps))
            add("Upload", String(format: "%.1f Mbps", s.uploadMbps))
            add("Idle latency", s.idleLatencyMs.map { String(format: "%.1f ms", $0) })
        }
        return lines.joined(separator: "\n")
    }

    // MARK: CSV

    static func csv(_ records: [TestRecord]) -> String {
        let header = ["Date", "Label", "Warnings", "Interface", "Switch", "Switch port", "Port description",
                      "Untagged VLAN", "Tagged VLANs", "Voice VLAN", "Management IP", "Mac link", "Switch negotiated",
                      "IPv4", "Gateway", "DNS", "DHCP server", "DHCP seconds",
                      "Gateway ping ms", "Public IPv4", "Download Mbps", "Upload Mbps", "STP root"]
        let iso = ISO8601DateFormatter()
        let rows = records.map { r -> [String] in
            let s = r.switchInfo
            return [
                iso.string(from: r.date), r.label, r.warnings.joined(separator: "; "),
                r.interfaceName, s?.systemName ?? "", s?.portID ?? "", s?.portDescription ?? "",
                s?.untaggedVLAN.map(String.init) ?? "", s?.taggedVLANs.map { String($0.id) }.joined(separator: " ") ?? "",
                s?.voiceVLAN.map(String.init) ?? "", s?.managementAddresses.first ?? "",
                r.link.active ? (r.link.media ?? "up") : "down", s?.operationalMAU ?? s?.duplex ?? "",
                r.ip.ipv4.first.map { "\($0.address)/\($0.prefix)" } ?? "", r.ip.gateway4 ?? "",
                r.ip.dnsServers.joined(separator: " "), r.dhcp?.server ?? "",
                r.dhcpTiming?.seconds.map { String(format: "%.1f", $0) } ?? "",
                r.pings.first { $0.label == "Gateway" }?.avg.map { String(format: "%.1f", $0) } ?? "",
                r.publicIP.ipv4 ?? "",
                r.speed.map { String(format: "%.1f", $0.downloadMbps) } ?? "",
                r.speed.map { String(format: "%.1f", $0.uploadMbps) } ?? "",
                r.stp.first?.rootID ?? "",
            ]
        }
        func esc(_ s: String) -> String {
            s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        return ([header] + rows).map { $0.map(esc).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    // MARK: PDF

    @MainActor
    static func writePDF(_ records: [TestRecord], to url: URL) {
        let body = NSMutableAttributedString()
        let mono = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        let bold = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)
        let title = NSFont.systemFont(ofSize: 14, weight: .semibold)
        for (i, r) in records.enumerated() {
            if i > 0 { body.append(NSAttributedString(string: "\n\n" + String(repeating: "─", count: 90) + "\n\n", attributes: [.font: mono])) }
            body.append(NSAttributedString(string: "\(r.title)\n", attributes: [.font: title]))
            for line in text(r).split(separator: "\n", omittingEmptySubsequences: false) {
                let isHeading = line.hasPrefix("[") || line.hasPrefix("!")
                body.append(NSAttributedString(string: line + "\n", attributes: [.font: isHeading ? bold : mono]))
            }
        }

        let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
        info.jobDisposition = .save
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        tv.isVerticallyResizable = true
        tv.textContainer?.widthTracksTextView = true
        tv.textStorage?.setAttributedString(body)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        tv.sizeToFit()

        let op = NSPrintOperation(view: tv, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.run()
    }
}
