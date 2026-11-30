import XCTest
@testable import SwitchScout

final class FeatureTests: XCTestCase {
    func testRSTPBPDU() throws {
        var f: [UInt8] = STPParser.ieeeMulticast + [0, 1, 2, 3, 4, 5]
        let bpdu: [UInt8] = [0, 0, 2, 0x02,
                             0x3c,                                   // flags: designated(3<<2) + learning + forwarding
                             0x80, 0x01, 0xaa, 0xbb, 0xcc, 0x00, 0x00, 0x01,   // root 32769 aa:bb:cc:00:00:01
                             0, 0, 0, 4,                             // cost 4
                             0x80, 0x01, 0xaa, 0xbb, 0xcc, 0x00, 0x00, 0x02,   // bridge
                             0x80, 0x18,                             // port 128.24
                             0, 0, 0x14, 0, 0x02, 0, 0x0f, 0, 0]     // age 0, max 20, hello 2, fwd 15, v1len
        f += [0, UInt8(bpdu.count + 3), 0x42, 0x42, 0x03] + bpdu
        let s = try XCTUnwrap(STPParser.parse(frame: f))
        XCTAssertEqual(s.protocolName, "RSTP")
        XCTAssertEqual(s.rootID, "32769 / aa:bb:cc:00:00:01")
        XCTAssertEqual(s.rootPathCost, 4)
        XCTAssertEqual(s.portID, "128.24")
        XCTAssertEqual(s.portRole, "Designated")
        XCTAssertEqual(s.forwarding, true)
        XCTAssertEqual(s.helloTime, 2)
        XCTAssertFalse(s.switchIsRoot)
    }

    func testSpeedDuplexAndMismatch() {
        XCTAssertEqual(SpeedDuplex("1000baseT <full-duplex>"), SpeedDuplex("1000BASE-T full duplex"))
        XCTAssertEqual(SpeedDuplex("10Gbase-T <full-duplex>").mbps, 10000)
        XCTAssertEqual(SpeedDuplex("100baseTX <half-duplex>").fullDuplex, false)

        var r = TestRecord()
        r.link = LinkStatus(active: true, media: "100baseTX <full-duplex>", autoselect: true)
        var sw = SwitchInfo(protocolName: "LLDP", sourceMAC: "x")
        sw.operationalMAU = "1000BASE-T full duplex"
        sw.autoNegEnabled = true
        r.switchInfo = sw
        let w = Warnings.list(r)
        XCTAssertTrue(w.contains { $0.hasPrefix("Speed mismatch") }, "\(w)")
        XCTAssertTrue(w.contains { $0.contains("100 Mbps") }, "\(w)")
    }

    func testCSVEscaping() {
        var r = TestRecord()
        r.label = "Room 1, \"Desk\""
        let csv = Report.csv([r])
        XCTAssertTrue(csv.contains("\"Room 1, \"\"Desk\"\"\""))
    }

    @MainActor
    func testPDFExport() throws {
        var r = TestRecord()
        r.label = "Desk 1"
        r.link = LinkStatus(active: true, media: "1000baseT <full-duplex>", autoselect: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("et-test.pdf")
        try? FileManager.default.removeItem(at: url)
        Report.writePDF([r, r, r], to: url)
        let data = try Data(contentsOf: url)
        XCTAssertTrue(data.starts(with: Array("%PDF".utf8)))
    }

    func testLiveDNS() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_TESTS"] == "1")
        let dns = await Diagnostics.dnsTest(servers: [("1.1.1.1", "Reference")], customName: nil, sourceIP: nil)
        print("DNS", dns)
    }
}

final class DHCPServerTests: XCTestCase {
    func testOfferParsingAndAdditionalServers() throws {
        let mac: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]
        var offer = DHCPProbe.discoverFrame(mac: mac, xid: 0xdeadbeef)
        let bootp = 14 + 20 + 8
        offer[bootp] = 2
        offer[bootp - 8] = 0; offer[bootp - 7] = 67
        offer[bootp + 16..<bootp + 20] = [10, 0, 0, 50]
        let opts = bootp + 240
        offer.replaceSubrange(opts..<opts + 4, with: [53, 1, 2, 54, 4, 10, 0, 0, 9, 255])
        let (xid, s) = try XCTUnwrap(DHCPProbe.parseOffer(offer))
        XCTAssertEqual(xid, 0xdeadbeef)
        XCTAssertEqual(s.serverID, "10.0.0.9")
        XCTAssertEqual(s.offeredIP, "10.0.0.50")

        var r = TestRecord()
        var d = DHCPInfo(); d.server = "10.0.0.1"
        r.dhcp = d
        r.dhcpServers = [DHCPServerSeen(serverID: "10.0.0.1", serverMAC: "a", offeredIP: "10.0.0.2"), s]
        XCTAssertEqual(r.additionalDHCPServers.map(\.serverID), ["10.0.0.9"])
        r.dhcpServers = [DHCPServerSeen(serverID: "10.0.0.1", serverMAC: "a", offeredIP: "10.0.0.2")]
        XCTAssertTrue(r.additionalDHCPServers.isEmpty)
    }

    func testLiveProbe() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_TESTS"] == "1")
        let link = await NetworkInfo.linkStatus("en0")
        print("SERVERS", await DHCPProbe.servers(interface: "en0", mac: link.mac ?? "") as Any)
    }
}

final class InterfaceChangeTests: XCTestCase {
    private let wifi = NetInterface(bsdName: "en0", displayName: "Wi-Fi", isWired: false)
    private let usb = NetInterface(bsdName: "en7", displayName: "USB 10/100/1000 LAN", isWired: true)
    private let dock = NetInterface(bsdName: "en8", displayName: "Thunderbolt Ethernet", isWired: true)

    func testNewWiredAdapterIsSelectedFromWiFi() {
        XCTAssertEqual(AppModel.interfaceToSelect(old: [wifi], new: [usb, wifi], selectedHasWiredLink: false), "en7")
    }

    func testWorkingWiredTestIsNotInterrupted() {
        XCTAssertNil(AppModel.interfaceToSelect(old: [usb, wifi], new: [usb, dock, wifi], selectedHasWiredLink: true))
    }

    func testWiredWithoutLinkSwitchesToNewAdapter() {
        XCTAssertEqual(AppModel.interfaceToSelect(old: [usb, wifi], new: [usb, dock, wifi], selectedHasWiredLink: false), "en8")
    }

    func testRemovalOrWiFiOnlyChangesDontSwitch() {
        XCTAssertNil(AppModel.interfaceToSelect(old: [usb, wifi], new: [wifi], selectedHasWiredLink: false))
        XCTAssertNil(AppModel.interfaceToSelect(old: [], new: [usb, wifi], selectedHasWiredLink: false))
    }
}
