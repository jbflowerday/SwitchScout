using System.Text;

namespace SwitchScout.Core;

/// Minimal DNS wire format for the DNS test: an A query and its response (A and CNAME answers).
/// Replaces the macOS app's use of `dig`, so lookups can be sent from a chosen source address.
public static class DnsMessage
{
    public static byte[] BuildQuery(ushort id, string name)
    {
        var q = new List<byte>
        {
            (byte)(id >> 8), (byte)id,
            0x01, 0x00,             // recursion desired
            0, 1, 0, 0, 0, 0, 0, 0, // 1 question
        };
        foreach (var label in name.TrimEnd('.').Split('.'))
        {
            var bytes = Encoding.ASCII.GetBytes(label);
            if (bytes.Length is 0 or > 63) throw new ArgumentException($"Invalid DNS name: {name}");
            q.Add((byte)bytes.Length);
            q.AddRange(bytes);
        }
        q.AddRange(new byte[] { 0, 0, 1, 0, 1 });          // root, QTYPE A, QCLASS IN
        return q.ToArray();
    }

    private static readonly string[] RcodeNames = { "NOERROR", "FORMERR", "SERVFAIL", "NXDOMAIN", "NOTIMP", "REFUSED" };

    /// Returns the response status (NOERROR, NXDOMAIN…) and answers ("1.2.3.4", "CNAME host.example.").
    public static (ushort Id, string Status, List<string> Answers)? ParseResponse(ReadOnlySpan<byte> m)
    {
        if (m.Length < 12 || (m[2] & 0x80) == 0) return null;  // not a response
        ushort id = (ushort)Bytes.U16(m, 0);
        int rcode = m[3] & 0x0f;
        string status = rcode < RcodeNames.Length ? RcodeNames[rcode] : $"RCODE{rcode}";
        int qd = Bytes.U16(m, 4), an = Bytes.U16(m, 6);
        int off = 12;
        var answers = new List<string>();
        for (int i = 0; i < qd; i++)
        {
            if (ReadName(m, ref off) is null) return (id, status, answers);
            off += 4;
        }
        for (int i = 0; i < an && off < m.Length; i++)
        {
            if (ReadName(m, ref off) is null || off + 10 > m.Length) break;
            int type = Bytes.U16(m, off), rdlen = Bytes.U16(m, off + 8);
            off += 10;
            if (off + rdlen > m.Length) break;
            if (type == 1 && rdlen == 4) answers.Add(Bytes.Ipv4(m.Slice(off, 4)));
            else if (type == 5)
            {
                int p = off;
                if (ReadName(m, ref p) is string cname) answers.Add("CNAME " + cname);
            }
            off += rdlen;
        }
        return (id, status, answers);
    }

    /// Reads a (possibly compressed) name at `off`, advancing `off` past it.
    private static string? ReadName(ReadOnlySpan<byte> m, ref int off)
    {
        var sb = new StringBuilder();
        int p = off, jumps = 0;
        bool jumped = false;
        while (true)
        {
            if (p >= m.Length) return null;
            int len = m[p];
            if (len == 0) { p++; break; }
            if ((len & 0xc0) == 0xc0)
            {
                if (p + 1 >= m.Length || ++jumps > 16) return null;
                int target = (len & 0x3f) << 8 | m[p + 1];
                if (!jumped) { off = p + 2; jumped = true; }
                p = target;
                continue;
            }
            if (p + 1 + len > m.Length) return null;
            sb.Append(Encoding.ASCII.GetString(m.Slice(p + 1, len))).Append('.');
            p += 1 + len;
        }
        if (!jumped) off = p;
        return sb.Length == 0 ? "." : sb.ToString();
    }
}
