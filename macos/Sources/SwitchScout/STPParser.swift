import Foundation

/// One spanning-tree BPDU as seen from this port.
struct STPInfo: Codable, Hashable {
    var protocolName: String          // STP, RSTP, MSTP, PVST+, Rapid PVST+
    var vlan: Int?                    // PVST+ only
    var rootPriority: Int
    var rootMAC: String
    var rootPathCost: Int
    var bridgePriority: Int
    var bridgeMAC: String
    var portID: String                // "priority.number"
    var portRole: String?             // RSTP/MSTP only: role of the switch's port
    var forwarding: Bool?
    var learning: Bool?
    var topologyChange: Bool
    var maxAge: Double
    var helloTime: Double
    var forwardDelay: Double
    var receivedAt = Date()

    var rootID: String { "\(rootPriority) / \(rootMAC)" }
    var bridgeID: String { "\(bridgePriority) / \(bridgeMAC)" }
    var switchIsRoot: Bool { rootMAC == bridgeMAC && rootPriority == bridgePriority }
    var key: Int { vlan ?? -1 }
}

enum STPParser {
    static let ieeeMulticast: [UInt8] = [0x01, 0x80, 0xc2, 0x00, 0x00, 0x00]
    static let pvstMulticast: [UInt8] = [0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcd]

    static func parse(frame f: [UInt8]) -> STPInfo? {
        guard f.count > 20 else { return nil }
        let dst = Array(f[0..<6])
        let isPVST = dst == pvstMulticast
        guard isPVST || dst == ieeeMulticast else { return nil }
        var off = 12
        if Bytes.u16(f, off) == 0x8100 { off += 4 }
        guard Bytes.u16(f, off) <= 1500 else { return nil }      // 802.3 length, not an EtherType
        off += 2

        if isPVST {
            // LLC/SNAP AA AA 03 00 00 0C 01 0B
            guard off + 8 <= f.count, f[off] == 0xAA, Bytes.u16(f, off + 6) == 0x010B else { return nil }
            off += 8
        } else {
            guard off + 3 <= f.count, f[off] == 0x42, f[off + 1] == 0x42 else { return nil }
            off += 3
        }

        let b = Array(f[off...])
        guard b.count >= 4, Bytes.u16(b, 0) == 0 else { return nil }
        let version = Int(b[2]), type = b[3]
        guard type != 0x80, b.count >= 35 else { return nil }      // ignore TCN BPDUs

        let flags = b[4]
        let rootPrio = Bytes.u16(b, 5)
        let bridgePrio = Bytes.u16(b, 17)
        let port = Bytes.u16(b, 25)
        let rapid = version >= 2

        var info = STPInfo(
            protocolName: version == 3 ? "MSTP" : (rapid ? "RSTP" : "STP"),
            rootPriority: rootPrio,
            rootMAC: Bytes.mac(b[7..<13]),
            rootPathCost: Bytes.u32(b, 13),
            bridgePriority: bridgePrio,
            bridgeMAC: Bytes.mac(b[19..<25]),
            portID: "\(port >> 8).\(port & 0xff)",
            topologyChange: flags & 0x01 != 0,
            maxAge: Double(Bytes.u16(b, 29)) / 256,
            helloTime: Double(Bytes.u16(b, 31)) / 256,
            forwardDelay: Double(Bytes.u16(b, 33)) / 256)

        if rapid {
            info.portRole = ["Unknown", "Alternate/Backup", "Root", "Designated"][Int(flags >> 2) & 3]
            info.learning = flags & 0x10 != 0
            info.forwarding = flags & 0x20 != 0
        }

        if isPVST {
            info.protocolName = rapid ? "Rapid PVST+" : "PVST+"
            // Originating VLAN TLV (type 0, length 2) follows the BPDU.
            var t = rapid ? 36 : 35
            while t + 6 <= b.count {
                if Bytes.u16(b, t) == 0, Bytes.u16(b, t + 2) == 2 { info.vlan = Bytes.u16(b, t + 4); break }
                t += 1
            }
        }
        return info
    }
}
