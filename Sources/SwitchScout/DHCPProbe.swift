import Foundation
import CPcap

/// One DHCP server that answered the probe.
struct DHCPServerSeen: Codable, Hashable {
    var serverID: String?          // option 54
    var serverMAC: String
    var offeredIP: String
    var name: String { serverID ?? serverMAC }
}

/// Finds every DHCP server on the segment by broadcasting a DHCPDISCOVER via BPF and
/// collecting the OFFERs. No DHCPREQUEST is sent, so no lease is taken and the Mac's
/// addressing is untouched.
enum DHCPProbe {
    static func servers(interface: String, mac: String, listen: TimeInterval = 4) async -> [DHCPServerSeen]? {
        await withCheckedContinuation { cont in
            Thread.detachNewThread {
                cont.resume(returning: run(interface: interface, mac: mac, listen: listen))
            }
        }
    }

    private static func run(interface: String, mac: String, listen: TimeInterval) -> [DHCPServerSeen]? {
        let macBytes = mac.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard macBytes.count == 6 else { return nil }

        var errbuf = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
        guard let p = pcap_create(interface, &errbuf) else { return nil }
        defer { pcap_close(p) }
        pcap_set_snaplen(p, 2048)
        pcap_set_promisc(p, 1)
        pcap_set_timeout(p, 100)
        pcap_set_immediate_mode(p, 1)
        guard pcap_activate(p) >= 0 else { return nil }

        var prog = bpf_program()
        if pcap_compile(p, &prog, "udp src port 67", 1, 0xffffffff) == 0 {
            pcap_setfilter(p, &prog)
            pcap_freecode(&prog)
        }

        let xid = UInt32.random(in: 1...UInt32.max)
        let frame = discoverFrame(mac: macBytes, xid: xid)
        guard pcap_inject(p, frame, frame.count) >= 0 else { return nil }

        var seen: [DHCPServerSeen] = []
        let deadline = Date().addingTimeInterval(listen)
        while Date() < deadline {
            var hdr: UnsafeMutablePointer<pcap_pkthdr>?
            var data: UnsafePointer<u_char>?
            let r = pcap_next_ex(p, &hdr, &data)
            if r == 0 { continue }
            if r < 0 { break }
            guard let hdr, let data else { continue }
            let f = Array(UnsafeBufferPointer(start: data, count: Int(hdr.pointee.caplen)))
            if let (rx, s) = parseOffer(f), rx == xid, !seen.contains(where: { $0.name == s.name }) {
                seen.append(s)
            }
        }
        return seen
    }

    // MARK: Packet building

    static func discoverFrame(mac: [UInt8], xid: UInt32) -> [UInt8] {
        var bootp = [UInt8](repeating: 0, count: 236)
        bootp[0] = 1; bootp[1] = 1; bootp[2] = 6
        bootp[4] = UInt8(xid >> 24); bootp[5] = UInt8((xid >> 16) & 0xff)
        bootp[6] = UInt8((xid >> 8) & 0xff); bootp[7] = UInt8(xid & 0xff)
        bootp[10] = 0x80                                   // broadcast flag: servers reply to ff:ff:ff:ff:ff:ff
        for i in 0..<6 { bootp[28 + i] = mac[i] }
        bootp += [0x63, 0x82, 0x53, 0x63]                  // magic cookie
        bootp += [53, 1, 1]                                // DHCPDISCOVER
        bootp += [55, 3, 1, 3, 6]                          // request mask, router, DNS
        bootp += [255]
        if bootp.count < 300 { bootp += [UInt8](repeating: 0, count: 300 - bootp.count) }

        let udpLen = 8 + bootp.count
        let udp: [UInt8] = [0, 68, 0, 67, UInt8(udpLen >> 8), UInt8(udpLen & 0xff), 0, 0] + bootp

        let ipLen = 20 + udp.count
        var ip: [UInt8] = [0x45, 0, UInt8(ipLen >> 8), UInt8(ipLen & 0xff), 0, 0, 0, 0, 64, 17, 0, 0,
                           0, 0, 0, 0, 255, 255, 255, 255]
        var sum: UInt32 = 0
        for i in stride(from: 0, to: ip.count, by: 2) { sum += UInt32(ip[i]) << 8 | UInt32(ip[i + 1]) }
        while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
        let cs = ~UInt16(sum)
        ip[10] = UInt8(cs >> 8); ip[11] = UInt8(cs & 0xff)

        return [UInt8](repeating: 0xff, count: 6) + mac + [0x08, 0x00] + ip + udp
    }

    // MARK: Parsing

    static func parseOffer(_ f: [UInt8]) -> (UInt32, DHCPServerSeen)? {
        var off = 12
        if Bytes.u16(f, off) == 0x8100 { off += 4 }
        guard Bytes.u16(f, off) == 0x0800 else { return nil }
        off += 2
        guard off + 20 <= f.count, f[off + 9] == 17 else { return nil }
        off += Int(f[off] & 0x0f) * 4
        guard off + 8 <= f.count, Bytes.u16(f, off) == 67 else { return nil }
        off += 8
        let b = Array(f[off...])
        guard b.count >= 240, b[0] == 2, Array(b[236..<240]) == [0x63, 0x82, 0x53, 0x63] else { return nil }

        var s = DHCPServerSeen(serverMAC: Bytes.mac(f[6..<12]), offeredIP: Bytes.ipv4(b[16..<20]))
        var msgType: UInt8 = 0
        var i = 240
        while i < b.count {
            let code = b[i]
            if code == 255 { break }
            if code == 0 { i += 1; continue }
            guard i + 1 < b.count else { break }
            let len = Int(b[i + 1])
            guard i + 2 + len <= b.count else { break }
            if code == 53 { msgType = b[i + 2] }
            if code == 54, len == 4 { s.serverID = Bytes.ipv4(b[i + 2..<i + 6]) }
            i += 2 + len
        }
        guard msgType == 2 else { return nil }             // DHCPOFFER only
        return (UInt32(Bytes.u32(b, 4)), s)
    }
}
