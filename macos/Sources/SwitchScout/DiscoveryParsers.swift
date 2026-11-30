import Foundation

// MARK: - LLDP (IEEE 802.1AB)

enum LLDPParser {
    static let etherType = 0x88cc

    static func parse(frame f: [UInt8]) -> SwitchInfo? {
        guard f.count > 16 else { return nil }
        var off = 12
        var type = Bytes.u16(f, off)
        if type == 0x8100 { off += 4; type = Bytes.u16(f, off) }
        guard type == etherType else { return nil }
        off += 2

        var info = SwitchInfo(protocolName: "LLDP", sourceMAC: Bytes.mac(f[6..<12]))
        while off + 2 <= f.count {
            let hdr = Bytes.u16(f, off)
            let tlvType = hdr >> 9
            let len = hdr & 0x1ff
            off += 2
            guard off + len <= f.count else { break }
            let v = Array(f[off..<off + len])
            off += len

            switch tlvType {
            case 0: return info
            case 1: info.chassisID = idString(v, isPort: false)
            case 2: info.portID = idString(v, isPort: true)
            case 3: info.ttl = Bytes.u16(v, 0)
            case 4: info.portDescription = Bytes.string(v)
            case 5: info.systemName = Bytes.string(v)
            case 6: info.systemDescription = Bytes.string(v)
            case 7:
                info.capabilities = capabilityNames(Bytes.u16(v, 0))
                info.enabledCapabilities = capabilityNames(Bytes.u16(v, 2))
            case 8:
                if let a = managementAddress(v), !info.managementAddresses.contains(a) {
                    info.managementAddresses.append(a)
                }
            case 127: parseOrgSpecific(v, into: &info)
            default: break
            }
        }
        return info
    }

    private static func idString(_ v: [UInt8], isPort: Bool) -> String? {
        guard let sub = v.first else { return nil }
        let body = Array(v.dropFirst())
        let macSubtype = isPort ? 3 : 4
        let netSubtype = isPort ? 4 : 5
        switch Int(sub) {
        case macSubtype where body.count == 6: return Bytes.mac(body)
        case netSubtype: return networkAddress(body)
        default: return Bytes.string(body)
        }
    }

    private static func networkAddress(_ b: [UInt8]) -> String {
        guard let fam = b.first else { return "" }
        let a = Array(b.dropFirst())
        if fam == 1, a.count == 4 { return Bytes.ipv4(a) }
        if fam == 2, a.count == 16 { return Bytes.ipv6(a) }
        if fam == 6, a.count == 6 { return Bytes.mac(a) }
        return Bytes.mac(a)
    }

    private static func managementAddress(_ v: [UInt8]) -> String? {
        guard v.count >= 2 else { return nil }
        let strLen = Int(v[0])                     // includes the subtype byte
        guard strLen >= 1, 1 + strLen <= v.count else { return nil }
        return networkAddress(Array(v[1..<1 + strLen]))
    }

    static func capabilityNames(_ bits: Int) -> [String] {
        let names = ["Other", "Repeater", "Bridge", "WLAN AP", "Router", "Telephone", "DOCSIS", "Station",
                     "C-VLAN", "S-VLAN", "TPMR"]
        return names.enumerated().compactMap { bits & (1 << $0.offset) != 0 ? $0.element : nil }
    }

    private static func parseOrgSpecific(_ v: [UInt8], into info: inout SwitchInfo) {
        guard v.count >= 4 else { return }
        let oui = (Int(v[0]) << 16) | (Int(v[1]) << 8) | Int(v[2])
        let sub = v[3]
        let d = Array(v.dropFirst(4))

        switch (oui, sub) {
        case (0x0080C2, 1):                              // Port VLAN ID (untagged)
            let pvid = Bytes.u16(d, 0)
            if pvid != 0 { info.untaggedVLAN = pvid }
        case (0x0080C2, 3):                              // VLAN Name
            guard d.count >= 3 else { return }
            let vid = Bytes.u16(d, 0)
            let nameLen = Int(d[2])
            let name = d.count >= 3 + nameLen ? Bytes.string(d[3..<3 + nameLen]) : nil
            if !info.vlans.contains(where: { $0.id == vid }) {
                info.vlans.append(VLANEntry(id: vid, name: name?.isEmpty == true ? nil : name))
            }
        case (0x00120F, 1):                              // MAC/PHY configuration/status
            guard d.count >= 5 else { return }
            info.autoNegSupported = d[0] & 0x01 != 0
            info.autoNegEnabled = d[0] & 0x02 != 0
            info.autoNegAdvertised = pmdCapabilities(Bytes.u16(d, 1))
            info.operationalMAU = mauType(Bytes.u16(d, 3))
        case (0x00120F, 2):                              // Power via MDI
            guard d.count >= 3 else { return }
            var s = d[0] & 0x02 != 0 ? "PoE supported" : "PoE not supported"
            if d[0] & 0x04 != 0 { s += ", enabled" }
            if d[2] > 0 { s += ", class \(Int(d[2]) - 1)" }
            if d.count >= 8 {
                let allocated = Double(Bytes.u16(d, 6)) / 10
                if allocated > 0 { s += String(format: ", %.1f W allocated", allocated) }
            }
            info.poe = s
        case (0x00120F, 4):                              // Max frame size
            info.maxFrameSize = Bytes.u16(d, 0)
        case (0x0012BB, 2):                              // LLDP-MED network policy
            guard d.count >= 4 else { return }
            let app = d[0]
            let val = (Int(d[1]) << 16) | (Int(d[2]) << 8) | Int(d[3])
            let tagged = (val >> 22) & 1 == 1
            let vlan = (val >> 9) & 0xfff
            if app == 1, tagged, vlan > 0 { info.voiceVLAN = vlan }
        default: break
        }
    }

    static func pmdCapabilities(_ bits: Int) -> [String] {
        let table: [(Int, String)] = [
            (0x4000, "10BASE-T HD"), (0x2000, "10BASE-T FD"), (0x1000, "10BASE-T4"),
            (0x0800, "100BASE-TX HD"), (0x0400, "100BASE-TX FD"),
            (0x0200, "100BASE-T2 HD"), (0x0100, "100BASE-T2 FD"),
            (0x0080, "PAUSE"), (0x0040, "Asym PAUSE"), (0x0020, "Sym PAUSE"), (0x0010, "Asym+Sym PAUSE"),
            (0x0008, "1000BASE-X HD"), (0x0004, "1000BASE-X FD"),
            (0x0002, "1000BASE-T HD"), (0x0001, "1000BASE-T FD"),
        ]
        return table.compactMap { bits & $0.0 != 0 ? $0.1 : nil }
    }

    static func mauType(_ t: Int) -> String {
        let table: [Int: String] = [
            10: "10BASE-T half duplex", 11: "10BASE-T full duplex",
            15: "100BASE-TX half duplex", 16: "100BASE-TX full duplex",
            17: "100BASE-FX half duplex", 18: "100BASE-FX full duplex",
            21: "1000BASE-X half duplex", 22: "1000BASE-X full duplex",
            23: "1000BASE-LX half duplex", 24: "1000BASE-LX full duplex",
            25: "1000BASE-SX half duplex", 26: "1000BASE-SX full duplex",
            27: "1000BASE-CX half duplex", 28: "1000BASE-CX full duplex",
            29: "1000BASE-T half duplex", 30: "1000BASE-T full duplex",
            31: "10GBASE-X", 33: "10GBASE-R", 35: "10GBASE-LR", 36: "10GBASE-SR",
        ]
        return table[t] ?? "MAU type \(t)"
    }
}

// MARK: - CDP (Cisco Discovery Protocol)

enum CDPParser {
    static let multicast: [UInt8] = [0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcc]

    static func parse(frame f: [UInt8]) -> SwitchInfo? {
        guard f.count > 26, Array(f[0..<6]) == multicast else { return nil }
        var off = 12
        if Bytes.u16(f, off) == 0x8100 { off += 4 }
        off += 2                                           // 802.3 length
        // LLC/SNAP: AA AA 03 00 00 0C 20 00
        guard off + 8 <= f.count, f[off] == 0xAA, f[off + 1] == 0xAA,
              Bytes.u16(f, off + 6) == 0x2000 else { return nil }
        off += 8
        guard off + 4 <= f.count else { return nil }
        var info = SwitchInfo(protocolName: "CDP", sourceMAC: Bytes.mac(f[6..<12]))
        info.ttl = Int(f[off + 1])
        off += 4                                           // version, ttl, checksum

        while off + 4 <= f.count {
            let type = Bytes.u16(f, off)
            let len = Bytes.u16(f, off + 2)
            guard len >= 4, off + len <= f.count else { break }
            let v = Array(f[off + 4..<off + len])
            off += len

            switch type {
            case 0x0001: info.chassisID = Bytes.string(v); info.systemName = info.systemName ?? Bytes.string(v)
            case 0x0002, 0x0016:
                for a in addresses(v) where !info.managementAddresses.contains(a) {
                    // 0x0016 (management) first, then 0x0002
                    if type == 0x0016 { info.managementAddresses.insert(a, at: 0) } else { info.managementAddresses.append(a) }
                }
            case 0x0003: info.portID = Bytes.string(v)
            case 0x0004:
                let names = capabilityNames(Bytes.u32(v, 0))
                info.capabilities = names
                info.enabledCapabilities = names
            case 0x0005: info.systemDescription = Bytes.string(v)
            case 0x0006: info.platform = Bytes.string(v)
            case 0x000A: info.untaggedVLAN = Bytes.u16(v, 0)
            case 0x000B: info.duplex = v.first == 1 ? "Full duplex" : "Half duplex"
            case 0x000E:
                if v.count >= 3 { info.voiceVLAN = Bytes.u16(v, 1) }
            case 0x0014: info.systemName = Bytes.string(v)
            default: break
            }
        }
        return info
    }

    private static func addresses(_ v: [UInt8]) -> [String] {
        var out: [String] = []
        let count = Bytes.u32(v, 0)
        var i = 4
        for _ in 0..<min(count, 16) {
            guard i + 2 <= v.count else { break }
            let ptype = v[i], plen = Int(v[i + 1])
            let proto = i + 2 + plen <= v.count ? Array(v[i + 2..<i + 2 + plen]) : []
            i += 2 + plen
            guard i + 2 <= v.count else { break }
            let alen = Bytes.u16(v, i)
            i += 2
            guard i + alen <= v.count else { break }
            let a = Array(v[i..<i + alen])
            i += alen
            if ptype == 1, proto == [0xCC], alen == 4 { out.append(Bytes.ipv4(a)) }
            else if alen == 16 { out.append(Bytes.ipv6(a)) }
        }
        return out
    }

    static func capabilityNames(_ bits: Int) -> [String] {
        let names = ["Router", "TB Bridge", "SR Bridge", "Switch", "Host", "IGMP", "Repeater",
                     "VoIP Phone", "Remotely Managed", "CVTA", "Two-port MAC Relay"]
        return names.enumerated().compactMap { bits & (1 << $0.offset) != 0 ? $0.element : nil }
    }
}
