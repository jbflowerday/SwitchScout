using System.Text.Json.Serialization;

namespace SwitchScout.Core;

// Ported from the model types in macos/Sources/SwitchScout (NetworkInfo, Checks, DHCPProbe, Diagnostics, History).

public sealed record NetInterface(string Id, string Name, string Description, bool IsWired)
{
    /// Npcap device name for this adapter.
    public string CaptureName => @"\Device\NPF_" + Id;
    public string Label => Description.Length == 0 || Description == Name ? Name : $"{Name} ({Description})";
}

public sealed class LinkStatus
{
    public bool Active { get; set; }
    public long? SpeedMbps { get; set; }
    public bool? FullDuplex { get; set; }
    /// True when the adapter's Speed & Duplex setting is Auto Negotiation (null if the driver doesn't say).
    public bool? AutoNegotiation { get; set; }
    public int? Mtu { get; set; }
    public string? Mac { get; set; }

    [JsonIgnore]
    public string? Media
    {
        get
        {
            var sd = new SpeedDuplex(SpeedMbps, FullDuplex);
            return sd.Text.Length == 0 ? null : sd.Text;
        }
    }
}

public sealed record IPv4Addr(string Address, string Netmask, int Prefix);
public sealed record IPv6Addr(string Address, int Prefix, string Scope);

public sealed class IPConfig
{
    public List<IPv4Addr> IPv4 { get; set; } = new();
    public List<IPv6Addr> IPv6 { get; set; } = new();
    public string? Gateway4 { get; set; }
    public string? Gateway6 { get; set; }
    public List<string> DnsServers { get; set; } = new();
    public List<string> SearchDomains { get; set; } = new();
}

public sealed class DhcpInfo
{
    public string? AssignedIP { get; set; }
    public string? Server { get; set; }
    public string? SubnetMask { get; set; }
    public List<string> Routers { get; set; } = new();
    public List<string> Dns { get; set; } = new();
    public string? Domain { get; set; }
    public int? LeaseSeconds { get; set; }
    public DateTime? LeaseStart { get; set; }
    public DateTime? LeaseExpires { get; set; }
}

public sealed class DhcpTiming
{
    public double? Seconds { get; set; }
    public bool SelfAssigned { get; set; }
    public bool TimedOut { get; set; }
}

/// One DHCP server that answered the probe.
public sealed record DhcpServerSeen(string? ServerId, string ServerMac, string OfferedIP)
{
    [JsonIgnore] public string Name => ServerId ?? ServerMac;
}

public sealed class PingResult
{
    public required string Label { get; init; }
    public required string Target { get; init; }
    public int Sent { get; set; }
    public int Received { get; set; }
    public double LossPercent { get; set; } = 100;
    public double? Min { get; set; }
    public double? Avg { get; set; }
    public double? Max { get; set; }
    public string? Error { get; set; }
    [JsonIgnore] public bool Ok => Received > 0;
    [JsonIgnore] public bool Pending => Sent == 0 && Error == null;
}

public sealed class PublicIpResult
{
    public string? IPv4 { get; set; }
    public string? IPv6 { get; set; }
    public string? Isp { get; set; }
    public string? Location { get; set; }
}

public sealed class SpeedtestResult
{
    public double DownloadMbps { get; set; }
    public double UploadMbps { get; set; }
    public double? IdleLatencyMs { get; set; }
    public string? Server { get; set; }
}

public sealed class DnsLookup
{
    public required string Name { get; init; }
    public string Status { get; set; } = "TIMEOUT";   // NOERROR, NXDOMAIN, SERVFAIL, TIMEOUT…
    public int? TimeMs { get; set; }
    public List<string> Answers { get; set; } = new();
    [JsonIgnore] public bool Ok => Status == "NOERROR" && Answers.Count > 0;
}

public sealed class DnsServerResult
{
    public required string Server { get; init; }
    public required string Source { get; init; }      // "Configured", "DHCP", "Reference"
    public List<DnsLookup> Lookups { get; set; } = new();
    [JsonIgnore] public bool AllOk => Lookups.Count > 0 && Lookups.All(l => l.Ok);
    [JsonIgnore]
    public double? AvgMs
    {
        get
        {
            var t = Lookups.Where(l => l.TimeMs.HasValue).Select(l => (double)l.TimeMs!.Value).ToList();
            return t.Count == 0 ? null : t.Average();
        }
    }
}

/// A complete snapshot of one port test.
public sealed class TestRecord
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime Date { get; set; } = DateTime.Now;
    public string Label { get; set; } = "";
    public string Interface { get; set; } = "";
    public string InterfaceName { get; set; } = "";
    public LinkStatus Link { get; set; } = new();
    public SwitchInfo? SwitchInfo { get; set; }
    public List<StpInfo> Stp { get; set; } = new();
    public List<int> ObservedTags { get; set; } = new();
    public IPConfig IP { get; set; } = new();
    public DhcpInfo? Dhcp { get; set; }
    public DhcpTiming? DhcpTiming { get; set; }
    public List<DhcpServerSeen>? DhcpServers { get; set; }
    public List<PingResult> Pings { get; set; } = new();
    public List<DnsServerResult> Dns { get; set; } = new();
    public PublicIpResult PublicIP { get; set; } = new();
    public SpeedtestResult? Speed { get; set; }

    [JsonIgnore] public IReadOnlyList<string> Warnings => Core.Warnings.List(this);

    /// DHCP servers that answered besides the one that issued this PC's lease.
    [JsonIgnore]
    public IReadOnlyList<DhcpServerSeen> AdditionalDhcpServers
    {
        get
        {
            if (DhcpServers is null) return Array.Empty<DhcpServerSeen>();
            if (Dhcp?.Server is string lease) return DhcpServers.Where(s => s.ServerId != lease).ToList();
            return DhcpServers.Count > 1 ? DhcpServers : Array.Empty<DhcpServerSeen>();
        }
    }

    [JsonIgnore]
    public string Title => Label.Length > 0 ? Label
        : SwitchInfo is { } s ? $"{s.SystemName ?? "?"} {s.PortId}".Trim() : InterfaceName;
}
