namespace SwitchScout.Core;

/// DHCPDISCOVER frame building and DHCPOFFER parsing for the rogue-DHCP probe.
/// No DHCPREQUEST is ever sent, so no lease is taken. Ported from macos/Sources/SwitchScout/DHCPProbe.swift.
public static class DhcpFrames
{
    public static byte[] DiscoverFrame(byte[] mac, uint xid)
    {
        var bootp = new List<byte>(new byte[236]);
        bootp[0] = 1; bootp[1] = 1; bootp[2] = 6;
        bootp[4] = (byte)(xid >> 24); bootp[5] = (byte)(xid >> 16); bootp[6] = (byte)(xid >> 8); bootp[7] = (byte)xid;
        bootp[10] = 0x80;                                  // broadcast flag: servers reply to ff:ff:ff:ff:ff:ff
        for (int i = 0; i < 6; i++) bootp[28 + i] = mac[i];
        bootp.AddRange(new byte[] { 0x63, 0x82, 0x53, 0x63 });   // magic cookie
        bootp.AddRange(new byte[] { 53, 1, 1 });                 // DHCPDISCOVER
        bootp.AddRange(new byte[] { 55, 3, 1, 3, 6 });           // request mask, router, DNS
        bootp.Add(255);
        while (bootp.Count < 300) bootp.Add(0);

        int udpLen = 8 + bootp.Count;
        var udp = new List<byte> { 0, 68, 0, 67, (byte)(udpLen >> 8), (byte)udpLen, 0, 0 };
        udp.AddRange(bootp);

        int ipLen = 20 + udp.Count;
        var ip = new byte[] { 0x45, 0, (byte)(ipLen >> 8), (byte)ipLen, 0, 0, 0, 0, 64, 17, 0, 0,
                              0, 0, 0, 0, 255, 255, 255, 255 };
        uint sum = 0;
        for (int i = 0; i < ip.Length; i += 2) sum += (uint)(ip[i] << 8 | ip[i + 1]);
        while (sum >> 16 != 0) sum = (sum & 0xffff) + (sum >> 16);
        ushort cs = (ushort)~sum;
        ip[10] = (byte)(cs >> 8); ip[11] = (byte)cs;

        var frame = new List<byte>(14 + ip.Length + udp.Count);
        frame.AddRange(Enumerable.Repeat((byte)0xff, 6));
        frame.AddRange(mac);
        frame.AddRange(new byte[] { 0x08, 0x00 });
        frame.AddRange(ip);
        frame.AddRange(udp);
        return frame.ToArray();
    }

    public static (uint Xid, DhcpServerSeen Server)? ParseOffer(ReadOnlySpan<byte> f)
    {
        int off = 12;
        if (Bytes.U16(f, off) == 0x8100) off += 4;
        if (Bytes.U16(f, off) != 0x0800) return null;
        off += 2;
        if (off + 20 > f.Length || f[off + 9] != 17) return null;
        off += (f[off] & 0x0f) * 4;
        if (off + 8 > f.Length || Bytes.U16(f, off) != 67) return null;
        off += 8;
        if (off > f.Length) return null;
        var b = f[off..];
        if (b.Length < 240 || b[0] != 2 || !b.Slice(236, 4).SequenceEqual(new byte[] { 0x63, 0x82, 0x53, 0x63 })) return null;

        string? serverId = null;
        int msgType = 0;
        int i = 240;
        while (i < b.Length)
        {
            int code = b[i];
            if (code == 255) break;
            if (code == 0) { i++; continue; }
            if (i + 1 >= b.Length) break;
            int len = b[i + 1];
            if (i + 2 + len > b.Length) break;
            if (code == 53 && len >= 1) msgType = b[i + 2];
            if (code == 54 && len == 4) serverId = Bytes.Ipv4(b.Slice(i + 2, 4));
            i += 2 + len;
        }
        if (msgType != 2) return null;                     // DHCPOFFER only
        return ((uint)Bytes.U32(b, 4), new DhcpServerSeen(serverId, Bytes.Mac(f[6..12]), Bytes.Ipv4(b.Slice(16, 4))));
    }
}
