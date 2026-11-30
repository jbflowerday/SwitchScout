using System.Globalization;
using System.Text.RegularExpressions;

namespace SwitchScout.Core;

/// Link speed/duplex, from the adapter or parsed from an LLDP MAU description ("1000BASE-T full duplex").
/// Ported from macos/Sources/SwitchScout/Checks.swift.
public readonly record struct SpeedDuplex(long? Mbps, bool? FullDuplex)
{
    private static readonly Regex Leading = new(@"^\s*(\d+)\s*(g?)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static SpeedDuplex Parse(string? s)
    {
        if (s is null) return default;
        s = s.ToLowerInvariant();
        long? mbps = null;
        var m = Leading.Match(s);
        if (m.Success && long.TryParse(m.Groups[1].Value, out var n)) mbps = m.Groups[2].Value == "g" ? n * 1000 : n;
        bool? full = s.Contains("full") ? true : s.Contains("half") ? false : null;
        return new SpeedDuplex(mbps, full);
    }

    public string? SpeedText => Mbps is long v
        ? v >= 1000 ? (v % 1000 == 0 ? $"{v / 1000} Gbps" : (v / 1000.0).ToString("0.0", CultureInfo.InvariantCulture) + " Gbps") : $"{v} Mbps"
        : null;

    public string? DuplexText => FullDuplex is bool f ? (f ? "full duplex" : "half duplex") : null;

    public string Text => string.Join(" ", new[] { SpeedText, DuplexText }.Where(x => x != null));
}

/// Plain warnings about things that commonly indicate a bad drop.
public static class Warnings
{
    public static IReadOnlyList<string> List(TestRecord r)
    {
        var output = new List<string>();
        if (!r.Link.Active) return output;
        var local = new SpeedDuplex(r.Link.SpeedMbps, r.Link.FullDuplex);
        var sw = SpeedDuplex.Parse(r.SwitchInfo?.OperationalMau);
        bool? swDuplex = sw.FullDuplex ?? (r.SwitchInfo?.Duplex is string d ? d.ToLowerInvariant().Contains("full") : null);

        if (sw.Mbps is long a && local.Mbps is long b && a != b)
            output.Add($"Speed mismatch: switch reports {sw.SpeedText}, PC {local.SpeedText}");
        if (swDuplex is bool sd && local.FullDuplex is bool ld && sd != ld)
            output.Add($"Duplex mismatch: switch {(sd ? "full" : "half")}, PC {(ld ? "full" : "half")} duplex");
        if (local.Mbps is long mbps && mbps <= 100)
            output.Add($"Link is only {local.SpeedText} — check the cable and termination");
        if (local.FullDuplex == false) output.Add("Link is half duplex");
        if (r.SwitchInfo?.AutoNegEnabled == false) output.Add("Auto-negotiation is disabled on the switch port");
        if (r.Link.AutoNegotiation == false) output.Add("PC adapter is set to a fixed speed (auto-negotiation off)");

        var v4 = r.IP.IPv4;
        if (v4.Count > 0 && (v4.All(x => x.Address.StartsWith("169.254.")) || r.DhcpTiming?.SelfAssigned == true))
            output.Add("Self-assigned 169.254.x.x address — no DHCP server answered");
        if (r.Stp.Any(s => s.TopologyChange)) output.Add("Spanning tree topology change in progress");
        return output;
    }
}
