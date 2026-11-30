namespace SwitchScout.Core;

public sealed record VlanEntry(int Id, string? Name);

/// Everything we learned about the upstream switch from one LLDP or CDP frame.
/// Ported from macos/Sources/SwitchScout/SwitchInfo.swift.
public sealed class SwitchInfo
{
    public SwitchInfo(string protocolName, string sourceMac)
    {
        ProtocolName = protocolName;
        SourceMac = sourceMac;
    }

    public string ProtocolName { get; set; }          // "LLDP" or "CDP"
    public string SourceMac { get; set; }
    public DateTime ReceivedAt { get; set; } = DateTime.Now;

    public string? ChassisId { get; set; }
    public string? PortId { get; set; }
    public string? PortDescription { get; set; }
    public string? SystemName { get; set; }
    public string? SystemDescription { get; set; }
    public string? Platform { get; set; }
    public List<string> ManagementAddresses { get; set; } = new();
    public List<string> Capabilities { get; set; } = new();
    public List<string> EnabledCapabilities { get; set; } = new();
    public int? Ttl { get; set; }

    public int? UntaggedVlan { get; set; }
    public List<VlanEntry> Vlans { get; set; } = new();   // LLDP 802.1 VLAN Name TLVs
    public int? VoiceVlan { get; set; }

    public bool? AutoNegSupported { get; set; }
    public bool? AutoNegEnabled { get; set; }
    public List<string> AutoNegAdvertised { get; set; } = new();
    public string? OperationalMau { get; set; }
    public string? Duplex { get; set; }
    public int? MaxFrameSize { get; set; }
    public string? Poe { get; set; }

    /// Independent copy (lists included), so merging doesn't change the original.
    public SwitchInfo Copy()
    {
        var c = (SwitchInfo)MemberwiseClone();
        c.ManagementAddresses = new(ManagementAddresses);
        c.Capabilities = new(Capabilities);
        c.EnabledCapabilities = new(EnabledCapabilities);
        c.Vlans = new(Vlans);
        c.AutoNegAdvertised = new(AutoNegAdvertised);
        return c;
    }

    /// VLANs other than the untagged/native one.
    [System.Text.Json.Serialization.JsonIgnore]
    public IReadOnlyList<VlanEntry> TaggedVlans
    {
        get
        {
            var list = Vlans.Where(v => v.Id != UntaggedVlan).ToList();
            if (VoiceVlan is int v && v != UntaggedVlan && !list.Any(e => e.Id == v))
                list.Add(new VlanEntry(v, "Voice"));
            return list.OrderBy(e => e.Id).ToList();
        }
    }

    /// Merge fields from another frame (e.g. CDP after LLDP) without overwriting known values.
    public void FillGaps(SwitchInfo o)
    {
        ChassisId ??= o.ChassisId;
        PortId ??= o.PortId;
        PortDescription ??= o.PortDescription;
        SystemName ??= o.SystemName;
        SystemDescription ??= o.SystemDescription;
        Platform ??= o.Platform;
        if (ManagementAddresses.Count == 0) ManagementAddresses = new(o.ManagementAddresses);
        if (Capabilities.Count == 0) Capabilities = new(o.Capabilities);
        if (EnabledCapabilities.Count == 0) EnabledCapabilities = new(o.EnabledCapabilities);
        UntaggedVlan ??= o.UntaggedVlan;
        if (Vlans.Count == 0) Vlans = new(o.Vlans);
        VoiceVlan ??= o.VoiceVlan;
        AutoNegSupported ??= o.AutoNegSupported;
        AutoNegEnabled ??= o.AutoNegEnabled;
        if (AutoNegAdvertised.Count == 0) AutoNegAdvertised = new(o.AutoNegAdvertised);
        OperationalMau ??= o.OperationalMau;
        Duplex ??= o.Duplex;
        MaxFrameSize ??= o.MaxFrameSize;
        Poe ??= o.Poe;
        if (!ProtocolName.Contains(o.ProtocolName)) ProtocolName += " + " + o.ProtocolName;
    }
}
