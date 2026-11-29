import Foundation

struct DHCPTiming: Codable, Hashable {
    var seconds: Double?
    var selfAssigned = false
    var timedOut = false
}

/// Link speed/duplex parsed from either ifconfig media ("1000baseT <full-duplex>")
/// or an LLDP MAU description ("1000BASE-T full duplex").
struct SpeedDuplex: Equatable {
    var mbps: Int?
    var fullDuplex: Bool?

    init(_ s: String?) {
        guard let s = s?.lowercased() else { return }
        let digits = s.prefix { $0.isNumber }
        if let n = Int(digits) {
            let rest = s.dropFirst(digits.count)
            mbps = rest.hasPrefix("g") ? n * 1000 : n
        }
        if s.contains("full") { fullDuplex = true } else if s.contains("half") { fullDuplex = false }
    }

    var speedText: String? {
        guard let mbps else { return nil }
        return mbps >= 1000 ? (mbps % 1000 == 0 ? "\(mbps / 1000) Gbps" : String(format: "%.1f Gbps", Double(mbps) / 1000)) : "\(mbps) Mbps"
    }
    var duplexText: String? { fullDuplex.map { $0 ? "full duplex" : "half duplex" } }
    var text: String { [speedText, duplexText].compactMap { $0 }.joined(separator: " ") }
}

/// Plain warnings about things that commonly indicate a bad drop.
enum Warnings {
    static func list(_ r: TestRecord) -> [String] {
        var out: [String] = []
        guard r.link.active else { return out }
        let local = SpeedDuplex(r.link.media)
        let sw = SpeedDuplex(r.switchInfo?.operationalMAU)
        let swDuplex = sw.fullDuplex ?? r.switchInfo?.duplex.map { $0.lowercased().contains("full") }

        if let a = sw.mbps, let b = local.mbps, a != b {
            out.append("Speed mismatch: switch reports \(sw.speedText!), Mac \(local.speedText!)")
        }
        if let a = swDuplex, let b = local.fullDuplex, a != b {
            out.append("Duplex mismatch: switch \(a ? "full" : "half"), Mac \(b ? "full" : "half") duplex")
        }
        if let mbps = local.mbps, mbps <= 100 {
            out.append("Link is only \(local.speedText!) — check the cable and termination")
        }
        if local.fullDuplex == false { out.append("Link is half duplex") }
        if r.switchInfo?.autoNegEnabled == false { out.append("Auto-negotiation is disabled on the switch port") }
        if !r.link.autoselect, r.link.media != nil { out.append("Mac is set to a fixed speed (auto-negotiation off)") }

        let v4 = r.ip.ipv4
        if !v4.isEmpty, v4.allSatisfy({ $0.address.hasPrefix("169.254.") }) || r.dhcpTiming?.selfAssigned == true {
            out.append("Self-assigned 169.254.x.x address — no DHCP server answered")
        }
        if r.stp.contains(where: \.topologyChange) { out.append("Spanning tree topology change in progress") }
        return out
    }
}
