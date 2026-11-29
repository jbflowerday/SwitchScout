import Foundation

/// Sample data for `--demo` (README screenshots). Addresses use documentation ranges
/// (RFC 5737 / RFC 3849) and private ranges, so nothing real is shown.
extension AppModel {
    func loadDemo() {
        interfaces = [NetInterface(bsdName: "en7", displayName: "USB 10/100/1000 LAN", isWired: true)]
        selected = "en7"
        link = LinkStatus(active: true, media: "1000baseT <full-duplex,flow-control>", autoselect: true,
                          mtu: 1500, mac: "a0:ce:c8:5e:21:7b")

        var s = SwitchInfo(protocolName: "LLDP", sourceMAC: "00:1e:7a:3c:91:18")
        s.chassisID = "00:1e:7a:3c:91:00"
        s.portID = "Gi1/0/24"
        s.portDescription = "L3 Desk 3.14 – Data/Voice"
        s.systemName = "L3-ACC-SW01.example.local"
        s.systemDescription = "Cisco IOS Software [Dublin], Catalyst L3 Switch Software (CAT9K_IOSXE), Version 17.12.3"
        s.managementAddresses = ["10.20.0.11"]
        s.capabilities = ["Bridge", "Router"]
        s.enabledCapabilities = ["Bridge"]
        s.ttl = 120
        s.untaggedVLAN = 20
        s.vlans = [VLANEntry(id: 20, name: "DATA"), VLANEntry(id: 30, name: "VOICE"), VLANEntry(id: 40, name: "CCTV")]
        s.voiceVLAN = 30
        s.autoNegSupported = true
        s.autoNegEnabled = true
        s.autoNegAdvertised = ["10BASE-T HD", "10BASE-T FD", "100BASE-TX HD", "100BASE-TX FD", "1000BASE-T FD"]
        s.operationalMAU = "1000BASE-T full duplex"
        s.maxFrameSize = 1522
        s.poe = "PoE supported, enabled, class 4, 15.4 W allocated"
        lldpInfo = s

        stpByVLAN = [20: STPInfo(
            protocolName: "Rapid PVST+", vlan: 20,
            rootPriority: 24596, rootMAC: "00:1e:7a:10:00:01", rootPathCost: 4,
            bridgePriority: 32788, bridgeMAC: "00:1e:7a:3c:91:00", portID: "128.24",
            portRole: "Designated", forwarding: true, learning: true, topologyChange: false,
            maxAge: 20, helloTime: 2, forwardDelay: 15)]
        discoveryPhase = .running
        listeningSince = Date()
        lastHeard = Date()

        ip = IPConfig(
            ipv4: [IPv4Address(address: "10.20.14.57", netmask: "255.255.252.0", prefix: 22)],
            ipv6: [IPv6Address(address: "2001:db8:20:14::57", prefix: 64, scope: "global"),
                   IPv6Address(address: "fe80::1c2a:5bff:fe4e:9a10", prefix: 64, scope: "link-local")],
            gateway4: "10.20.12.1", gateway6: "fe80::1",
            dnsServers: ["10.20.0.53", "10.20.0.54"], searchDomains: ["example.local"])

        var d = DHCPInfo()
        d.assignedIP = "10.20.14.57"
        d.server = "10.20.0.10"
        d.subnetMask = "255.255.252.0"
        d.routers = ["10.20.12.1"]
        d.dns = ["10.20.0.53", "10.20.0.54"]
        d.domain = "example.local"
        d.leaseSeconds = 691200
        d.renewalT1 = 345600
        d.rebindT2 = 604800
        d.leaseStart = "11/29/2026 09:41:12"
        d.leaseExpires = "12/07/2026 09:41:12"
        d.options = [
            DHCPOption(name: "dhcp_message_type", type: "uint8", value: "ACK 0x5"),
            DHCPOption(name: "subnet_mask", type: "ip", value: "255.255.252.0"),
            DHCPOption(name: "lease_time", type: "uint32", value: "8d (691200 s)"),
            DHCPOption(name: "server_identifier", type: "ip", value: "10.20.0.10"),
            DHCPOption(name: "router", type: "ip_mult", value: "{10.20.12.1}"),
            DHCPOption(name: "domain_name_server", type: "ip_mult", value: "{10.20.0.53, 10.20.0.54}"),
            DHCPOption(name: "domain_name", type: "string", value: "example.local"),
        ]
        dhcp = d
        dhcpTiming = DHCPTiming(seconds: 2.4)
        dhcpServers = [DHCPServerSeen(serverID: "10.20.0.10", serverMAC: "00:50:56:a1:0c:3e", offeredIP: "10.20.14.57")]
        ipPhase = .done

        func lookups(_ ms: [Int]) -> [DNSLookup] {
            zip(Diagnostics.dnsTestNames, ms).map { DNSLookup(name: $0, status: "NOERROR", timeMs: $1, answers: ["192.0.2.10"]) }
        }
        dns = [DNSServerResult(server: "10.20.0.53", source: "Configured", lookups: lookups([4, 6, 5])),
               DNSServerResult(server: "10.20.0.54", source: "Configured", lookups: lookups([5, 7, 6])),
               DNSServerResult(server: "1.1.1.1", source: "Reference", lookups: lookups([12, 14, 13]))]
        dnsPhase = .done

        func ping(_ label: String, _ target: String, _ avg: Double) -> PingResult {
            PingResult(label: label, target: target, sent: 5, received: 5, lossPercent: 0,
                       min: avg * 0.8, avg: avg, max: avg * 1.3, jitter: avg * 0.1)
        }
        pings = [ping("Gateway", "10.20.12.1", 0.6), ping("DNS server", "10.20.0.53", 0.9),
                 ping("Cloudflare", "1.1.1.1", 9.8), ping("Google", "8.8.8.8", 11.2),
                 ping("DNS lookup", "apple.com", 12.5), ping("IPv6 Google", "2001:4860:4860::8888", 10.4)]
        pingPhase = .done

        publicIP = PublicIPResult(ipv4: "203.0.113.45", ipv6: "2001:db8:1f00::45",
                                  isp: "AS64500 Example Networks", location: "Sydney, New South Wales, AU")
        publicPhase = .done
        speed = SpeedtestResult(downloadMbps: 912.4, uploadMbps: 874.9, idleLatencyMs: 6.1,
                                responsivenessRPM: 2850, server: "edge.example.net")
        speedPhase = .done
        portLabel = "Level 3 – Desk 3.14"

        // A few saved results for the History window.
        let base = currentRecord()
        func variant(_ label: String, port: String, vlan: Int, ip: String, minutesAgo: Double,
                     media: String = "1000baseT <full-duplex>", mau: String = "1000BASE-T full duplex") -> TestRecord {
            var r = base
            r.id = UUID()
            r.label = label
            r.date = Date().addingTimeInterval(-minutesAgo * 60)
            r.switchInfo?.portID = port
            r.switchInfo?.untaggedVLAN = vlan
            r.ip.ipv4 = [IPv4Address(address: ip, netmask: "255.255.252.0", prefix: 22)]
            r.link.media = media
            r.switchInfo?.operationalMAU = mau
            return r
        }
        history.records = [
            variant("Level 3 – Desk 3.14", port: "Gi1/0/24", vlan: 20, ip: "10.20.14.57", minutesAgo: 2),
            variant("Level 3 – Desk 3.13", port: "Gi1/0/23", vlan: 20, ip: "10.20.14.61", minutesAgo: 6),
            variant("Level 3 – Desk 3.12", port: "Gi1/0/22", vlan: 20, ip: "10.20.14.64", minutesAgo: 9,
                    media: "100baseTX <full-duplex>", mau: "100BASE-TX full duplex"),
            variant("Level 3 – Printer 3A", port: "Gi1/0/21", vlan: 50, ip: "10.20.50.23", minutesAgo: 14),
            variant("Comms Room – Patch 18", port: "Gi1/0/18", vlan: 99, ip: "10.20.0.88", minutesAgo: 25),
        ]
    }
}
