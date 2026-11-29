import SwiftUI
import UniformTypeIdentifiers

// MARK: - Save bar

struct SaveBar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let warnings = m.warnings
        HStack(alignment: .center, spacing: 12) {
            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).font(.callout)
                    }
                }
            }
            Spacer()
            TextField("Port label", text: $m.portLabel)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
            if let saved = m.lastSaved {
                Text("Saved \(saved.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if m.runningAll { ProgressView().controlSize(.small) }
            Button("Save Result") { m.saveRecord() }.disabled(!m.hasResults)
        }
    }
}

// MARK: - DNS

struct DNSCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Card(title: "DNS", icon: "character.book.closed", phase: m.dnsPhase) {
            Button("Test") { Task { await m.runDNS() } }.disabled(m.dnsPhase.isRunning)
        } content: {
            TextField("Internal name to compare across servers (split DNS)", text: $m.customDNSName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await m.runDNS() } }
            if m.dns.isEmpty {
                Note(text: "Times lookups of \(Diagnostics.dnsTestNames.joined(separator: ", ")) against each DNS server.")
            }
            ForEach(m.dns) { s in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: s.allOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(s.allOK ? .green : .red)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.server).font(.callout.monospaced()).textSelection(.enabled)
                        Text(s.source).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if s.allOK {
                        Text(s.avgMs.map { String(format: "%.0f ms avg", $0) } ?? "—").monospacedDigit()
                    } else {
                        Text(s.lookups.filter { !$0.ok }.map { "\($0.name): \($0.status)" }.joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                    }
                }
                .font(.callout)
            }
            let custom = m.customDNSName.trimmingCharacters(in: .whitespaces)
            if !custom.isEmpty, !m.dns.isEmpty {
                Divider()
                let answers = m.dns.map { s in (s.server, s.lookups.first { $0.name == custom }) }
                let distinct = Set(answers.compactMap { $0.1.map { $0.answers.sorted() } })
                Text(distinct.count > 1 ? "\(custom): servers give different answers (split DNS)" : "\(custom): all servers agree")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(distinct.count > 1 ? .orange : .secondary)
                ForEach(answers, id: \.0) { server, l in
                    Row(server, l.map { $0.ok ? $0.answers.joined(separator: ", ") : $0.status })
                }
            }
        }
    }
}

// MARK: - Spanning tree

struct SpanningTreeCard: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let list = m.stp
        Card(title: "Spanning Tree", icon: "point.3.connected.trianglepath.dotted", phase: list.isEmpty ? .idle : .done) {
            EmptyView()
        } content: {
            if list.isEmpty {
                Note(text: m.link.active ? "No BPDUs received yet (they arrive every ~2 s if STP is on; edge ports with BPDU filter send none)."
                                         : "Waiting for link")
            }
            ForEach(list, id: \.key) { s in
                VStack(alignment: .leading, spacing: 4) {
                    if list.count > 1 || s.vlan != nil {
                        Text("\(s.protocolName)\(s.vlan.map { " — VLAN \($0)" } ?? "")").font(.subheadline.weight(.semibold))
                    } else {
                        Row("Protocol", s.protocolName, mono: false)
                    }
                    Row("Root Bridge", s.rootID + (s.switchIsRoot ? "  (this switch)" : ""))
                    Row("Root Path Cost", "\(s.rootPathCost)")
                    Row("Switch Bridge ID", s.bridgeID)
                    Row("Switch Port ID", s.portID)
                    if let role = s.portRole {
                        Row("Switch Port Role", role + (s.forwarding == true ? ", forwarding" : (s.learning == true ? ", learning" : ", discarding")), mono: false)
                    }
                    if s.topologyChange { Row("Topology Change", "Yes — the network is reconverging", mono: false) }
                    Row("Timers", String(format: "hello %.0f s, max age %.0f s, fwd delay %.0f s", s.helloTime, s.maxAge, s.forwardDelay), mono: false)
                }
            }
        }
    }
}

// MARK: - Settings (expectations & preferences)

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Form {
            Section("Behaviour") {
                Toggle("Run all tests when a cable is plugged in", isOn: $m.autoRunOnLinkUp)
                Toggle("Save results to history automatically", isOn: $m.autoSave)
                Toggle("Show in menu bar (hide Dock icon when the window is closed)", isOn: $m.showMenuBar)
                    .onChange(of: m.showMenuBar) { _, _ in DockMode.apply(activate: true) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var store: HistoryStore
    @State private var selection = Set<UUID>()
    @State private var editingLabel = ""

    private var selected: [TestRecord] { store.records.filter { selection.contains($0.id) } }
    private var exportSet: [TestRecord] { selected.isEmpty ? store.records : selected }

    var body: some View {
        HSplitView {
            Table(store.records, selection: $selection) {
                TableColumn("") { r in
                    if !r.warnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(r.warnings.joined(separator: "\n"))
                    }
                }.width(20)
                TableColumn("Date") { r in Text(r.date.formatted(date: .abbreviated, time: .shortened)) }.width(min: 120, ideal: 140)
                TableColumn("Label") { r in Text(r.label.isEmpty ? "—" : r.label) }.width(min: 100, ideal: 160)
                TableColumn("Switch") { r in Text(r.switchInfo?.systemName ?? "—") }
                TableColumn("Port") { r in Text(r.switchInfo?.portID ?? "—") }
                TableColumn("VLAN") { r in Text(r.switchInfo?.untaggedVLAN.map(String.init) ?? "—") }.width(50)
                TableColumn("IPv4") { r in Text(r.ip.ipv4.first?.address ?? "—").monospaced() }
            }
            .frame(minWidth: 480)

            Group {
                if selected.count == 1, let r = selected.first {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Label", text: $editingLabel)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { store.setLabel(r.id, editingLabel) }
                            Button("Rename") { store.setLabel(r.id, editingLabel) }
                        }
                        ScrollView {
                            Text(Report.text(r))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .onAppear { editingLabel = r.label }
                    .onChange(of: r.id) { editingLabel = r.label }
                } else {
                    Text(store.records.isEmpty ? "No saved results yet.\nPress ⌘S in the main window to save one."
                         : selected.isEmpty ? "Select a result to see its report." : "\(selected.count) results selected")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup {
                Button { exportCSV() } label: { Label("Export CSV", systemImage: "tablecells") }
                    .help(selected.isEmpty ? "Export all results as CSV" : "Export selected results as CSV")
                    .disabled(store.records.isEmpty)
                Button { exportPDF() } label: { Label("Export PDF", systemImage: "doc.richtext") }
                    .help(selected.isEmpty ? "Export all results as PDF" : "Export selected results as PDF")
                    .disabled(store.records.isEmpty)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selected.map(Report.text).joined(separator: "\n\n"), forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .disabled(selected.isEmpty)
                Button(role: .destructive) { store.delete(selection); selection = [] } label: { Label("Delete", systemImage: "trash") }
                    .disabled(selection.isEmpty)
            }
        }
        .onDeleteCommand { store.delete(selection); selection = [] }
    }

    private func savePanel(_ name: String, _ type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }

    private var baseName: String { "SwitchScout Results \(Date().formatted(.iso8601.year().month().day()))" }

    private func exportCSV() {
        guard let url = savePanel(baseName + ".csv", .commaSeparatedText) else { return }
        try? Report.csv(exportSet).write(to: url, atomically: true, encoding: .utf8)
    }

    private func exportPDF() {
        guard let url = savePanel(baseName + ".pdf", .pdf) else { return }
        Report.writePDF(exportSet, to: url)
    }
}

// MARK: - Menu bar

extension Notification.Name {
    static let openMainWindow = Notification.Name("SwitchScout.openMainWindow")
}

struct MenuBarIcon: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let vlan = model.switchInfo?.untaggedVLAN
        HStack(spacing: 3) {
            Image(nsImage: EthernetIcon.image(active: model.link.active))
            if model.link.active, let vlan { Text("\(vlan)") }
        }
        // The menu bar label is always alive, so it handles "open the app again" requests.
        .onReceive(NotificationCenter.default.publisher(for: .openMainWindow)) { _ in
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let s = m.switchInfo
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(nsImage: EthernetIcon.image(active: m.link.active))
                Text(m.interfaces.first { $0.bsdName == m.selected }?.label ?? m.selected).font(.headline)
                Spacer()
                Circle().fill(m.link.active ? Color.green : Color.red).frame(width: 8, height: 8)
                Text(m.link.active ? "Link up" : "No link").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)

            Divider()

            // Stacked cards
            ScrollView {
                VStack(spacing: 10) {
                    let warnings = m.warnings
                    let extraDHCP = m.additionalDHCPServers
                    if !warnings.isEmpty || !extraDHCP.isEmpty {
                        MiniCard(title: "Warnings", icon: "exclamationmark.triangle.fill", tint: .orange) {
                            ForEach(warnings, id: \.self) { w in
                                Text(w).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(extraDHCP, id: \.self) { d in
                                Text("Additional DHCP server: \(d.name) offered \(d.offeredIP)")
                                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    MiniCard(title: "Switch", icon: "server.rack") {
                        if let s {
                            MiniRow("Untagged VLAN", s.untaggedVLAN.map(String.init))
                            MiniRow("Tagged VLANs", s.taggedVLANs.map { String($0.id) }.joined(separator: ", "))
                            if let v = s.voiceVLAN { MiniRow("Voice VLAN", "\(v)") }
                            MiniRow("Port", s.portID)
                            MiniRow("Description", s.portDescription)
                            MiniRow("Hostname", s.systemName)
                            MiniRow("Mgmt IP", s.managementAddresses.first)
                            MiniRow("Negotiated", s.operationalMAU ?? s.duplex, mono: false)
                        } else {
                            Text(m.link.active ? "Listening for LLDP/CDP…" : "Waiting for link")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    MiniCard(title: "IP", icon: "network") {
                        MiniRow("IPv4", m.ip.ipv4.first.map { "\($0.address)/\($0.prefix)" })
                        MiniRow("Gateway", m.ip.gateway4)
                        MiniRow("DNS", m.ip.dnsServers.joined(separator: ", "))
                        MiniRow("DHCP Server", m.dhcp?.server)
                        MiniRow("Time to Address", m.dhcpTiming?.seconds.map { String(format: "%.1f s", $0) })
                    }

                    MiniCard(title: "Link", icon: "cable.connector.horizontal") {
                        MiniRow("Speed / Duplex", m.link.active ? m.link.media : nil)
                        MiniRow("MTU", m.link.mtu.map(String.init))
                        MiniRow("MAC", m.link.mac)
                    }

                    if !m.pings.isEmpty {
                        MiniCard(title: "Ping", icon: "dot.radiowaves.left.and.right") {
                            ForEach(m.pings) { p in
                                MiniRow(p.label, p.ok ? String(format: "%.1f ms · %.0f%% loss", p.avg ?? 0, p.lossPercent)
                                                      : (p.sent == 0 && p.error == nil ? "…" : "No reply"))
                            }
                        }
                    }

                    MiniCard(title: "Internet", icon: "globe") {
                        MiniRow("Public IP", m.publicIP.ipv4 ?? m.publicIP.ipv6)
                        MiniRow("ISP", m.publicIP.isp, mono: false)
                        if let sp = m.speed {
                            MiniRow("Speed", String(format: "↓ %.0f  ↑ %.0f Mbps", sp.downloadMbps, sp.uploadMbps))
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 460)

            Divider()

            // Footer
            HStack {
                Button("Run All") { m.runAll() }
                Button("Save") { m.saveRecord() }.disabled(!m.hasResults)
                if m.runningAll { ProgressView().controlSize(.small) }
                Spacer()
                Button("Open Window") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: { Image(systemName: "gearshape") }
                    .help("Settings")
                Button("Quit") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 380)
    }
}

/// Compact card for the menu bar popover.
struct MiniCard<Content: View>: View {
    let title: String
    let icon: String
    var tint: Color = .primary
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

struct MiniRow: View {
    let label: String
    let value: String?
    var mono = true
    init(_ label: String, _ value: String?, mono: Bool = true) {
        self.label = label; self.value = value; self.mono = mono
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value?.isEmpty == false ? value! : "—")
                .font(mono ? .caption.monospaced() : .caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }
}
