using System.Globalization;

namespace SwitchScout.Core;

/// LLDP (IEEE 802.1AB). Ported from macos/Sources/SwitchScout/DiscoveryParsers.swift.
public static class LldpParser
{
    public const int EtherType = 0x88cc;

    public static SwitchInfo? Parse(ReadOnlySpan<byte> f)
    {
        if (f.Length <= 16) return null;
        int off = 12;
        int type = Bytes.U16(f, off);
        if (type == 0x8100) { off += 4; type = Bytes.U16(f, off); }
        if (type != EtherType) return null;
        off += 2;

        var info = new SwitchInfo("LLDP", Bytes.Mac(f[6..12]));
        while (off + 2 <= f.Length)
        {
            int hdr = Bytes.U16(f, off);
            int tlvType = hdr >> 9;
            int len = hdr & 0x1ff;
            off += 2;
            if (off + len > f.Length) break;
            var v = f.Slice(off, len);
            off += len;

            switch (tlvType)
            {
                case 0: return info;
                case 1: info.ChassisId = IdString(v, isPort: false); break;
                case 2: info.PortId = IdString(v, isPort: true); break;
                case 3: info.Ttl = Bytes.U16(v, 0); break;
                case 4: info.PortDescription = Bytes.String(v); break;
                case 5: info.SystemName = Bytes.String(v); break;
                case 6: info.SystemDescription = Bytes.String(v); break;
                case 7:
                    info.Capabilities = CapabilityNames(Bytes.U16(v, 0));
                    info.EnabledCapabilities = CapabilityNames(Bytes.U16(v, 2));
                    break;
                case 8:
                    if (ManagementAddress(v) is string a && !info.ManagementAddresses.Contains(a))
                        info.ManagementAddresses.Add(a);
                    break;
                case 127: ParseOrgSpecific(v, info); break;
            }
        }
        return info;
    }

    private static string? IdString(ReadOnlySpan<byte> v, bool isPort)
    {
        if (v.Length == 0) return null;
        int sub = v[0];
        var body = v[1..];
        int macSubtype = isPort ? 3 : 4;
        int netSubtype = isPort ? 4 : 5;
        if (sub == macSubtype && body.Length == 6) return Bytes.Mac(body);
        if (sub == netSubtype) return NetworkAddress(body);
        return Bytes.String(body);
    }

    private static string NetworkAddress(ReadOnlySpan<byte> b)
    {
        if (b.Length == 0) return "";
        int fam = b[0];
        var a = b[1..];
        if (fam == 1 && a.Length == 4) return Bytes.Ipv4(a);
        if (fam == 2 && a.Length == 16) return Bytes.Ipv6(a);
        return Bytes.Mac(a);
    }

    private static string? ManagementAddress(ReadOnlySpan<byte> v)
    {
        if (v.Length < 2) return null;
        int strLen = v[0];                       // includes the subtype byte
        if (strLen < 1 || 1 + strLen > v.Length) return null;
        return NetworkAddress(v.Slice(1, strLen));
    }

    private static readonly string[] CapNames =
        { "Other", "Repeater", "Bridge", "WLAN AP", "Router", "Telephone", "DOCSIS", "Station", "C-VLAN", "S-VLAN", "TPMR" };

    public static List<string> CapabilityNames(int bits) =>
        CapNames.Where((_, i) => (bits & (1 << i)) != 0).ToList();

    private static void ParseOrgSpecific(ReadOnlySpan<byte> v, SwitchInfo info)
    {
        if (v.Length < 4) return;
        int oui = v[0] << 16 | v[1] << 8 | v[2];
        int sub = v[3];
        var d = v[4..];

        switch ((oui, sub))
        {
            case (0x0080C2, 1):                              // Port VLAN ID (untagged)
            {
                int pvid = Bytes.U16(d, 0);
                if (pvid != 0) info.UntaggedVlan = pvid;
                break;
            }
            case (0x0080C2, 3):                              // VLAN Name
            {
                if (d.Length < 3) return;
                int vid = Bytes.U16(d, 0);
                int nameLen = d[2];
                string? name = d.Length >= 3 + nameLen ? Bytes.String(d.Slice(3, nameLen)) : null;
                if (!info.Vlans.Any(e => e.Id == vid))
                    info.Vlans.Add(new VlanEntry(vid, string.IsNullOrEmpty(name) ? null : name));
                break;
            }
            case (0x00120F, 1):                              // MAC/PHY configuration/status
                if (d.Length < 5) return;
                info.AutoNegSupported = (d[0] & 0x01) != 0;
                info.AutoNegEnabled = (d[0] & 0x02) != 0;
                info.AutoNegAdvertised = PmdCapabilities(Bytes.U16(d, 1));
                info.OperationalMau = MauType(Bytes.U16(d, 3));
                break;
            case (0x00120F, 2):                              // Power via MDI
            {
                if (d.Length < 3) return;
                var s = (d[0] & 0x02) != 0 ? "PoE supported" : "PoE not supported";
                if ((d[0] & 0x04) != 0) s += ", enabled";
                if (d[2] > 0) s += $", class {d[2] - 1}";
                if (d.Length >= 8)
                {
                    double allocated = Bytes.U16(d, 6) / 10.0;
                    if (allocated > 0) s += ", " + allocated.ToString("0.0", CultureInfo.InvariantCulture) + " W allocated";
                }
                info.Poe = s;
                break;
            }
            case (0x00120F, 4):                              // Max frame size
                info.MaxFrameSize = Bytes.U16(d, 0);
                break;
            case (0x0012BB, 2):                              // LLDP-MED network policy
            {
                if (d.Length < 4) return;
                int app = d[0];
                int val = d[1] << 16 | d[2] << 8 | d[3];
                bool tagged = ((val >> 22) & 1) == 1;
                int vlan = (val >> 9) & 0xfff;
                if (app == 1 && tagged && vlan > 0) info.VoiceVlan = vlan;
                break;
            }
        }
    }

    private static readonly (int Bit, string Name)[] PmdTable =
    {
        (0x4000, "10BASE-T HD"), (0x2000, "10BASE-T FD"), (0x1000, "10BASE-T4"),
        (0x0800, "100BASE-TX HD"), (0x0400, "100BASE-TX FD"),
        (0x0200, "100BASE-T2 HD"), (0x0100, "100BASE-T2 FD"),
        (0x0080, "PAUSE"), (0x0040, "Asym PAUSE"), (0x0020, "Sym PAUSE"), (0x0010, "Asym+Sym PAUSE"),
        (0x0008, "1000BASE-X HD"), (0x0004, "1000BASE-X FD"),
        (0x0002, "1000BASE-T HD"), (0x0001, "1000BASE-T FD"),
    };

    public static List<string> PmdCapabilities(int bits) =>
        PmdTable.Where(e => (bits & e.Bit) != 0).Select(e => e.Name).ToList();

    private static readonly Dictionary<int, string> MauTable = new()
    {
        [10] = "10BASE-T half duplex", [11] = "10BASE-T full duplex",
        [15] = "100BASE-TX half duplex", [16] = "100BASE-TX full duplex",
        [17] = "100BASE-FX half duplex", [18] = "100BASE-FX full duplex",
        [21] = "1000BASE-X half duplex", [22] = "1000BASE-X full duplex",
        [23] = "1000BASE-LX half duplex", [24] = "1000BASE-LX full duplex",
        [25] = "1000BASE-SX half duplex", [26] = "1000BASE-SX full duplex",
        [27] = "1000BASE-CX half duplex", [28] = "1000BASE-CX full duplex",
        [29] = "1000BASE-T half duplex", [30] = "1000BASE-T full duplex",
        [31] = "10GBASE-X", [33] = "10GBASE-R", [35] = "10GBASE-LR", [36] = "10GBASE-SR",
    };

    public static string MauType(int t) => MauTable.TryGetValue(t, out var s) ? s : $"MAU type {t}";
}
