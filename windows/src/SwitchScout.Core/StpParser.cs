namespace SwitchScout.Core;

/// One spanning-tree BPDU as seen from this port. Ported from macos/Sources/SwitchScout/STPParser.swift.
public sealed class StpInfo
{
    public required string ProtocolName { get; set; }  // STP, RSTP, MSTP, PVST+, Rapid PVST+
    public int? Vlan { get; set; }                     // PVST+ only
    public int RootPriority { get; set; }
    public required string RootMac { get; set; }
    public int RootPathCost { get; set; }
    public int BridgePriority { get; set; }
    public required string BridgeMac { get; set; }
    public required string PortId { get; set; }        // "priority.number"
    public string? PortRole { get; set; }              // RSTP/MSTP only: role of the switch's port
    public bool? Forwarding { get; set; }
    public bool? Learning { get; set; }
    public bool TopologyChange { get; set; }
    public double MaxAge { get; set; }
    public double HelloTime { get; set; }
    public double ForwardDelay { get; set; }
    public DateTime ReceivedAt { get; set; } = DateTime.Now;

    public string RootId => $"{RootPriority} / {RootMac}";
    public string BridgeId => $"{BridgePriority} / {BridgeMac}";
    public bool SwitchIsRoot => RootMac == BridgeMac && RootPriority == BridgePriority;
    public int Key => Vlan ?? -1;
}

public static class StpParser
{
    public static readonly byte[] IeeeMulticast = { 0x01, 0x80, 0xc2, 0x00, 0x00, 0x00 };
    public static readonly byte[] PvstMulticast = { 0x01, 0x00, 0x0c, 0xcc, 0xcc, 0xcd };

    private static readonly string[] Roles = { "Unknown", "Alternate/Backup", "Root", "Designated" };

    public static StpInfo? Parse(ReadOnlySpan<byte> f)
    {
        if (f.Length <= 20) return null;
        var dst = f[..6];
        bool isPvst = dst.SequenceEqual(PvstMulticast);
        if (!isPvst && !dst.SequenceEqual(IeeeMulticast)) return null;
        int off = 12;
        if (Bytes.U16(f, off) == 0x8100) off += 4;
        if (Bytes.U16(f, off) > 1500) return null;        // 802.3 length, not an EtherType
        off += 2;

        if (isPvst)
        {
            // LLC/SNAP AA AA 03 00 00 0C 01 0B
            if (off + 8 > f.Length || f[off] != 0xAA || Bytes.U16(f, off + 6) != 0x010B) return null;
            off += 8;
        }
        else
        {
            if (off + 3 > f.Length || f[off] != 0x42 || f[off + 1] != 0x42) return null;
            off += 3;
        }

        var b = f[off..];
        if (b.Length < 4 || Bytes.U16(b, 0) != 0) return null;
        int version = b[2], type = b[3];
        if (type == 0x80 || b.Length < 35) return null;   // ignore TCN BPDUs

        int flags = b[4];
        int port = Bytes.U16(b, 25);
        bool rapid = version >= 2;

        var info = new StpInfo
        {
            ProtocolName = version == 3 ? "MSTP" : rapid ? "RSTP" : "STP",
            RootPriority = Bytes.U16(b, 5),
            RootMac = Bytes.Mac(b[7..13]),
            RootPathCost = Bytes.U32(b, 13),
            BridgePriority = Bytes.U16(b, 17),
            BridgeMac = Bytes.Mac(b[19..25]),
            PortId = $"{port >> 8}.{port & 0xff}",
            TopologyChange = (flags & 0x01) != 0,
            MaxAge = Bytes.U16(b, 29) / 256.0,
            HelloTime = Bytes.U16(b, 31) / 256.0,
            ForwardDelay = Bytes.U16(b, 33) / 256.0,
        };

        if (rapid)
        {
            info.PortRole = Roles[(flags >> 2) & 3];
            info.Learning = (flags & 0x10) != 0;
            info.Forwarding = (flags & 0x20) != 0;
        }

        if (isPvst)
        {
            info.ProtocolName = rapid ? "Rapid PVST+" : "PVST+";
            // Originating VLAN TLV (type 0, length 2) follows the BPDU.
            int t = rapid ? 36 : 35;
            while (t + 6 <= b.Length)
            {
                if (Bytes.U16(b, t) == 0 && Bytes.U16(b, t + 2) == 2) { info.Vlan = Bytes.U16(b, t + 4); break; }
                t += 1;
            }
        }
        return info;
    }
}
