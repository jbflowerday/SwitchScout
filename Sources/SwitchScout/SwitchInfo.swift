import Foundation

struct VLANEntry: Codable, Hashable, Identifiable {
    var id: Int
    var name: String?
}

/// Everything we learned about the upstream switch from one LLDP or CDP frame.
struct SwitchInfo: Codable, Hashable {
    var protocolName: String          // "LLDP" or "CDP"
    var sourceMAC: String
    var receivedAt = Date()

    var chassisID: String?
    var portID: String?
    var portDescription: String?
    var systemName: String?
    var systemDescription: String?
    var platform: String?
    var managementAddresses: [String] = []
    var capabilities: [String] = []
    var enabledCapabilities: [String] = []
    var ttl: Int?

    var untaggedVLAN: Int?
    var vlans: [VLANEntry] = []        // VLANs advertised on the port (LLDP 802.1 VLAN Name TLVs)
    var voiceVLAN: Int?

    var autoNegSupported: Bool?
    var autoNegEnabled: Bool?
    var autoNegAdvertised: [String] = []
    var operationalMAU: String?
    var duplex: String?
    var maxFrameSize: Int?
    var poe: String?

    /// VLANs other than the untagged/native one.
    var taggedVLANs: [VLANEntry] {
        var list = vlans.filter { $0.id != untaggedVLAN }
        if let v = voiceVLAN, v != untaggedVLAN, !list.contains(where: { $0.id == v }) {
            list.append(VLANEntry(id: v, name: "Voice"))
        }
        return list.sorted { $0.id < $1.id }
    }

    /// Merge fields from another frame (e.g. CDP after LLDP) without overwriting known values.
    mutating func fillGaps(from o: SwitchInfo) {
        chassisID = chassisID ?? o.chassisID
        portID = portID ?? o.portID
        portDescription = portDescription ?? o.portDescription
        systemName = systemName ?? o.systemName
        systemDescription = systemDescription ?? o.systemDescription
        platform = platform ?? o.platform
        if managementAddresses.isEmpty { managementAddresses = o.managementAddresses }
        if capabilities.isEmpty { capabilities = o.capabilities }
        if enabledCapabilities.isEmpty { enabledCapabilities = o.enabledCapabilities }
        untaggedVLAN = untaggedVLAN ?? o.untaggedVLAN
        if vlans.isEmpty { vlans = o.vlans }
        voiceVLAN = voiceVLAN ?? o.voiceVLAN
        autoNegSupported = autoNegSupported ?? o.autoNegSupported
        autoNegEnabled = autoNegEnabled ?? o.autoNegEnabled
        if autoNegAdvertised.isEmpty { autoNegAdvertised = o.autoNegAdvertised }
        operationalMAU = operationalMAU ?? o.operationalMAU
        duplex = duplex ?? o.duplex
        maxFrameSize = maxFrameSize ?? o.maxFrameSize
        poe = poe ?? o.poe
        if !protocolName.contains(o.protocolName) { protocolName += " + " + o.protocolName }
    }
}

// MARK: - Byte helpers

enum Bytes {
    static func u16(_ b: [UInt8], _ i: Int) -> Int {
        guard i + 1 < b.count else { return 0 }
        return Int(b[i]) << 8 | Int(b[i + 1])
    }
    static func u32(_ b: [UInt8], _ i: Int) -> Int {
        guard i + 3 < b.count else { return 0 }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }
    static func mac<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        b.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
    static func string<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        let s = String(decoding: Array(b), as: UTF8.self)
        return s.trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
    }
    static func ipv4<C: Collection>(_ b: C) -> String where C.Element == UInt8 {
        b.map(String.init).joined(separator: ".")
    }
    static func ipv6(_ b: [UInt8]) -> String {
        guard b.count == 16 else { return mac(b) }
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { $0.copyBytes(from: b) }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }
}
