import SwiftUI

/// Dock icon behaviour. While the menu bar icon is enabled, the app lives in the menu bar:
/// the Dock icon appears only while the main window is open. With the menu bar icon off,
/// it's a normal Dock app.
@MainActor
enum DockMode {
    static let key = "showMenuBar"
    static var menuBarOnly: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static var mainWindowOpen = false

    /// Whether the main window is actually on screen (or minimised to the Dock),
    /// regardless of whether it ever became the active window.
    static var mainWindowVisible: Bool {
        NSApp.windows.contains { $0.title == "SwitchScout" && ($0.isVisible || $0.isMiniaturized) }
    }

    /// Re-check the main window and update the Dock icon if needed.
    static func refresh() {
        mainWindowOpen = mainWindowVisible
        apply()
    }

    static func apply(activate: Bool = false) {
        let policy: NSApplication.ActivationPolicy = (menuBarOnly && !mainWindowOpen) ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Changing policy can push our windows behind other apps; bring them back.
        if activate || policy == .regular { DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) } }
    }

}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        if DockMode.menuBarOnly { NSApp.setActivationPolicy(.accessory) }

        // Track the main window directly (SwiftUI doesn't report a closed Window scene as
        // disappeared). Decide from the window's visibility, not from it becoming key: macOS can
        // decline to activate the app, leaving the window open but never key.
        let isMain: (Notification) -> Bool = { ($0.object as? NSWindow)?.title == "SwitchScout" }
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { n in
                guard isMain(n) else { return }
                // Async so a closing window has finished closing before we look.
                DispatchQueue.main.async { MainActor.assumeIsolated { DockMode.refresh() } }
            }
        }
        // Safety net in case a window change slips past the notifications.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { DockMode.refresh() }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // macOS 14 has no launch-suppression API for scenes, so close the window it opened.
        if #unavailable(macOS 15), DockMode.menuBarOnly {
            for w in NSApp.windows where w.title == "SwitchScout" { w.close() }
        }
    }

    /// Opening the app again (Finder, Spotlight, Launchpad) while it's only in the menu bar shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { NotificationCenter.default.post(name: .openMainWindow, object: nil) }
        return false
    }

    /// Keep running in the menu bar after the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: "showMenuBar") as? Bool ?? true)
    }
}

/// Picks the app entry point: macOS 15+ can stop the main window opening at launch
/// with `defaultLaunchBehavior`; macOS 14 closes it in the app delegate instead.
@main
enum Launcher {
    static func main() {
        if #available(macOS 15.0, *) { SwitchScoutApp15.main() } else { SwitchScoutApp.main() }
    }
}

/// Scenes shared by both entry points.
@MainActor
enum Scenes {
    static func mainWindow(_ model: AppModel) -> some Scene {
        Window("SwitchScout", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 640)
        }
        .windowToolbarStyle(.unified(showsTitle: false))   // title is drawn in the toolbar instead
        .commands {
            CommandGroup(after: .newItem) {
                Button("Run All Tests") { model.runAll() }.keyboardShortcut("r")
                Button("Save Result") { model.saveRecord() }.keyboardShortcut("s")
                Button("Copy Report") { model.copyReport() }.keyboardShortcut("c", modifiers: [.command, .shift])
                OpenWindowButton(title: "History", id: "history").keyboardShortcut("y")
            }
        }
    }

    @SceneBuilder
    static func others(_ model: AppModel, showMenuBar: Binding<Bool>) -> some Scene {
        Window("History", id: "history") {
            HistoryView()
                .environmentObject(model)
                .environmentObject(model.history)
                .frame(minWidth: 820, minHeight: 420)
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }

        MenuBarExtra(isInserted: showMenuBar) {
            MenuBarView()
                .environmentObject(model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// macOS 14 entry point.
struct SwitchScoutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Scenes.mainWindow(model)
        Scenes.others(model, showMenuBar: $showMenuBar)
    }
}

/// macOS 15+ entry point: with the menu bar icon on, launch into the menu bar only.
@available(macOS 15.0, *)
struct SwitchScoutApp15: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Scenes.mainWindow(model)
            .defaultLaunchBehavior(showMenuBar ? .suppressed : .automatic)
        Scenes.others(model, showMenuBar: $showMenuBar)
    }
}

struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let id: String
    var body: some View {
        Button(title) { openWindow(id: id); NSApp.activate(ignoringOtherApps: true) }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SaveBar()
                SummaryStrip()
                // Fixed two-column layout: each card always stays in the same place,
                // and each column stacks tightly so short cards don't leave gaps.
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) {
                        SwitchCard()
                        LinkCard()
                        SpanningTreeCard()
                        DNSCard()
                        PingCard()
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    VStack(spacing: 16) {
                        IPCard()
                        DHCPCard()
                        InternetCard()
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            // Don't start with the cursor in the port label field.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                for w in NSApp.windows where w.identifier?.rawValue.hasPrefix("main") == true || w.title == "SwitchScout" {
                    w.initialFirstResponder = nil
                    w.makeFirstResponder(nil)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Interface", selection: $m.selected) {
                    ForEach(m.interfaces) { i in
                        Text(i.label).tag(i.bsdName)
                    }
                }
                .frame(minWidth: 240)
            }
            ToolbarItem(placement: .navigation) { LinkPill().padding(.leading, 8) }
            // Title centred in the gap between the link pill and the buttons:
            // equal flexible spaces either side keep it there at any window width.
            ToolbarItem(placement: .automatic) { Spacer() }
            ToolbarItem(placement: .automatic) { Text("SwitchScout").font(.headline).fixedSize() }
            ToolbarItem(placement: .automatic) { Spacer() }
            ToolbarItemGroup(placement: .automatic) {
                Button { m.reloadInterfaces() } label: { Label("Refresh interfaces", systemImage: "arrow.clockwise") }
                    .help("Refresh interface list")
                Button { openWindow(id: "history") } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    .help("Saved results (⌘Y)")
                Button { m.copyReport() } label: { Label("Copy Report", systemImage: "doc.on.doc") }
                    .help("Copy report to clipboard (⇧⌘C)")
                Button { m.saveRecord() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .help("Save this result to history (⌘S)")
                Button { m.runAll() } label: { Label("Run All", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .help("Run all tests (⌘R)")
            }
        }
    }
}

// MARK: - Header

struct LinkPill: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(m.link.active ? Color.green : Color.red).frame(width: 9, height: 9)
            Text(m.link.active ? (m.link.media ?? "Link up") : "No link")
                .font(.callout.monospaced())
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }
}

struct SummaryStrip: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let s = m.switchInfo
        HStack(spacing: 12) {
            Tile(title: "Untagged VLAN", value: s?.untaggedVLAN.map(String.init), icon: "tag")
            Tile(title: "Switch Port", value: s?.portID, icon: "cable.connector")
            Tile(title: "Switch", value: s?.systemName, icon: "server.rack")
            Tile(title: "IPv4", value: m.ip.ipv4.first.map { "\($0.address)/\($0.prefix)" }, icon: "network")
            Tile(title: "Download", value: m.speed.map { String(format: "%.0f Mbps", $0.downloadMbps) }, icon: "arrow.down.circle")
        }
    }
}

struct Tile: View {
    let title: String
    let value: String?
    let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—")
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Building blocks

struct Card<Content: View, Actions: View>: View {
    let title: String
    let icon: String
    let phase: Phase
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Spacer()
                PhaseBadge(phase: phase)
                actions
            }
            Divider()
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct PhaseBadge: View {
    let phase: Phase
    var body: some View {
        switch phase {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .idle: EmptyView()
        }
    }
}

struct Row: View {
    let label: String
    let value: String?
    var mono = true
    init(_ label: String, _ value: String?, mono: Bool = true) {
        self.label = label; self.value = value; self.mono = mono
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
            Text(value?.isEmpty == false ? value! : "—")
                .font(mono ? .body.monospaced() : .body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }
}

struct Note: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.callout).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Cards

struct SwitchCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "Switch (LLDP / CDP)", icon: "server.rack",
             phase: m.switchInfo != nil ? .done : m.discoveryPhase) {
            EmptyView()
        } content: {
            if m.discoveryPhase.isRunning {
                ListeningStatus()
            }
            if case .failed(let msg) = m.discoveryPhase {
                Note(text: msg, color: .orange)
                if m.permissionDenied {
                    Button("Grant Capture Access…") { m.grantCaptureAccess() }
                    Note(text: "Asks for your admin password and lets admin users read /dev/bpf* until the next restart.")
                }
            }
            if let s = m.switchInfo {
                let tagged = s.taggedVLANs
                Row("Protocol", s.protocolName, mono: false)
                Row("Untagged VLAN", s.untaggedVLAN.map(String.init))
                Row("Tagged VLANs", tagged.isEmpty ? nil : tagged.map { v in v.name.map { "\(v.id) (\($0))" } ?? "\(v.id)" }.joined(separator: ", "))
                if let v = s.voiceVLAN { Row("Voice VLAN", "\(v)") }
                Row("Switch Port", s.portID)
                Row("Port Description", s.portDescription)
                Row("Management IP", s.managementAddresses.joined(separator: "\n"))
                Row("Hostname", s.systemName)
                Row("Description", s.systemDescription, mono: false)
                if let p = s.platform { Row("Platform", p, mono: false) }
                Row("Auto-negotiation", m.autoNegSummary(s) ?? s.duplex, mono: false)
                if let mau = s.operationalMAU { Row("Negotiated", mau, mono: false) }
                if !s.autoNegAdvertised.isEmpty { Row("Advertised", s.autoNegAdvertised.joined(separator: ", "), mono: false) }
                if let mfs = s.maxFrameSize { Row("Max Frame Size", "\(mfs) bytes") }
                if let poe = s.poe { Row("PoE", poe, mono: false) }
                Row("Capabilities", s.enabledCapabilities.joined(separator: ", "), mono: false)
                Row("Chassis ID", s.chassisID)
                Row("Source MAC", s.sourceMAC)
            } else if !m.discoveryPhase.isRunning, m.discoveryPhase == .idle {
                Note(text: "Select an interface to start listening for the switch's LLDP/CDP advertisement.")
            }
            if !m.observedTags.isEmpty {
                Row("802.1Q tags seen", m.observedTags.map(String.init).joined(separator: ", "))
            }
        }
    }
}

struct LinkCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "Link", icon: "cable.connector.horizontal", phase: m.link.active ? .done : .idle) {
            EmptyView()
        } content: {
            Row("Status", m.link.active ? "Up" : "Down", mono: false)
            Row("Speed / Duplex", m.link.active ? m.link.media : nil)
            Row("Auto-negotiation", m.link.active ? (m.link.autoselect ? "Enabled (autoselect)" : "Manual / forced") : nil, mono: false)
            Row("MTU", m.link.mtu.map { "\($0) bytes" })
            Row("MAC Address", m.link.mac)
        }
    }
}

struct IPCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "IP Configuration", icon: "network", phase: m.ipPhase) {
            Button("Refresh") { Task { await m.runIP() } }
        } content: {
            Row("IPv4 Address", m.ip.ipv4.map { "\($0.address)/\($0.prefix)" }.joined(separator: "\n"))
            Row("Subnet Mask", m.ip.ipv4.first?.netmask ?? m.dhcp?.subnetMask)
            Row("Gateway", m.ip.gateway4 ?? m.dhcp?.routers.first)
            Row("IPv6 Addresses", m.ip.ipv6.map { "\($0.address)/\($0.prefix)  \($0.scope)" }.joined(separator: "\n"))
            Row("IPv6 Gateway", m.ip.gateway6)
            Row("DNS Servers", m.ip.dnsServers.joined(separator: "\n"))
            Row("Search Domains", m.ip.searchDomains.joined(separator: ", "))
            Row("MTU", m.link.mtu.map { "\($0) bytes" })
        }
    }
}

struct DHCPCard: View {
    @EnvironmentObject var m: AppModel
    @State private var showOptions = false
    var body: some View {
        Card(title: "DHCP", icon: "server.rack", phase: m.ipPhase) {
            EmptyView()
        } content: {
            let extra = m.additionalDHCPServers
            if !extra.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Additional DHCP Servers", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.semibold))
                    ForEach(extra, id: \.self) { s in
                        Text("\(s.name) (\(s.serverMAC)) offered \(s.offeredIP)")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if let d = m.dhcp {
                Row("Time to Address", m.dhcpTimingRunning ? "Measuring…" : m.dhcpTiming.map { t in
                    t.seconds.map { String(format: "%.1f s", $0) } ?? (t.selfAssigned ? "Self-assigned (169.254)" : "None in 30 s") } ?? "Replug cable to measure")
                Row("Assigned IP", d.assignedIP)
                Row("DHCP Server", d.server)
                Row("Domain", d.domain)
                Row("Subnet Mask", d.subnetMask)
                Row("Router", d.routers.joined(separator: ", "))
                Row("DNS", d.dns.joined(separator: ", "))
                Row("Lease Time", d.leaseSeconds.map { NetworkInfo.formatDuration($0) })
                Row("Renew (T1) / Rebind (T2)", [d.renewalT1, d.rebindT2].map { $0.map { NetworkInfo.formatDuration($0) } ?? "—" }.joined(separator: " / "))
                Row("Lease Obtained", d.leaseStart)
                Row("Lease Expires", d.leaseExpires)
                DisclosureGroup("All DHCP options (\(d.options.count))", isExpanded: $showOptions) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(d.options) { o in Row(o.name, o.value) }
                    }.padding(.top, 4)
                }
                if let v6 = d.dhcpv6 {
                    DisclosureGroup("DHCPv6 packet") {
                        Text(v6).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            } else if m.ipPhase == .done {
                Note(text: "No DHCP lease on this interface — address is static, link-local, or not configured.")
            } else {
                Note(text: "Run the tests to read the DHCP lease.")
            }
        }
    }
}

struct PingCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "ICMP Ping", icon: "dot.radiowaves.left.and.right", phase: m.pingPhase) {
            Button("Ping") { Task { await m.runPings() } }.disabled(m.pingPhase.isRunning)
        } content: {
            HStack {
                TextField("Custom host or IP", text: $m.customPingTarget)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await m.runPings() } }
            }
            if m.pings.isEmpty {
                Note(text: "Pings the gateway, DNS server and internet hosts out of the selected interface.")
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                if !m.pings.isEmpty {
                    GridRow {
                        Text("Target").foregroundStyle(.secondary)
                        Text("Loss").foregroundStyle(.secondary)
                        Text("Avg").foregroundStyle(.secondary)
                        Text("Min / Max").foregroundStyle(.secondary)
                    }.font(.caption)
                }
                ForEach(m.pings) { p in
                    GridRow {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(p.label)
                            Text(p.target).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if p.sent == 0 && p.error == nil {
                            ProgressView().controlSize(.small)
                            Text(""); Text("")
                        } else if let e = p.error, !p.ok {
                            Text("✕").foregroundStyle(.red)
                            Text(e).font(.caption).foregroundStyle(.red).gridCellColumns(2)
                        } else {
                            Text(String(format: "%.0f%%", p.lossPercent))
                                .foregroundStyle(p.lossPercent == 0 ? .green : (p.ok ? .orange : .red))
                            Text(p.avg.map { String(format: "%.1f ms", $0) } ?? "—").monospacedDigit()
                            Text(p.min.flatMap { mn in p.max.map { String(format: "%.1f / %.1f", mn, $0) } } ?? "—")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }
}

struct InternetCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "Internet", icon: "globe", phase: m.publicPhase) {
            Button("Check") { Task { await m.runPublicIP() } }
        } content: {
            Row("Public IPv4", m.publicIP.ipv4)
            Row("Public IPv6", m.publicIP.ipv6)
            Row("ISP", m.publicIP.isp, mono: false)
            Row("Location", m.publicIP.location, mono: false)
            if case .failed(let e) = m.publicPhase { Note(text: e, color: .orange) }

            Divider()
            HStack {
                Text("Speedtest").font(.subheadline.weight(.semibold))
                Spacer()
                PhaseBadge(phase: m.speedPhase)
                Button(m.speedPhase.isRunning ? "Running…" : "Run Speedtest") { m.runSpeedtest() }
                    .disabled(m.speedPhase.isRunning)
            }
            if m.speedPhase.isRunning {
                Note(text: "Measuring with Apple networkQuality (about 20 s)…")
            }
            if let s = m.speed {
                HStack(spacing: 12) {
                    Tile(title: "Download", value: String(format: "%.1f Mbps", s.downloadMbps), icon: "arrow.down")
                    Tile(title: "Upload", value: String(format: "%.1f Mbps", s.uploadMbps), icon: "arrow.up")
                }
                Row("Idle Latency", s.idleLatencyMs.map { String(format: "%.1f ms", $0) })
                Row("Responsiveness", s.responsivenessRPM.map { String(format: "%.0f RPM", $0) })
                Row("Server", s.server)
            }
            if case .failed(let e) = m.speedPhase { Note(text: e, color: .orange) }
        }
    }
}

/// Status line for the always-on LLDP/CDP capture.
struct ListeningStatus: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(m.link.active ? Color.green : Color.secondary).frame(width: 7, height: 7)
            Text(m.link.active ? "Listening for LLDP/CDP…" : "Waiting for link")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
