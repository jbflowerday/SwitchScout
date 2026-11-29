import Foundation
import SystemConfiguration

struct NetInterface: Identifiable, Hashable {
    var id: String { bsdName }
    let bsdName: String
    let displayName: String
    let isWired: Bool
    var label: String { displayName.contains(bsdName) ? displayName : "\(displayName) (\(bsdName))" }
}

struct LinkStatus: Codable, Equatable {
    var active = false
    var media: String?          // e.g. "1000baseT <full-duplex>"
    var autoselect = false
    var mtu: Int?
    var mac: String?
}

struct IPv4Address: Codable, Hashable { let address: String; let netmask: String; var prefix: Int }
struct IPv6Address: Codable, Hashable { let address: String; let prefix: Int; var scope: String }

struct IPConfig: Codable {
    var ipv4: [IPv4Address] = []
    var ipv6: [IPv6Address] = []
    var gateway4: String?
    var gateway6: String?
    var dnsServers: [String] = []
    var searchDomains: [String] = []
    var configMethod4: String?
}

struct DHCPOption: Codable, Hashable, Identifiable {
    var id: String { name + value }
    let name: String
    let type: String
    let value: String
}

struct DHCPInfo: Codable {
    var assignedIP: String?
    var server: String?
    var subnetMask: String?
    var routers: [String] = []
    var dns: [String] = []
    var domain: String?
    var leaseSeconds: Int?
    var renewalT1: Int?
    var rebindT2: Int?
    var leaseStart: String?
    var leaseExpires: String?
    var options: [DHCPOption] = []
    var dhcpv6: String?
}

enum NetworkInfo {
    // MARK: Interfaces

    static func interfaces() -> [NetInterface] {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        var list: [NetInterface] = []
        for i in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(i) as String? else { continue }
            let type = SCNetworkInterfaceGetInterfaceType(i) as String? ?? ""
            let name = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? ?? bsd
            let wired = type == (kSCNetworkInterfaceTypeEthernet as String)
            let wifi = type == (kSCNetworkInterfaceTypeIEEE80211 as String)
            guard wired || wifi else { continue }
            list.append(NetInterface(bsdName: bsd, displayName: name, isWired: wired))
        }
        return list.sorted { ($0.isWired ? 0 : 1, $0.bsdName) < ($1.isWired ? 0 : 1, $1.bsdName) }
    }

    // MARK: Link

    static func linkStatus(_ iface: String) async -> LinkStatus {
        let r = await Shell.run("/sbin/ifconfig", [iface], timeout: 5)
        var s = LinkStatus()
        for raw in r.stdout.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("status:") { s.active = line.contains("active") && !line.contains("inactive") }
            else if line.hasPrefix("media:") {
                let m = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                s.autoselect = m.hasPrefix("autoselect")
                if let open = m.firstIndex(of: "("), let close = m.lastIndex(of: ")") {
                    s.media = String(m[m.index(after: open)..<close])
                } else {
                    s.media = m
                }
            }
            else if line.hasPrefix("ether ") { s.mac = String(line.dropFirst(6)) }
            if let range = line.range(of: "mtu ") {
                s.mtu = Int(line[range.upperBound...].prefix { $0.isNumber })
            }
        }
        // ifconfig/getifaddrs show a redacted 02:00:00:00:00:00 to unprivileged apps; SC has the real one.
        if s.mac == nil || s.mac == "02:00:00:00:00:00" { s.mac = hardwareMAC(iface) ?? s.mac }
        return s
    }

    static func hardwareMAC(_ iface: String) -> String? {
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return nil }
        let match = all.first { (SCNetworkInterfaceGetBSDName($0) as String?) == iface }
        return match.flatMap { SCNetworkInterfaceGetHardwareAddressString($0) as String? }?.lowercased()
    }

    private static let store = SCDynamicStoreCreate(nil, "SwitchScout" as CFString, nil, nil)

    /// Cheap carrier check from configd (no process spawn), suitable for fast polling.
    static func linkActive(_ iface: String) -> Bool? {
        guard let store,
              let d = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(iface)/Link" as CFString) as? [String: Any]
        else { return nil }
        return d["Active"] as? Bool
    }

    /// Current IPv4 addresses on the interface (sync, via getifaddrs).
    static func ipv4Addresses(_ iface: String) -> [String] {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0 else { return out }
        var cur = ifap
        while let p = cur {
            if String(cString: p.pointee.ifa_name) == iface, let sa = p.pointee.ifa_addr,
               Int32(sa.pointee.sa_family) == AF_INET {
                out.append(numericHost(sa))
            }
            cur = p.pointee.ifa_next
        }
        freeifaddrs(ifap)
        return out
    }

    // MARK: IP addressing

    static func ipConfig(_ iface: String) async -> IPConfig {
        var c = IPConfig()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifap) == 0 {
            var cur = ifap
            while let p = cur {
                defer { cur = p.pointee.ifa_next }
                let ifa = p.pointee
                guard String(cString: ifa.ifa_name) == iface, let sa = ifa.ifa_addr else { continue }
                let fam = Int32(sa.pointee.sa_family)
                if fam == AF_INET {
                    let addr = numericHost(sa)
                    let prefix = prefixLength(ifa.ifa_netmask, v6: false)
                    c.ipv4.append(IPv4Address(address: addr, netmask: maskString(prefix), prefix: prefix))
                } else if fam == AF_INET6 {
                    var addr = numericHost(sa)
                    if let pct = addr.firstIndex(of: "%") { addr = String(addr[..<pct]) }
                    let scope = addr.lowercased().hasPrefix("fe80") ? "link-local"
                        : (addr.lowercased().hasPrefix("fd") || addr.lowercased().hasPrefix("fc")) ? "unique-local" : "global"
                    c.ipv6.append(IPv6Address(address: addr, prefix: prefixLength(ifa.ifa_netmask, v6: true), scope: scope))
                }
            }
            freeifaddrs(ifap)
        }

        async let r4 = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet"], timeout: 5)
        async let r6 = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet6"], timeout: 5)
        async let dns = Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 5)
        c.gateway4 = defaultGateway(await r4.stdout, iface: iface)
        c.gateway6 = defaultGateway(await r6.stdout, iface: iface)
        let (servers, search) = parseDNS(await dns.stdout, iface: iface)
        c.dnsServers = servers
        c.searchDomains = search
        return c
    }

    private static func numericHost(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return String(cString: host)
    }

    /// Counts mask bits directly from the sockaddr bytes (inet netmasks can have a short sa_len / zero family).
    private static func prefixLength(_ mask: UnsafeMutablePointer<sockaddr>?, v6: Bool) -> Int {
        guard let mask else { return 0 }
        let len = Int(mask.pointee.sa_len)
        let start = v6 ? 8 : 4, end = min(len, v6 ? 24 : 8)
        guard end > start else { return 0 }
        let raw = UnsafeRawPointer(mask)
        return (start..<end).reduce(0) { $0 + raw.load(fromByteOffset: $1, as: UInt8.self).nonzeroBitCount }
    }

    private static func maskString(_ prefix: Int) -> String {
        let m: UInt32 = prefix == 0 ? 0 : ~UInt32(0) << (32 - UInt32(prefix))
        return [24, 16, 8, 0].map { String((m >> UInt32($0)) & 0xff) }.joined(separator: ".")
    }

    private static func defaultGateway(_ table: String, iface: String) -> String? {
        for line in table.split(separator: "\n") {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard cols.count >= 4, cols[0] == "default", cols[3] == iface else { continue }
            var gw = String(cols[1])
            if gw.hasPrefix("link#") { continue }
            if let pct = gw.firstIndex(of: "%") { gw = String(gw[..<pct]) }
            return gw
        }
        return nil
    }

    /// Parses `scutil --dns`, preferring the resolver scoped to this interface.
    private static func parseDNS(_ text: String, iface: String) -> ([String], [String]) {
        var scoped: [String] = [], scopedSearch: [String] = []
        var global: [String] = [], globalSearch: [String] = []
        var inScopedSection = false
        var blockServers: [String] = [], blockSearch: [String] = [], blockIface: String?
        var blockIsMDNS = false

        func flush() {
            defer { blockServers = []; blockSearch = []; blockIface = nil; blockIsMDNS = false }
            guard !blockIsMDNS else { return }
            if inScopedSection {
                if blockIface == iface { scoped += blockServers; scopedSearch += blockSearch }
            } else if global.isEmpty, blockIface == nil || blockIface == iface {
                global = blockServers; globalSearch = blockSearch
            }
        }

        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration (for scoped") { flush(); inScopedSection = true; continue }
            if line.hasPrefix("resolver #") { flush(); continue }
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let (k, v) = (parts[0], parts[1])
            if k.hasPrefix("nameserver[") { blockServers.append(v) }
            else if k.hasPrefix("search domain[") { blockSearch.append(v) }
            else if k == "if_index", let open = v.firstIndex(of: "("), let close = v.firstIndex(of: ")") {
                blockIface = String(v[v.index(after: open)..<close])
            }
            else if k == "options", v.contains("mdns") { blockIsMDNS = true }
            else if k == "domain", v == "local" || v.hasSuffix(".arpa") { blockIsMDNS = true }
        }
        flush()
        let servers = scoped.isEmpty ? global : scoped
        let search = scoped.isEmpty ? globalSearch : scopedSearch
        return (Array(NSOrderedSet(array: servers)) as? [String] ?? servers,
                Array(NSOrderedSet(array: search)) as? [String] ?? search)
    }

    // MARK: DHCP

    static func dhcp(_ iface: String) async -> DHCPInfo? {
        async let pkt = Shell.run("/usr/sbin/ipconfig", ["getpacket", iface], timeout: 5)
        async let summary = Shell.run("/usr/sbin/ipconfig", ["getsummary", iface], timeout: 5)
        async let v6 = Shell.run("/usr/sbin/ipconfig", ["getv6packet", iface], timeout: 5)

        let packet = await pkt
        var info = DHCPInfo()
        let v6r = await v6
        if v6r.status == 0, !v6r.stdout.isEmpty { info.dhcpv6 = v6r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard packet.status == 0, packet.stdout.contains("options:") else {
            return info.dhcpv6 == nil ? nil : info
        }

        var inOptions = false
        for raw in packet.stdout.split(separator: "\n") {
            let line = String(raw)
            if line.hasPrefix("yiaddr = ") { info.assignedIP = String(line.dropFirst(9)) }
            if line == "options:" { inOptions = true; continue }
            guard inOptions, let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"),
                  let colon = line[close...].firstIndex(of: ":") else { continue }
            let name = line[..<open].trimmingCharacters(in: .whitespaces)
            let type = String(line[line.index(after: open)..<close])
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "end" { continue }
            let pretty = prettyValue(name: name, type: type, value: value)
            info.options.append(DHCPOption(name: name, type: type, value: pretty))

            let list = value.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            switch name {
            case "server_identifier": info.server = value
            case "subnet_mask": info.subnetMask = value
            case "router": info.routers = list
            case "domain_name_server": info.dns = list
            case "domain_name": info.domain = value
            case "lease_time": info.leaseSeconds = hexInt(value)
            case "renewal_t1_time_value": info.renewalT1 = hexInt(value)
            case "rebinding_t2_time_value": info.rebindT2 = hexInt(value)
            default: break
            }
        }

        for raw in await summary.stdout.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("LeaseStartTime : ") { info.leaseStart = String(line.dropFirst(17)) }
            if line.hasPrefix("LeaseExpirationTime : ") { info.leaseExpires = String(line.dropFirst(22)) }
        }
        return info
    }

    private static func hexInt(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("0x") { return Int(t.dropFirst(2), radix: 16) }
        return Int(t)
    }

    private static func prettyValue(name: String, type: String, value: String) -> String {
        if type == "uint32", name.contains("time"), let secs = hexInt(value) {
            return "\(formatDuration(secs)) (\(secs) s)"
        }
        return value
    }

    static func formatDuration(_ secs: Int) -> String {
        if secs == 0xffffffff { return "infinite" }
        let d = secs / 86400, h = (secs % 86400) / 3600, m = (secs % 3600) / 60, s = secs % 60
        var parts: [String] = []
        if d > 0 { parts.append("\(d)d") }
        if h > 0 { parts.append("\(h)h") }
        if m > 0 { parts.append("\(m)m") }
        if s > 0 || parts.isEmpty { parts.append("\(s)s") }
        return parts.joined(separator: " ")
    }
}
