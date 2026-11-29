import Foundation
import CPcap

/// Listens passively on an interface for LLDP / CDP frames and 802.1Q-tagged traffic.
final class DiscoveryCapture {
    enum Event {
        case discovered(SwitchInfo)
        case stp(STPInfo)
        case vlanTag(Int)
        case failed(String, permissionDenied: Bool)
        case finished
    }

    private let lock = NSLock()
    private var cancelled = false

    func stop() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Listens until `stop()` is called. Every LLDP/CDP frame received is reported,
    /// so the view stays current as the switch re-announces (every 30 s LLDP / 60 s CDP).
    func start(interface: String, handler: @escaping (Event) -> Void) {
        let thread = Thread { [weak self] in
            self?.run(interface: interface, handler: handler)
        }
        thread.name = "DiscoveryCapture"
        thread.start()
    }

    private func run(interface: String, handler: @escaping (Event) -> Void) {
        var errbuf = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
        guard let p = pcap_create(interface, &errbuf) else {
            handler(.failed(String(cString: errbuf), permissionDenied: false)); return
        }
        defer { pcap_close(p) }
        pcap_set_snaplen(p, 2048)
        pcap_set_promisc(p, 1)
        pcap_set_timeout(p, 250)
        pcap_set_immediate_mode(p, 1)

        let rc = pcap_activate(p)
        if rc < 0 {
            let msg = String(cString: pcap_geterr(p))
            let denied = rc == PCAP_ERROR_PERM_DENIED || msg.lowercased().contains("permission")
            handler(.failed(msg, permissionDenied: denied)); return
        }
        // Inbound only, so the Mac's own traffic isn't mistaken for switch traffic.
        pcap_setdirection(p, PCAP_D_IN)
        guard pcap_datalink(p) == DLT_EN10MB else {
            handler(.failed("\(interface) is not an Ethernet-type interface", permissionDenied: false)); return
        }

        var prog = bpf_program()
        let filter = "ether proto 0x88cc or ether dst 01:00:0c:cc:cc:cc or ether proto 0x8100"
            + " or ether dst 01:80:c2:00:00:00 or ether dst 01:00:0c:cc:cc:cd"
        if pcap_compile(p, &prog, filter, 1, 0xffffffff) == 0 {
            pcap_setfilter(p, &prog)
            pcap_freecode(&prog)
        }

        var seenTags = Set<Int>()

        while !isCancelled {
            var hdr: UnsafeMutablePointer<pcap_pkthdr>?
            var data: UnsafePointer<u_char>?
            let r = pcap_next_ex(p, &hdr, &data)
            if r == 0 { continue }
            if r < 0 {
                handler(.failed(String(cString: pcap_geterr(p)), permissionDenied: false)); return
            }
            guard let hdr, let data else { continue }
            let frame = Array(UnsafeBufferPointer(start: data, count: Int(hdr.pointee.caplen)))
            guard frame.count >= 14 else { continue }

            if Bytes.u16(frame, 12) == 0x8100 {
                let vid = Bytes.u16(frame, 14) & 0x0fff
                if vid > 0, seenTags.insert(vid).inserted { handler(.vlanTag(vid)) }
            }
            if let info = LLDPParser.parse(frame: frame) ?? CDPParser.parse(frame: frame) {
                handler(.discovered(info))
            } else if let stp = STPParser.parse(frame: frame) {
                handler(.stp(stp))
            }
        }
        handler(.finished)
    }

    /// Opens up /dev/bpf* for the admin group until next reboot (same idea as Wireshark's ChmodBPF).
    static func grantCaptureAccess() async -> String? {
        let script = "do shell script \"chgrp admin /dev/bpf* && chmod g+rw /dev/bpf*\" with administrator privileges"
        let r = await Shell.run("/usr/bin/osascript", ["-e", script])
        return r.status == 0 ? nil : (r.stderr.isEmpty ? "Failed to grant access" : r.stderr)
    }
}
