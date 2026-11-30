using System.Net;
using System.Text;

namespace SwitchScout.Core;

/// Big-endian byte helpers. Ported from Bytes in macos/Sources/SwitchScout/SwitchInfo.swift.
/// Out-of-range reads return 0 rather than throwing, matching the Swift version.
public static class Bytes
{
    public static int U16(ReadOnlySpan<byte> b, int i) =>
        i >= 0 && i + 1 < b.Length ? b[i] << 8 | b[i + 1] : 0;

    public static int U32(ReadOnlySpan<byte> b, int i) =>
        i >= 0 && i + 3 < b.Length ? (int)((uint)b[i] << 24 | (uint)b[i + 1] << 16 | (uint)b[i + 2] << 8 | b[i + 3]) : 0;

    public static string Mac(ReadOnlySpan<byte> b)
    {
        var sb = new StringBuilder(b.Length * 3);
        for (int i = 0; i < b.Length; i++)
        {
            if (i > 0) sb.Append(':');
            sb.Append(b[i].ToString("x2"));
        }
        return sb.ToString();
    }

    /// UTF-8 decode, trimming whitespace and control characters at both ends.
    public static string String(ReadOnlySpan<byte> b) =>
        Encoding.UTF8.GetString(b).Trim(TrimChars).Trim();

    private static readonly char[] TrimChars =
        Enumerable.Range(0, 0x20).Concat(Enumerable.Range(0x7f, 0x21)).Select(c => (char)c).ToArray();

    public static string Ipv4(ReadOnlySpan<byte> b)
    {
        var parts = new string[b.Length];
        for (int i = 0; i < b.Length; i++) parts[i] = b[i].ToString();
        return string.Join('.', parts);
    }

    public static string Ipv6(ReadOnlySpan<byte> b) =>
        b.Length == 16 ? new IPAddress(b).ToString() : Mac(b);
}
