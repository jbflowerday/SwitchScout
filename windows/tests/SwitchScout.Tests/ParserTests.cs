using System.Text;
using SwitchScout.Core;

namespace SwitchScout.Tests;

/// Mirrors macos/Tests/SwitchScoutTests/ParserTests.swift and the STP case in FeatureTests.swift,
/// using the same hand-built frames so both platforms are held to the same expectations.
public class ParserTests
{
    private static byte[] Tlv(int type, byte[] value)
    {
        int h = (type << 9) | value.Length;
        return new[] { (byte)(h >> 8), (byte)(h & 0xff) }.Concat(value).ToArray();
    }

    private static byte[] Org(byte[] oui, byte sub, byte[] d) => Tlv(127, oui.Append(sub).Concat(d).ToArray());

    private static byte[] Utf8(string s) => Encoding.UTF8.GetBytes(s);

    private static byte[] Cat(params byte[][] parts) => parts.SelectMany(p => p).ToArray();

    [Fact]
    public void Lldp()
    {
        byte[] p8021 = { 0x00, 0x80, 0xc2 }, p8023 = { 0x00, 0x12, 0x0f }, med = { 0x00, 0x12, 0xbb };
        var f = Cat(
            new byte[] { 0x01, 0x80, 0xc2, 0, 0, 0x0e, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x88, 0xcc },
            Tlv(1, new byte[] { 4, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x00 }),
            Tlv(2, Cat(new byte[] { 5 }, Utf8("Gi1/0/24"))),
            Tlv(3, new byte[] { 0, 120 }),
            Tlv(4, Utf8("Desk 3.14")),
            Tlv(5, Utf8("core-sw1")),
            Tlv(6, Utf8("Cisco IOS Software")),
            Tlv(7, new byte[] { 0x00, 0x14, 0x00, 0x04 }),
            Tlv(8, new byte[] { 5, 1, 10, 0, 0, 2, 2, 0, 0, 0, 1, 0 }),
            Org(p8021, 1, new byte[] { 0x00, 0x0a }),                                  // PVID 10
            Org(p8021, 3, Cat(new byte[] { 0x00, 0x0a, 4 }, Utf8("DATA"))),
            Org(p8021, 3, Cat(new byte[] { 0x00, 0x14, 5 }, Utf8("VOICE"))),
            Org(p8021, 3, Cat(new byte[] { 0x00, 0x1e, 4 }, Utf8("MGMT"))),
            Org(p8023, 1, new byte[] { 0x03, 0x6c, 0x01, 0x00, 30 }),                  // autoneg on, 1000BASE-T FD
            Org(p8023, 4, new byte[] { 0x05, 0xee }),
            Org(med, 2, new byte[] { 1, 0x40, (0x14 << 1) & 0xff, 0x00 }),              // voice VLAN 20 tagged
            Tlv(0, Array.Empty<byte>()));

        var s = LldpParser.Parse(f);
        Assert.NotNull(s);
        Assert.Equal("aa:bb:cc:dd:ee:00", s!.ChassisId);
        Assert.Equal("Gi1/0/24", s.PortId);
        Assert.Equal("Desk 3.14", s.PortDescription);
        Assert.Equal("core-sw1", s.SystemName);
        Assert.Equal("Cisco IOS Software", s.SystemDescription);
        Assert.Equal(new[] { "10.0.0.2" }, s.ManagementAddresses);
        Assert.Equal(new[] { "Bridge" }, s.EnabledCapabilities);
        Assert.Equal(10, s.UntaggedVlan);
        Assert.Equal(new[] { 20, 30 }, s.TaggedVlans.Select(v => v.Id));
        Assert.Equal(20, s.VoiceVlan);
        Assert.True(s.AutoNegSupported);
        Assert.True(s.AutoNegEnabled);
        Assert.Equal("1000BASE-T full duplex", s.OperationalMau);
        Assert.Contains("1000BASE-T FD", s.AutoNegAdvertised);
        Assert.Equal(1518, s.MaxFrameSize);
    }

    [Fact]
    public void Cdp()
    {
        static byte[] T(int type, byte[] v)
        {
            int l = v.Length + 4;
            return new[] { (byte)(type >> 8), (byte)(type & 0xff), (byte)(l >> 8), (byte)(l & 0xff) }.Concat(v).ToArray();
        }

        var body = Cat(
            new byte[] { 0xaa, 0xaa, 0x03, 0x00, 0x00, 0x0c, 0x20, 0x00, 2, 180, 0, 0 },
            T(0x0001, Utf8("sw2.example")),
            T(0x0002, new byte[] { 0, 0, 0, 1, 1, 1, 0xcc, 0, 4, 192, 168, 5, 1 }),
            T(0x0003, Utf8("GigabitEthernet0/5")),
            T(0x0004, new byte[] { 0, 0, 0, 0x28 }),
            T(0x0006, Utf8("cisco WS-C2960")),
            T(0x000a, new byte[] { 0, 99 }),
            T(0x000b, new byte[] { 1 }));
        var f = Cat(
            new byte[] { 0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcc, 1, 2, 3, 4, 5, 6, (byte)(body.Length >> 8), (byte)(body.Length & 0xff) },
            body);

        var s = CdpParser.Parse(f);
        Assert.NotNull(s);
        Assert.Equal("sw2.example", s!.SystemName);
        Assert.Equal("GigabitEthernet0/5", s.PortId);
        Assert.Equal(new[] { "192.168.5.1" }, s.ManagementAddresses);
        Assert.Equal(99, s.UntaggedVlan);
        Assert.Equal("Full duplex", s.Duplex);
        Assert.Equal("cisco WS-C2960", s.Platform);
        Assert.Equal(new[] { "Switch", "IGMP" }, s.Capabilities);
        Assert.Equal(180, s.Ttl);
    }

    [Fact]
    public void RstpBpdu()
    {
        byte[] bpdu =
        {
            0, 0, 2, 0x02,
            0x3c,                                              // flags: designated(3<<2) + learning + forwarding
            0x80, 0x01, 0xaa, 0xbb, 0xcc, 0x00, 0x00, 0x01,    // root 32769 aa:bb:cc:00:00:01
            0, 0, 0, 4,                                        // cost 4
            0x80, 0x01, 0xaa, 0xbb, 0xcc, 0x00, 0x00, 0x02,    // bridge
            0x80, 0x18,                                        // port 128.24
            0, 0, 0x14, 0, 0x02, 0, 0x0f, 0, 0,                // age 0, max 20, hello 2, fwd 15, v1len
        };
        var f = Cat(StpParser.IeeeMulticast, new byte[] { 0, 1, 2, 3, 4, 5, 0, (byte)(bpdu.Length + 3), 0x42, 0x42, 0x03 }, bpdu);

        var s = StpParser.Parse(f);
        Assert.NotNull(s);
        Assert.Equal("RSTP", s!.ProtocolName);
        Assert.Equal("32769 / aa:bb:cc:00:00:01", s.RootId);
        Assert.Equal(4, s.RootPathCost);
        Assert.Equal("128.24", s.PortId);
        Assert.Equal("Designated", s.PortRole);
        Assert.True(s.Forwarding);
        Assert.Equal(2, s.HelloTime);
        Assert.Equal(20, s.MaxAge);
        Assert.False(s.SwitchIsRoot);
    }

    [Fact]
    public void FillGapsMergesWithoutOverwriting()
    {
        var lldp = new SwitchInfo("LLDP", "a") { PortId = "Gi1/0/1", UntaggedVlan = 10 };
        var cdp = new SwitchInfo("CDP", "a") { PortId = "GigabitEthernet1/0/1", Platform = "cisco C9300", UntaggedVlan = 20 };
        lldp.FillGaps(cdp);
        Assert.Equal("Gi1/0/1", lldp.PortId);
        Assert.Equal(10, lldp.UntaggedVlan);
        Assert.Equal("cisco C9300", lldp.Platform);
        Assert.Equal("LLDP + CDP", lldp.ProtocolName);
    }

    [Fact]
    public void RejectsNonDiscoveryFrames()
    {
        var junk = new byte[64];
        Assert.Null(LldpParser.Parse(junk));
        Assert.Null(CdpParser.Parse(junk));
        Assert.Null(StpParser.Parse(junk));
    }
}
