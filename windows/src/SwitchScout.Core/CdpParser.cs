namespace SwitchScout.Core;

/// Cisco Discovery Protocol. Ported from macos/Sources/SwitchScout/DiscoveryParsers.swift.
public static class CdpParser
{
    public static readonly byte[] Multicast = { 0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcc };

    public static SwitchInfo? Parse(ReadOnlySpan<byte> f)
    {
        if (f.Length <= 26 || !f[..6].SequenceEqual(Multicast)) return null;
        int off = 12;
        if (Bytes.U16(f, off) == 0x8100) off += 4;
        off += 2;                                          // 802.3 length
        // LLC/SNAP: AA AA 03 00 00 0C 20 00
        if (off + 8 > f.Length || f[off] != 0xAA || f[off + 1] != 0xAA || Bytes.U16(f, off + 6) != 0x2000) return null;
        off += 8;
        if (off + 4 > f.Length) return null;
        var info = new SwitchInfo("CDP", Bytes.Mac(f[6..12])) { Ttl = f[off + 1] };
        off += 4;                                          // version, ttl, checksum

        while (off + 4 <= f.Length)
        {
            int type = Bytes.U16(f, off);
            int len = Bytes.U16(f, off + 2);
            if (len < 4 || off + len > f.Length) break;
            var v = f.Slice(off + 4, len - 4);
            off += len;

            switch (type)
            {
                case 0x0001:
                    info.ChassisId = Bytes.String(v);
                    info.SystemName ??= Bytes.String(v);
                    break;
                case 0x0002:
                case 0x0016:
                    foreach (var a in Addresses(v))
                    {
                        if (info.ManagementAddresses.Contains(a)) continue;
                        // 0x0016 (management) first, then 0x0002
                        if (type == 0x0016) info.ManagementAddresses.Insert(0, a);
                        else info.ManagementAddresses.Add(a);
                    }
                    break;
                case 0x0003: info.PortId = Bytes.String(v); break;
                case 0x0004:
                {
                    var names = CapabilityNames(Bytes.U32(v, 0));
                    info.Capabilities = names;
                    info.EnabledCapabilities = new(names);
                    break;
                }
                case 0x0005: info.SystemDescription = Bytes.String(v); break;
                case 0x0006: info.Platform = Bytes.String(v); break;
                case 0x000A: info.UntaggedVlan = Bytes.U16(v, 0); break;
                case 0x000B: info.Duplex = v.Length > 0 && v[0] == 1 ? "Full duplex" : "Half duplex"; break;
                case 0x000E:
                    if (v.Length >= 3) info.VoiceVlan = Bytes.U16(v, 1);
                    break;
                case 0x0014: info.SystemName = Bytes.String(v); break;
            }
        }
        return info;
    }

    private static List<string> Addresses(ReadOnlySpan<byte> v)
    {
        var output = new List<string>();
        int count = Bytes.U32(v, 0);
        int i = 4;
        for (int n = 0; n < Math.Min(count, 16); n++)
        {
            if (i + 2 > v.Length) break;
            int ptype = v[i], plen = v[i + 1];
            var proto = i + 2 + plen <= v.Length ? v.Slice(i + 2, plen) : ReadOnlySpan<byte>.Empty;
            i += 2 + plen;
            if (i + 2 > v.Length) break;
            int alen = Bytes.U16(v, i);
            i += 2;
            if (i + alen > v.Length) break;
            var a = v.Slice(i, alen);
            i += alen;
            if (ptype == 1 && proto.Length == 1 && proto[0] == 0xCC && alen == 4) output.Add(Bytes.Ipv4(a));
            else if (alen == 16) output.Add(Bytes.Ipv6(a));
        }
        return output;
    }

    private static readonly string[] CapNames =
        { "Router", "TB Bridge", "SR Bridge", "Switch", "Host", "IGMP", "Repeater",
          "VoIP Phone", "Remotely Managed", "CVTA", "Two-port MAC Relay" };

    public static List<string> CapabilityNames(int bits) =>
        CapNames.Where((_, i) => (bits & (1 << i)) != 0).ToList();
}
