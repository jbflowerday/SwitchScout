using SwitchScout.Core;

namespace SwitchScout.Tests;

/// Mirrors macos/Tests/SwitchScoutTests/FeatureTests.swift, plus Windows-only pieces (DNS codec, history file).
public class FeatureTests
{
    [Fact]
    public void SpeedDuplexParsing()
    {
        Assert.Equal(new SpeedDuplex(1000, true), SpeedDuplex.Parse("1000BASE-T full duplex"));
        Assert.Equal(10000, SpeedDuplex.Parse("10GBASE-T").Mbps);
        Assert.False(SpeedDuplex.Parse("100BASE-TX half duplex").FullDuplex);
        Assert.Equal("2.5 Gbps full duplex", new SpeedDuplex(2500, true).Text);
    }

    [Fact]
    public void SpeedMismatchAndSlowLinkWarnings()
    {
        var r = new TestRecord
        {
            Link = new LinkStatus { Active = true, SpeedMbps = 100, FullDuplex = true, AutoNegotiation = true },
            SwitchInfo = new SwitchInfo("LLDP", "x") { OperationalMau = "1000BASE-T full duplex", AutoNegEnabled = true },
        };
        var w = r.Warnings;
        Assert.Contains(w, x => x.StartsWith("Speed mismatch"));
        Assert.Contains(w, x => x.Contains("100 Mbps"));
        Assert.DoesNotContain(w, x => x.StartsWith("Duplex mismatch"));
    }

    [Fact]
    public void NoWarningsWhenLinkDown()
    {
        var r = new TestRecord { Link = new LinkStatus { Active = false, SpeedMbps = 10 } };
        Assert.Empty(r.Warnings);
    }

    [Fact]
    public void CsvEscaping()
    {
        var csv = Report.Csv(new[] { new TestRecord { Label = "Room 1, \"Desk\"" } });
        Assert.Contains("\"Room 1, \"\"Desk\"\"\"", csv);
    }

    [Fact]
    public void DhcpOfferParsingAndAdditionalServers()
    {
        byte[] mac = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55 };
        var offer = DhcpFrames.DiscoverFrame(mac, 0xdeadbeef);
        int bootp = 14 + 20 + 8;
        offer[bootp] = 2;
        offer[bootp - 8] = 0; offer[bootp - 7] = 67;
        new byte[] { 10, 0, 0, 50 }.CopyTo(offer, bootp + 16);
        int opts = bootp + 240;
        var tail = new byte[] { 53, 1, 2, 54, 4, 10, 0, 0, 9, 255 };
        tail.CopyTo(offer, opts);

        var parsed = DhcpFrames.ParseOffer(offer);
        Assert.NotNull(parsed);
        var (xid, s) = parsed!.Value;
        Assert.Equal(0xdeadbeefu, xid);
        Assert.Equal("10.0.0.9", s.ServerId);
        Assert.Equal("10.0.0.50", s.OfferedIP);

        var r = new TestRecord
        {
            Dhcp = new DhcpInfo { Server = "10.0.0.1" },
            DhcpServers = new() { new DhcpServerSeen("10.0.0.1", "a", "10.0.0.2"), s },
        };
        Assert.Equal(new[] { "10.0.0.9" }, r.AdditionalDhcpServers.Select(x => x.ServerId));
        r.DhcpServers = new() { new DhcpServerSeen("10.0.0.1", "a", "10.0.0.2") };
        Assert.Empty(r.AdditionalDhcpServers);
    }

    [Fact]
    public void DiscoverFrameHasValidIpChecksum()
    {
        var f = DhcpFrames.DiscoverFrame(new byte[6], 1);
        uint sum = 0;
        for (int i = 14; i < 34; i += 2) sum += (uint)(f[i] << 8 | f[i + 1]);
        while (sum >> 16 != 0) sum = (sum & 0xffff) + (sum >> 16);
        Assert.Equal(0xffffu, sum);
        Assert.Equal(14 + 20 + 8 + 300, f.Length);
    }

    [Fact]
    public void DnsQueryAndCompressedResponse()
    {
        var q = DnsMessage.BuildQuery(0x1234, "www.example.com");
        Assert.Equal(new byte[] { 0x12, 0x34, 0x01, 0x00 }, q[..4]);

        // Response: www.example.com CNAME example.com (compressed), example.com A 93.184.216.34
        var resp = new List<byte>(q);
        resp[2] = 0x81; resp[3] = 0x80;          // response, RA, NOERROR
        resp[7] = 2;                             // ANCOUNT = 2
        resp.AddRange(new byte[] { 0xc0, 12, 0, 5, 0, 1, 0, 0, 0, 60, 0, 2, 0xc0, 16 });     // CNAME -> ptr to "example.com"
        resp.AddRange(new byte[] { 0xc0, 16, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 93, 184, 216, 34 });

        var parsed = DnsMessage.ParseResponse(resp.ToArray());
        Assert.NotNull(parsed);
        Assert.Equal((ushort)0x1234, parsed!.Value.Id);
        Assert.Equal("NOERROR", parsed.Value.Status);
        Assert.Equal(new[] { "CNAME example.com.", "93.184.216.34" }, parsed.Value.Answers);
    }

    [Fact]
    public void DnsNxDomain()
    {
        var q = DnsMessage.BuildQuery(7, "nope.invalid");
        q[2] = 0x81; q[3] = 0x83;
        Assert.Equal("NXDOMAIN", DnsMessage.ParseResponse(q)!.Value.Status);
    }

    [Fact]
    public void HistoryRoundTrip()
    {
        var path = Path.Combine(Path.GetTempPath(), $"switchscout-test-{Guid.NewGuid():N}.json");
        try
        {
            var store = new HistoryStore(path);
            var rec = new TestRecord
            {
                Label = "Desk 1",
                SwitchInfo = new SwitchInfo("LLDP", "aa") { PortId = "Gi1/0/1", Vlans = { new VlanEntry(10, "DATA") } },
                Stp = { new StpInfo { ProtocolName = "RSTP", RootMac = "a", BridgeMac = "b", PortId = "128.1" } },
                Pings = { new PingResult { Label = "Gateway", Target = "10.0.0.1", Sent = 5, Received = 5, Avg = 1.2 } },
            };
            store.Add(rec);
            var reloaded = new HistoryStore(path).Records.Single();
            Assert.Equal("Desk 1", reloaded.Label);
            Assert.Equal("Gi1/0/1", reloaded.SwitchInfo!.PortId);
            Assert.Equal("DATA", reloaded.SwitchInfo.Vlans.Single().Name);
            Assert.Equal("RSTP", reloaded.Stp.Single().ProtocolName);
            Assert.Equal(1.2, reloaded.Pings.Single().Avg);
            Assert.Contains("Desk 1", Report.Text(reloaded));
        }
        finally { File.Delete(path); }
    }
}
