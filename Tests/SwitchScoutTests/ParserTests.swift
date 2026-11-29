import XCTest
@testable import SwitchScout

final class ParserTests: XCTestCase {
    private func tlv(_ type: Int, _ value: [UInt8]) -> [UInt8] {
        let h = (type << 9) | value.count
        return [UInt8(h >> 8), UInt8(h & 0xff)] + value
    }
    private func org(_ oui: [UInt8], _ sub: UInt8, _ d: [UInt8]) -> [UInt8] { tlv(127, oui + [sub] + d) }

    func testLLDP() throws {
        var f: [UInt8] = [0x01, 0x80, 0xc2, 0, 0, 0x0e, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x88, 0xcc]
        f += tlv(1, [4, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x00])
        f += tlv(2, [5] + Array("Gi1/0/24".utf8))
        f += tlv(3, [0, 120])
        f += tlv(4, Array("Desk 3.14".utf8))
        f += tlv(5, Array("core-sw1".utf8))
        f += tlv(6, Array("Cisco IOS Software".utf8))
        f += tlv(7, [0x00, 0x14, 0x00, 0x04])
        f += tlv(8, [5, 1, 10, 0, 0, 2, 2, 0, 0, 0, 1, 0])
        f += org([0x00, 0x80, 0xc2], 1, [0x00, 0x0a])                       // PVID 10
        f += org([0x00, 0x80, 0xc2], 3, [0x00, 0x0a, 4] + Array("DATA".utf8))
        f += org([0x00, 0x80, 0xc2], 3, [0x00, 0x14, 5] + Array("VOICE".utf8))
        f += org([0x00, 0x80, 0xc2], 3, [0x00, 0x1e, 4] + Array("MGMT".utf8))
        f += org([0x00, 0x12, 0x0f], 1, [0x03, 0x6c, 0x01, 0x00, 30])      // autoneg on, 1000BASE-T FD
        f += org([0x00, 0x12, 0x0f], 4, [0x05, 0xee])
        f += org([0x00, 0x12, 0xbb], 2, [1, 0x40 | 0x00, 0x14 << 1 & 0xff, 0x00]) // voice VLAN 20 tagged
        f += tlv(0, [])

        let s = try XCTUnwrap(LLDPParser.parse(frame: f))
        XCTAssertEqual(s.chassisID, "aa:bb:cc:dd:ee:00")
        XCTAssertEqual(s.portID, "Gi1/0/24")
        XCTAssertEqual(s.portDescription, "Desk 3.14")
        XCTAssertEqual(s.systemName, "core-sw1")
        XCTAssertEqual(s.systemDescription, "Cisco IOS Software")
        XCTAssertEqual(s.managementAddresses, ["10.0.0.2"])
        XCTAssertEqual(s.enabledCapabilities, ["Bridge"])
        XCTAssertEqual(s.untaggedVLAN, 10)
        XCTAssertEqual(s.taggedVLANs.map(\.id), [20, 30])
        XCTAssertEqual(s.voiceVLAN, 20)
        XCTAssertEqual(s.autoNegSupported, true)
        XCTAssertEqual(s.autoNegEnabled, true)
        XCTAssertEqual(s.operationalMAU, "1000BASE-T full duplex")
        XCTAssertTrue(s.autoNegAdvertised.contains("1000BASE-T FD"))
        XCTAssertEqual(s.maxFrameSize, 1518)
    }

    func testCDP() throws {
        func t(_ type: Int, _ v: [UInt8]) -> [UInt8] {
            let l = v.count + 4
            return [UInt8(type >> 8), UInt8(type & 0xff), UInt8(l >> 8), UInt8(l & 0xff)] + v
        }
        var body: [UInt8] = [0xaa, 0xaa, 0x03, 0x00, 0x00, 0x0c, 0x20, 0x00, 2, 180, 0, 0]
        body += t(0x0001, Array("sw2.example".utf8))
        body += t(0x0002, [0, 0, 0, 1, 1, 1, 0xcc, 0, 4, 192, 168, 5, 1])
        body += t(0x0003, Array("GigabitEthernet0/5".utf8))
        body += t(0x0004, [0, 0, 0, 0x28])
        body += t(0x0006, Array("cisco WS-C2960".utf8))
        body += t(0x000a, [0, 99])
        body += t(0x000b, [1])
        var f: [UInt8] = [0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcc, 1, 2, 3, 4, 5, 6]
        f += [UInt8(body.count >> 8), UInt8(body.count & 0xff)] + body

        let s = try XCTUnwrap(CDPParser.parse(frame: f))
        XCTAssertEqual(s.systemName, "sw2.example")
        XCTAssertEqual(s.portID, "GigabitEthernet0/5")
        XCTAssertEqual(s.managementAddresses, ["192.168.5.1"])
        XCTAssertEqual(s.untaggedVLAN, 99)
        XCTAssertEqual(s.duplex, "Full duplex")
        XCTAssertEqual(s.platform, "cisco WS-C2960")
        XCTAssertEqual(s.capabilities, ["Switch", "IGMP"])
    }

    /// Hits the real network; run with LIVE_TESTS=1 swift test
    func testLiveCollectors() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_TESTS"] == "1")
        let exp = expectation(description: "capture")
        let cap = DiscoveryCapture()
        cap.start(interface: "en0") { e in
            print("CAPTURE", e)
            if case .finished = e { exp.fulfill() }
            if case .failed = e { exp.fulfill() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { cap.stop() }
        await fulfillment(of: [exp], timeout: 10)
        let ip = await NetworkInfo.ipConfig("en0")
        let dhcp = await NetworkInfo.dhcp("en0")
        let link = await NetworkInfo.linkStatus("en0")
        print("LINK", link)
        print("IP", ip)
        print("DHCP", dhcp as Any)
        let p = await Diagnostics.ping(label: "gw", target: ip.gateway4 ?? "1.1.1.1", iface: "en0", count: 3)
        print("PING", p)
        print("PUB", await Diagnostics.publicIP(iface: "en0"))
        print("IFACES", NetworkInfo.interfaces().map(\.label))
    }
}
