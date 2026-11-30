using System.Globalization;
using System.Text;

namespace SwitchScout.Core;

/// Plain-text report and CSV export. Ported from macos/Sources/SwitchScout/History.swift.
public static class Report
{
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    public static string FormatDuration(int secs)
    {
        if (secs < 0 || (uint)secs == 0xffffffff) return "infinite";
        int d = secs / 86400, h = secs % 86400 / 3600, m = secs % 3600 / 60, s = secs % 60;
        var parts = new List<string>();
        if (d > 0) parts.Add($"{d}d");
        if (h > 0) parts.Add($"{h}h");
        if (m > 0) parts.Add($"{m}m");
        if (s > 0 || parts.Count == 0) parts.Add($"{s}s");
        return string.Join(" ", parts);
    }

    public static string VlanList(IEnumerable<VlanEntry> vlans) =>
        string.Join(", ", vlans.Select(v => v.Name is string n ? $"{v.Id} ({n})" : v.Id.ToString()));

    public static string AutoNegSummary(SwitchInfo s)
    {
        if (s.AutoNegSupported is null && s.AutoNegEnabled is null) return s.Duplex ?? "";
        return $"{(s.AutoNegSupported == true ? "supported" : "not supported")}, {(s.AutoNegEnabled == true ? "enabled" : "disabled")}";
    }

    public static string PingSummary(PingResult p) => p.Ok
        ? string.Format(Inv, "{0}/{1}, avg {2:0.0} ms, loss {3:0}%", p.Received, p.Sent, p.Avg ?? 0, p.LossPercent)
        : p.Error ?? "failed";

    public static string Text(TestRecord r)
    {
        var lines = new List<string>();
        void Add(string k, string? v) { if (!string.IsNullOrEmpty(v)) lines.Add($"{k}: {v}"); }
        void Section(string t) => lines.Add($"\n[{t}]");

        lines.Add($"SwitchScout report — {r.Date:g}");
        Add("Label", r.Label);
        Add("Interface", r.InterfaceName);
        var warnings = r.Warnings;
        if (warnings.Count > 0)
        {
            Section("Warnings");
            foreach (var w in warnings) lines.Add($"! {w}");
        }

        Section("Link");
        Add("Status", r.Link.Active ? "Up" : "Down");
        Add("Speed / duplex", r.Link.Media);
        Add("Auto-negotiation", r.Link.AutoNegotiation switch { true => "Enabled", false => "Fixed speed", null => null });
        Add("MTU", r.Link.Mtu?.ToString());
        Add("MAC", r.Link.Mac);

        Section("Switch");
        if (r.SwitchInfo is { } s)
        {
            Add("Protocol", s.ProtocolName);
            Add("Untagged VLAN", s.UntaggedVlan?.ToString());
            Add("Tagged VLANs", VlanList(s.TaggedVlans));
            Add("Voice VLAN", s.VoiceVlan?.ToString());
            Add("Switch port", s.PortId);
            Add("Port description", s.PortDescription);
            Add("Hostname", s.SystemName);
            Add("Management IP", string.Join(", ", s.ManagementAddresses));
            Add("Chassis ID", s.ChassisId);
            Add("Description", s.SystemDescription);
            Add("Platform", s.Platform);
            if (s.AutoNegSupported is not null && s.AutoNegEnabled is not null) Add("Auto-negotiation", AutoNegSummary(s));
            Add("Negotiated", s.OperationalMau ?? s.Duplex);
            Add("Max frame size", s.MaxFrameSize?.ToString());
            Add("PoE", s.Poe);
        }
        else lines.Add("No LLDP/CDP data");
        if (r.ObservedTags.Count > 0) Add("802.1Q tags seen", string.Join(", ", r.ObservedTags));

        if (r.Stp.Count > 0)
        {
            Section("Spanning tree");
            foreach (var t in r.Stp)
                lines.Add($"{t.ProtocolName}{(t.Vlan is int v ? $" VLAN {v}" : "")}: root {t.RootId}, cost {t.RootPathCost}, "
                          + $"switch {t.BridgeId} port {t.PortId}{(t.PortRole is string role ? $", {role}" : "")}{(t.TopologyChange ? ", TOPOLOGY CHANGE" : "")}");
        }

        Section("IP");
        foreach (var a in r.IP.IPv4) Add("IPv4", $"{a.Address}/{a.Prefix} (mask {a.Netmask})");
        foreach (var a in r.IP.IPv6) Add("IPv6", $"{a.Address}/{a.Prefix} [{a.Scope}]");
        Add("Gateway", r.IP.Gateway4);
        Add("IPv6 gateway", r.IP.Gateway6);
        Add("DNS", string.Join(", ", r.IP.DnsServers));
        Add("Search domains", string.Join(", ", r.IP.SearchDomains));

        Section("DHCP");
        if (r.Dhcp is { } d)
        {
            Add("Server", d.Server);
            Add("Domain", d.Domain);
            Add("Lease", d.LeaseSeconds is int ls ? FormatDuration(ls) : null);
            Add("Lease start", d.LeaseStart?.ToString("g"));
            Add("Lease expires", d.LeaseExpires?.ToString("g"));
        }
        else lines.Add("No DHCP lease");
        if (r.DhcpTiming is { } dt) Add("Time to address", dt.Seconds is double sec ? sec.ToString("0.0", Inv) + " s" : "none");
        foreach (var x in r.AdditionalDhcpServers) Add("! Additional DHCP server", $"{x.Name} ({x.ServerMac}) offered {x.OfferedIP}");

        if (r.Dns.Count > 0)
        {
            Section("DNS");
            foreach (var ds in r.Dns)
                lines.Add($"{ds.Server} ({ds.Source}): " + (ds.AllOk
                    ? string.Format(Inv, "OK, avg {0:0} ms", ds.AvgMs ?? 0)
                    : string.Join(", ", ds.Lookups.Where(l => !l.Ok).Select(l => $"{l.Name} {l.Status}"))));
        }

        Section("Ping");
        foreach (var p in r.Pings) lines.Add($"{p.Label} {p.Target}: {PingSummary(p)}");

        Section("Internet");
        Add("Public IPv4", r.PublicIP.IPv4);
        Add("Public IPv6", r.PublicIP.IPv6);
        Add("ISP", r.PublicIP.Isp);
        Add("Location", r.PublicIP.Location);
        if (r.Speed is { } sp)
        {
            Add("Download", sp.DownloadMbps.ToString("0.0", Inv) + " Mbps");
            Add("Upload", sp.UploadMbps.ToString("0.0", Inv) + " Mbps");
            Add("Idle latency", sp.IdleLatencyMs is double l ? l.ToString("0.0", Inv) + " ms" : null);
        }
        return string.Join("\n", lines).Replace("\n", Environment.NewLine);
    }

    public static string Csv(IEnumerable<TestRecord> records)
    {
        string[] header =
        {
            "Date", "Label", "Warnings", "Interface", "Switch", "Switch port", "Port description",
            "Untagged VLAN", "Tagged VLANs", "Voice VLAN", "Management IP", "PC link", "Switch negotiated",
            "IPv4", "Gateway", "DNS", "DHCP server", "DHCP seconds",
            "Gateway ping ms", "Public IPv4", "Download Mbps", "Upload Mbps", "STP root",
        };
        var sb = new StringBuilder();
        sb.Append(string.Join(",", header.Select(Esc))).Append('\n');
        foreach (var r in records)
        {
            var s = r.SwitchInfo;
            string[] row =
            {
                r.Date.ToString("s", Inv), r.Label, string.Join("; ", r.Warnings),
                r.InterfaceName, s?.SystemName ?? "", s?.PortId ?? "", s?.PortDescription ?? "",
                s?.UntaggedVlan?.ToString() ?? "", s is null ? "" : string.Join(" ", s.TaggedVlans.Select(v => v.Id)),
                s?.VoiceVlan?.ToString() ?? "", s?.ManagementAddresses.FirstOrDefault() ?? "",
                r.Link.Active ? r.Link.Media ?? "up" : "down", s?.OperationalMau ?? s?.Duplex ?? "",
                r.IP.IPv4.FirstOrDefault() is { } a ? $"{a.Address}/{a.Prefix}" : "", r.IP.Gateway4 ?? "",
                string.Join(" ", r.IP.DnsServers), r.Dhcp?.Server ?? "",
                r.DhcpTiming?.Seconds?.ToString("0.0", Inv) ?? "",
                r.Pings.FirstOrDefault(p => p.Label == "Gateway")?.Avg?.ToString("0.0", Inv) ?? "",
                r.PublicIP.IPv4 ?? "",
                r.Speed?.DownloadMbps.ToString("0.0", Inv) ?? "",
                r.Speed?.UploadMbps.ToString("0.0", Inv) ?? "",
                r.Stp.FirstOrDefault()?.RootId ?? "",
            };
            sb.Append(string.Join(",", row.Select(Esc))).Append('\n');
        }
        return sb.ToString();
    }

    private static string Esc(string s) =>
        s.IndexOfAny(new[] { ',', '"', '\n' }) >= 0 ? "\"" + s.Replace("\"", "\"\"") + "\"" : s;
}
