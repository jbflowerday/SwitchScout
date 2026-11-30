using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;
using SwitchScout.App.Platform;
using SwitchScout.Core;

namespace SwitchScout.App;

public sealed class Settings
{
    public bool AutoRunOnLinkUp { get; set; } = true;
    public bool AutoSave { get; set; } = true;
    public string? LastInterface { get; set; }

    private static string PathName => System.IO.Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SwitchScout", "settings.json");

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(PathName)) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(PathName)!);
            File.WriteAllText(PathName, JsonSerializer.Serialize(this));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

/// Main window state. Ported from macos/Sources/SwitchScout/AppModel.swift.
/// Everything here runs on the UI thread; slow work is awaited on the thread pool.
public sealed class AppModel : Observable
{
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    private readonly Dispatcher _ui = Application.Current.Dispatcher;
    private readonly DispatcherTimer _poll;
    private readonly Settings _settings = Settings.Load();
    private int _tick;
    /// Bumped whenever the interface changes or the link comes up; async results from an older generation are dropped.
    private int _gen;
    private bool _linkKnown;
    private bool _refreshingLink;
    private DiscoveryCapture? _capture;
    private CancellationTokenSource? _autoSaveCts;
    private readonly RelayCommand _downloadNpcap, _startNpcap;
    private bool _driverStopped;

    public HistoryStore History { get; } = new(HistoryStore.DefaultPath);

    public AppModel()
    {
        SwitchCard = new("Switch (LLDP / CDP)", "");
        _downloadNpcap = new RelayCommand(() => OpenUrl(Npcap.DownloadUrl));
        _startNpcap = new RelayCommand(async () =>
        {
            SwitchCard.LinkLabel = "Starting…";
            if (await Npcap.StartDriverElevatedAsync()) StartDiscovery();
            else Rebuild();
        });
        LinkCard = new("Link", "");
        StpCard = new("Spanning Tree", "");
        DnsCard = new("DNS", "")
        {
            ActionLabel = "Test", Action = new RelayCommand(() => _ = RunDns()),
            InputPlaceholder = "Internal name to compare across servers (split DNS)",
        };
        PingCard = new("ICMP Ping", "")
        {
            ActionLabel = "Ping", Action = new RelayCommand(() => _ = RunPings()),
            InputPlaceholder = "Custom host or IP",
        };
        IpCard = new("IP Configuration", "") { ActionLabel = "Refresh", Action = new RelayCommand(() => _ = RunIP()) };
        DhcpCard = new("DHCP", "");
        InternetCard = new("Internet", "") { ActionLabel = "Check", Action = new RelayCommand(() => _ = RunPublicIP()) };
        SpeedCard = new("Speedtest", "") { ActionLabel = "Run Speedtest", Action = new RelayCommand(() => _ = RunSpeedtest()) };

        RunAllCommand = new RelayCommand(RunAll);
        SaveCommand = new RelayCommand(SaveRecord);
        CopyReportCommand = new RelayCommand(CopyReport);
        RefreshInterfacesCommand = new RelayCommand(() => ReloadInterfaces(restartDiscovery: true));

        ReloadInterfaces(restartDiscovery: false);
        Rebuild();
        _poll = new DispatcherTimer(TimeSpan.FromMilliseconds(250), DispatcherPriority.Background, (_, _) => _ = PollLink(), _ui);
        _poll.Start();
    }

    public void Shutdown()
    {
        _poll.Stop();
        _capture?.Stop();
        _settings.Save();
    }

    // MARK: Bindable state

    public CardVm SwitchCard { get; }
    public CardVm LinkCard { get; }
    public CardVm StpCard { get; }
    public CardVm DnsCard { get; }
    public CardVm PingCard { get; }
    public CardVm IpCard { get; }
    public CardVm DhcpCard { get; }
    public CardVm InternetCard { get; }
    public CardVm SpeedCard { get; }

    public RelayCommand RunAllCommand { get; }
    public RelayCommand SaveCommand { get; }
    public RelayCommand CopyReportCommand { get; }
    public RelayCommand RefreshInterfacesCommand { get; }

    private List<NetInterface> _interfaces = new();
    public List<NetInterface> Interfaces { get => _interfaces; private set => Set(ref _interfaces, value); }

    private NetInterface? _selected;
    public NetInterface? Selected
    {
        get => _selected;
        set
        {
            if (value == null || value.Id == _selected?.Id) return;
            _selected = value;
            Raise();
            _settings.LastInterface = value.Id;
            _gen++;
            ResetResults();
            DhcpTiming = null;
            Link = new LinkStatus();
            _linkKnown = false;
            StartDiscovery();
            _ = RefreshLink();
        }
    }

    public bool AutoRunOnLinkUp { get => _settings.AutoRunOnLinkUp; set { _settings.AutoRunOnLinkUp = value; _settings.Save(); Raise(); } }
    public bool AutoSave { get => _settings.AutoSave; set { _settings.AutoSave = value; _settings.Save(); Raise(); } }

    private string _portLabel = "";
    public string PortLabel { get => _portLabel; set => Set(ref _portLabel, value); }

    private string? _savedText;
    public string? SavedText { get => _savedText; private set => Set(ref _savedText, value); }

    private bool _runningAll;
    public bool RunningAll { get => _runningAll; private set => Set(ref _runningAll, value); }

    public bool HasResults => _ipPhase == Phase.Done;

    private IReadOnlyList<string> _warnings = Array.Empty<string>();
    public IReadOnlyList<string> Warnings { get => _warnings; private set => Set(ref _warnings, value); }

    // Summary strip and link pill
    public string LinkText => Link.Active ? Link.Media ?? "Link up" : "No link";
    public bool LinkUp => Link.Active;
    public string TileVlan => SwitchInfo?.UntaggedVlan?.ToString() ?? "—";
    public string TilePort => SwitchInfo?.PortId ?? "—";
    public string TileSwitch => SwitchInfo?.SystemName ?? "—";
    public string TileIPv4 => _ip.IPv4.FirstOrDefault() is { } a ? $"{a.Address}/{a.Prefix}" : "—";
    public string TileDownload => _speed is { } s ? s.DownloadMbps.ToString("0", Inv) + " Mbps" : "—";

    // MARK: Results

    private LinkStatus _link = new();
    private LinkStatus Link { get => _link; set { _link = value; Rebuild(); } }

    private Phase _discoveryPhase;
    private string? _discoveryError;
    private bool _npcapMissing;
    private DateTime _listeningSince = DateTime.Now;
    private SwitchInfo? _lldp, _cdp;
    private readonly SortedDictionary<int, StpInfo> _stpByVlan = new();
    private readonly SortedSet<int> _observedTags = new();

    private Phase _ipPhase;
    private IPConfig _ip = new();
    private DhcpInfo? _dhcp;
    private DhcpTiming? _dhcpTiming;
    private DhcpTiming? DhcpTiming { get => _dhcpTiming; set { _dhcpTiming = value; Rebuild(); } }
    private bool _dhcpTimingRunning;
    private List<DhcpServerSeen>? _dhcpServers;

    private Phase _dnsPhase;
    private List<DnsServerResult> _dns = new();
    private Phase _pingPhase;
    private List<PingResult> _pings = new();
    private Phase _publicPhase;
    private string? _publicError;
    private PublicIpResult _publicIP = new();
    private Phase _speedPhase;
    private string? _speedError;
    private SpeedtestResult? _speed;

    /// LLDP is the primary source; CDP fills any gaps.
    private SwitchInfo? SwitchInfo
    {
        get
        {
            if (_lldp is null) return _cdp;
            if (_cdp is null) return _lldp;
            var merged = _lldp.Copy();
            merged.FillGaps(_cdp);
            merged.ProtocolName = "LLDP + CDP";
            return merged;
        }
    }

    private IPAddress? Source4 => _ip.IPv4.Where(a => !a.Address.StartsWith("169.254.")).Select(a => IPAddress.Parse(a.Address)).FirstOrDefault();
    private IPAddress? Source6 => _ip.IPv6.Where(a => a.Scope == "global").Select(a => IPAddress.Parse(a.Address)).FirstOrDefault();

    // MARK: Interfaces & link

    private void ReloadInterfaces(bool restartDiscovery)
    {
        Interfaces = NetworkInfo.Interfaces();
        var keep = Interfaces.FirstOrDefault(i => i.Id == _selected?.Id);
        if (keep != null)
        {
            _selected = keep;
            Raise(nameof(Selected));
            if (restartDiscovery) { StartDiscovery(); _ = RefreshLink(); }
            return;
        }
        // Remembered adapter, else wired with link, then anything with link, then the first wired adapter.
        Selected = Interfaces.FirstOrDefault(i => i.Id == _settings.LastInterface && NetworkInfo.LinkActive(i.Id) == true)
            ?? Interfaces.FirstOrDefault(i => NetworkInfo.LinkActive(i.Id) == true)
            ?? Interfaces.FirstOrDefault(i => i.IsWired) ?? Interfaces.FirstOrDefault();
    }

    /// Fast carrier check so DHCP timing starts close to the real link-up moment;
    /// full adapter details are refreshed on change and every few seconds.
    private async Task PollLink()
    {
        if (_selected is null || _refreshingLink) return;
        _tick++;
        var fast = NetworkInfo.LinkActive(_selected.Id);
        if (fast is bool f && f != _link.Active) await RefreshLink(f);
        else if (_tick % 12 == 0) await RefreshLink();
    }

    private async Task RefreshLink(bool? fastActive = null)
    {
        if (_selected is not { } iface) return;
        _refreshingLink = true;
        var upAt = DateTime.UtcNow;
        int gen = _gen;
        LinkStatus fresh;
        try { fresh = await Task.Run(() => NetworkInfo.Link(iface.Id)); }
        finally { _refreshingLink = false; }
        if (gen != _gen) return;
        if (fastActive is bool fa) fresh.Active = fa;
        if (!_linkKnown)
        {
            // Just switched adapter: nothing was plugged in, so there's no DHCP time to measure.
            _linkKnown = true;
            Link = fresh;
            if (fresh.Active && AutoRunOnLinkUp) RunAll();
            return;
        }
        bool cameUp = !_link.Active && fresh.Active;
        Link = fresh;
        if (!cameUp) return;

        // New connection, possibly a different switch port: start everything fresh.
        _gen++;
        ResetResults();
        StartDiscovery();
        await MeasureDhcp(iface, upAt, _gen);
        if (AutoRunOnLinkUp && _link.Active && iface.Id == _selected?.Id) RunAll();
    }

    /// Time from link up until a usable (non-169.254) IPv4 address appears.
    private async Task MeasureDhcp(NetInterface iface, DateTime start, int gen)
    {
        DhcpTiming = null;
        _dhcpTimingRunning = true;
        Rebuild();
        try
        {
            // Addresses still present from before the link came up would give a false 0 s; ignore them briefly.
            var stale = NetworkInfo.IPv4Addresses(iface.Id).ToHashSet();
            while ((DateTime.UtcNow - start).TotalSeconds < 30)
            {
                if (gen != _gen || !_link.Active) return;
                var good = NetworkInfo.IPv4Addresses(iface.Id).FirstOrDefault(a => !a.StartsWith("169.254."));
                double elapsed = (DateTime.UtcNow - start).TotalSeconds;
                if (good != null && (!stale.Contains(good) || elapsed > 1.5))
                {
                    DhcpTiming = new DhcpTiming { Seconds = elapsed };
                    return;
                }
                await Task.Delay(100);
            }
            bool selfAssigned = NetworkInfo.IPv4Addresses(iface.Id).Any(a => a.StartsWith("169.254."));
            DhcpTiming = new DhcpTiming { SelfAssigned = selfAssigned, TimedOut = true };
        }
        finally
        {
            _dhcpTimingRunning = false;
            Rebuild();
        }
    }

    private void ResetResults()
    {
        _ip = new(); _dhcp = null; _ipPhase = Phase.Idle;
        _dns = new(); _dnsPhase = Phase.Idle;
        _dhcpServers = null;
        _pings = new(); _pingPhase = Phase.Idle;
        _publicIP = new(); _publicPhase = Phase.Idle; _publicError = null;
        _speed = null; _speedPhase = Phase.Idle; _speedError = null;
        SavedText = null;
        _autoSaveCts?.Cancel();
        Rebuild();
    }

    // MARK: Discovery

    /// (Re)starts continuous LLDP/CDP/STP listening on the selected adapter, clearing old results.
    private void StartDiscovery()
    {
        _capture?.Stop();
        _lldp = _cdp = null;
        _stpByVlan.Clear();
        _observedTags.Clear();
        _discoveryError = null;
        _npcapMissing = false;
        _driverStopped = false;
        if (_selected is not { } iface) { _capture = null; _discoveryPhase = Phase.Idle; Rebuild(); return; }
        _discoveryPhase = Phase.Running;
        _listeningSince = DateTime.Now;
        var cap = new DiscoveryCapture();
        _capture = cap;
        cap.Start(iface, NetworkInfo.Link(iface.Id).Mac, e => _ui.BeginInvoke(() => Handle(e, cap)));
        Rebuild();
    }

    private void Handle(DiscoveryCapture.Event e, DiscoveryCapture from)
    {
        if (from != _capture) return;
        switch (e)
        {
            case DiscoveryCapture.Discovered d:
                if (d.Info.ProtocolName == "CDP") _cdp = d.Info; else _lldp = d.Info;
                break;
            case DiscoveryCapture.Stp s:
                _stpByVlan[s.Info.Key] = s.Info;
                break;
            case DiscoveryCapture.VlanTag v:
                _observedTags.Add(v.Vid);
                break;
            case DiscoveryCapture.Failed f:
                _capture = null;
                _npcapMissing = f.NpcapMissing;
                _driverStopped = f.DriverStopped;
                _discoveryPhase = Phase.Failed;
                _discoveryError = f.PermissionDenied
                    ? "No permission to capture packets. Npcap may be set to admin-only: run SwitchScout as administrator, or reinstall Npcap without \"Restrict Npcap driver's access to Administrators only\"."
                    : f.Message;
                break;
        }
        Rebuild();
    }

    // MARK: Run all

    /// Called on the UI thread, so every await below resumes there.
    private async void RunAll()
    {
        if (_selected is null || RunningAll) return;
        if (_capture is null && !_npcapMissing) StartDiscovery();
        RunningAll = true;
        int gen = _gen;
        try
        {
            await RunIP();
            await Task.WhenAll(RunPings(), RunPublicIP(), RunDns(), RunDhcpServerProbe());
        }
        finally { RunningAll = false; }
        if (gen == _gen && AutoSave) ScheduleAutoSave();
    }

    /// Saves once switch details have arrived (or after waiting ~70 s for them).
    private async void ScheduleAutoSave()
    {
        _autoSaveCts?.Cancel();
        var cts = _autoSaveCts = new CancellationTokenSource();
        int gen = _gen;
        try
        {
            while (SwitchInfo is null && (DateTime.Now - _listeningSince).TotalSeconds < 70)
                await Task.Delay(500, cts.Token);
        }
        catch (TaskCanceledException) { return; }
        if (!cts.IsCancellationRequested && gen == _gen) SaveRecord();
    }

    // MARK: Individual tests

    private async Task RunIP()
    {
        if (_selected is not { } iface) return;
        int gen = _gen;
        _ipPhase = Phase.Running; Rebuild();
        var (cfg, dh) = await Task.Run(() => (NetworkInfo.IPConfig(iface.Id), NetworkInfo.Dhcp(iface.Id)));
        if (gen != _gen) return;
        _ip = cfg;
        _dhcp = dh;
        _ipPhase = Phase.Done;
        Rebuild();
    }

    /// Broadcasts a DHCP discover (no lease taken) to find any extra DHCP servers on the port.
    private async Task RunDhcpServerProbe()
    {
        if (_selected is not { } iface || !_link.Active || _link.Mac is not { } mac) return;
        int gen = _gen;
        var r = await DhcpProbe.ServersAsync(iface, mac);
        if (gen != _gen) return;
        _dhcpServers = r;
        Rebuild();
    }

    private async Task RunDns()
    {
        if (_selected is null || _dnsPhase == Phase.Running) return;
        int gen = _gen;
        _dnsPhase = Phase.Running; Rebuild();
        var servers = _ip.DnsServers.Select(s => (s, "Configured")).ToList();
        foreach (var s in _dhcp?.Dns ?? new()) if (servers.All(x => x.s != s)) servers.Add((s, "DHCP"));
        if (servers.All(x => x.s != "1.1.1.1")) servers.Add(("1.1.1.1", "Reference"));
        var custom = DnsCard.Input.Trim();
        var r = await Diagnostics.DnsTestAsync(servers, custom.Length == 0 ? null : custom, Source4);
        if (gen != _gen) return;
        _dns = r;
        _dnsPhase = Phase.Done;
        Rebuild();
    }

    private async Task RunPings()
    {
        if (_selected is null || _pingPhase == Phase.Running) return;
        int gen = _gen;
        var targets = new List<(string, string)>();
        if ((_ip.Gateway4 ?? _dhcp?.Routers.FirstOrDefault()) is string gw) targets.Add(("Gateway", gw));
        if (_ip.DnsServers.FirstOrDefault(d => !d.Contains(':')) is string dns) targets.Add(("DNS server", dns));
        targets.Add(("Cloudflare", "1.1.1.1"));
        targets.Add(("Google", "8.8.8.8"));
        targets.Add(("DNS lookup", "microsoft.com"));
        if (_ip.IPv6.Any(a => a.Scope == "global")) targets.Add(("IPv6 Google", "2001:4860:4860::8888"));
        var custom = PingCard.Input.Trim();
        if (custom.Length > 0) targets.Add(("Custom", custom));

        _pings = targets.Select(t => new PingResult { Label = t.Item1, Target = t.Item2 }).ToList();
        _pingPhase = Phase.Running; Rebuild();
        var src = Source4;
        var tasks = targets.Select(async (t, i) =>
        {
            var r = await Diagnostics.PingAsync(t.Item1, t.Item2, src);
            if (gen != _gen) return;
            _pings[i] = r;
            Rebuild();
        });
        await Task.WhenAll(tasks);
        if (gen == _gen) { _pingPhase = Phase.Done; Rebuild(); }
    }

    private async Task RunPublicIP()
    {
        if (_selected is null) return;
        int gen = _gen;
        _publicPhase = Phase.Running; Rebuild();
        var r = await Diagnostics.PublicIpAsync(Source4, Source6);
        if (gen != _gen) return;
        _publicIP = r;
        bool none = r.IPv4 is null && r.IPv6 is null;
        _publicPhase = none ? Phase.Failed : Phase.Done;
        _publicError = none ? "Could not reach the internet from this adapter" : null;
        Rebuild();
    }

    private async Task RunSpeedtest()
    {
        if (_speedPhase == Phase.Running) return;
        int gen = _gen;
        if (Source4 is not { } src) { _speedPhase = Phase.Failed; _speedError = "No IPv4 address on this adapter"; Rebuild(); return; }
        _speedPhase = Phase.Running; _speedError = null; Rebuild();
        try
        {
            var r = await Diagnostics.SpeedtestAsync(src);
            if (gen != _gen) return;
            _speed = r;
            _speedPhase = Phase.Done;
        }
        catch (Exception e) when (e is System.Net.Http.HttpRequestException or TaskCanceledException or System.Net.Sockets.SocketException)
        {
            if (gen != _gen) return;
            _speedPhase = Phase.Failed;
            _speedError = e.Message;
        }
        Rebuild();
    }

    // MARK: Record, report

    public TestRecord CurrentRecord() => new()
    {
        Label = PortLabel.Trim(),
        Interface = _selected?.Id ?? "",
        InterfaceName = _selected?.Label ?? "",
        Link = _link,
        SwitchInfo = SwitchInfo,
        Stp = _stpByVlan.Values.ToList(),
        ObservedTags = _observedTags.ToList(),
        IP = _ip,
        Dhcp = _dhcp,
        DhcpTiming = _dhcpTiming,
        DhcpServers = _dhcpServers,
        Pings = _pings.ToList(),
        Dns = _dns,
        PublicIP = _publicIP,
        Speed = _speed,
    };

    private void SaveRecord()
    {
        History.Add(CurrentRecord());
        SavedText = $"Saved {DateTime.Now:t}";
    }

    private void CopyReport() => Clipboard.SetText(Report.Text(CurrentRecord()));

    private static void OpenUrl(string url) => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });

    // MARK: Card contents

    private static string F1(double v) => v.ToString("0.0", Inv);

    /// Recomputes every card from the current state. Cheap enough to call after each change.
    private void Rebuild()
    {
        var sw = SwitchInfo;
        var record = CurrentRecord();
        Warnings = record.Warnings;
        foreach (var n in new[] { nameof(LinkText), nameof(LinkUp), nameof(TileVlan), nameof(TilePort), nameof(TileSwitch),
                                  nameof(TileIPv4), nameof(TileDownload), nameof(HasResults) })
            Raise(n);

        // Switch
        {
            var rows = new List<RowVm>();
            SwitchCard.LinkLabel = null;
            if (_discoveryPhase == Phase.Running && sw is null)
                rows.Add(RowVm.Note(_link.Active ? "Listening for LLDP/CDP… (LLDP every ~30 s, CDP every ~60 s)" : "Waiting for link"));
            if (_discoveryPhase == Phase.Failed)
            {
                if (_npcapMissing)
                {
                    rows.Add(RowVm.Warn("Npcap is needed to listen for LLDP, CDP and spanning tree, and to look for extra DHCP servers."));
                    rows.Add(RowVm.Note("Install it (free) from npcap.com, then press Refresh."));
                    SwitchCard.LinkLabel = "Download Npcap";
                    SwitchCard.LinkAction = _downloadNpcap;
                }
                else if (_driverStopped)
                {
                    rows.Add(RowVm.Warn("Npcap is installed but its driver isn't running, so packets can't be captured."));
                    rows.Add(RowVm.Note("Starting it needs administrator approval. It will also be set to start with Windows."));
                    SwitchCard.LinkLabel = "Start Npcap driver";
                    SwitchCard.LinkAction = _startNpcap;
                }
                else rows.Add(RowVm.Warn(_discoveryError ?? "Capture failed"));
            }
            if (sw is not null)
            {
                rows.Add(new("Protocol", sw.ProtocolName, Mono: false));
                rows.Add(new("Untagged VLAN", sw.UntaggedVlan?.ToString()));
                var tagged = sw.TaggedVlans;
                rows.Add(new("Tagged VLANs", tagged.Count == 0 ? null : Report.VlanList(tagged)));
                if (sw.VoiceVlan is int vv) rows.Add(new("Voice VLAN", vv.ToString()));
                rows.Add(new("Switch Port", sw.PortId));
                rows.Add(new("Port Description", sw.PortDescription));
                rows.Add(new("Management IP", string.Join("\n", sw.ManagementAddresses)));
                rows.Add(new("Hostname", sw.SystemName));
                rows.Add(new("Description", sw.SystemDescription, Mono: false));
                if (sw.Platform is string p) rows.Add(new("Platform", p, Mono: false));
                rows.Add(new("Auto-negotiation", Report.AutoNegSummary(sw), Mono: false));
                if (sw.OperationalMau is string mau) rows.Add(new("Negotiated", mau, Mono: false));
                if (sw.AutoNegAdvertised.Count > 0) rows.Add(new("Advertised", string.Join(", ", sw.AutoNegAdvertised), Mono: false));
                if (sw.MaxFrameSize is int mfs) rows.Add(new("Max Frame Size", $"{mfs} bytes"));
                if (sw.Poe is string poe) rows.Add(new("PoE", poe, Mono: false));
                rows.Add(new("Capabilities", string.Join(", ", sw.EnabledCapabilities), Mono: false));
                rows.Add(new("Chassis ID", sw.ChassisId));
                rows.Add(new("Source MAC", sw.SourceMac));
            }
            else if (_discoveryPhase == Phase.Idle)
                rows.Add(RowVm.Note("Select an adapter to start listening for the switch's LLDP/CDP advertisement."));
            if (_observedTags.Count > 0) rows.Add(new("802.1Q tags seen", string.Join(", ", _observedTags)));
            SwitchCard.Rows = rows;
            SwitchCard.Phase = sw is not null ? Phase.Done : _discoveryPhase;
        }

        // Link
        LinkCard.Phase = _link.Active ? Phase.Done : Phase.Idle;
        LinkCard.Rows = new List<RowVm>
        {
            new("Status", _link.Active ? "Up" : "Down", Mono: false),
            new("Speed / Duplex", _link.Active ? _link.Media : null),
            new("Auto-negotiation", !_link.Active ? null : _link.AutoNegotiation switch
                { true => "Enabled", false => "Fixed speed / duplex", null => "Unknown (driver doesn't report it)" }, Mono: false),
            new("MTU", _link.Mtu is int m ? $"{m} bytes" : null),
            new("MAC Address", _link.Mac),
        };

        // Spanning tree
        {
            var list = _stpByVlan.Values.ToList();
            var rows = new List<RowVm>();
            if (list.Count == 0)
                rows.Add(RowVm.Note(_link.Active
                    ? "No BPDUs received yet (they arrive every ~2 s if STP is on; edge ports with BPDU filter send none)."
                    : "Waiting for link"));
            foreach (var s in list)
            {
                if (list.Count > 1 || s.Vlan is not null) rows.Add(RowVm.Heading($"{s.ProtocolName}{(s.Vlan is int v ? $" — VLAN {v}" : "")}"));
                else rows.Add(new("Protocol", s.ProtocolName, Mono: false));
                rows.Add(new("Root Bridge", s.RootId + (s.SwitchIsRoot ? "  (this switch)" : "")));
                rows.Add(new("Root Path Cost", s.RootPathCost.ToString()));
                rows.Add(new("Switch Bridge ID", s.BridgeId));
                rows.Add(new("Switch Port ID", s.PortId));
                if (s.PortRole is string role)
                    rows.Add(new("Switch Port Role", role + (s.Forwarding == true ? ", forwarding" : s.Learning == true ? ", learning" : ", discarding"), Mono: false));
                if (s.TopologyChange) rows.Add(new("Topology Change", "Yes — the network is reconverging", RowKind.Error, Mono: false));
                rows.Add(new("Timers", $"hello {s.HelloTime:0} s, max age {s.MaxAge:0} s, fwd delay {s.ForwardDelay:0} s", Mono: false));
            }
            StpCard.Rows = rows;
            StpCard.Phase = list.Count == 0 ? Phase.Idle : Phase.Done;
        }

        // IP
        IpCard.Phase = _ipPhase;
        IpCard.Rows = new List<RowVm>
        {
            new("IPv4 Address", string.Join("\n", _ip.IPv4.Select(a => $"{a.Address}/{a.Prefix}"))),
            new("Subnet Mask", _ip.IPv4.FirstOrDefault()?.Netmask ?? _dhcp?.SubnetMask),
            new("Gateway", _ip.Gateway4 ?? _dhcp?.Routers.FirstOrDefault()),
            new("IPv6 Addresses", string.Join("\n", _ip.IPv6.Select(a => $"{a.Address}/{a.Prefix}  {a.Scope}"))),
            new("IPv6 Gateway", _ip.Gateway6),
            new("DNS Servers", string.Join("\n", _ip.DnsServers)),
            new("Search Domains", string.Join(", ", _ip.SearchDomains)),
            new("MTU", _link.Mtu is int mtu ? $"{mtu} bytes" : null),
        };

        // DHCP
        {
            var rows = new List<RowVm>();
            foreach (var x in record.AdditionalDhcpServers)
                rows.Add(RowVm.Warn($"Additional DHCP server: {x.Name} ({x.ServerMac}) offered {x.OfferedIP}"));
            string timing = _dhcpTimingRunning ? "Measuring…"
                : _dhcpTiming is { } t ? (t.Seconds is double sec ? F1(sec) + " s" : t.SelfAssigned ? "Self-assigned (169.254)" : "None in 30 s")
                : "Replug cable to measure";
            if (_dhcp is { } d)
            {
                rows.Add(new("Time to Address", timing));
                rows.Add(new("Assigned IP", d.AssignedIP));
                rows.Add(new("DHCP Server", d.Server));
                rows.Add(new("Domain", d.Domain));
                rows.Add(new("Subnet Mask", d.SubnetMask));
                rows.Add(new("Router", string.Join(", ", d.Routers)));
                rows.Add(new("DNS", string.Join(", ", d.Dns)));
                rows.Add(new("Lease Time", d.LeaseSeconds is int ls ? Report.FormatDuration(ls) : null));
                rows.Add(new("Lease Obtained", d.LeaseStart?.ToString("g")));
                rows.Add(new("Lease Expires", d.LeaseExpires?.ToString("g")));
            }
            else
            {
                if (_dhcpTimingRunning || _dhcpTiming is not null) rows.Add(new("Time to Address", timing));
                rows.Add(RowVm.Note(_ipPhase == Phase.Done
                    ? "No DHCP lease on this adapter — address is static, link-local, or not configured."
                    : "Run the tests to read the DHCP lease."));
            }
            if (_dhcpServers is { } all && record.AdditionalDhcpServers.Count == 0)
                rows.Add(RowVm.Note(all.Count == 0 ? "DHCP probe: no server answered a test discover."
                    : $"DHCP probe: only {string.Join(", ", all.Select(s => s.Name))} answered."));
            DhcpCard.Rows = rows;
            DhcpCard.Phase = _ipPhase;
        }

        // DNS
        {
            var rows = new List<RowVm>();
            if (_dns.Count == 0) rows.Add(RowVm.Note($"Times lookups of {string.Join(", ", Diagnostics.DnsTestNames)} against each DNS server."));
            foreach (var s in _dns)
            {
                rows.Add(s.AllOk
                    ? new($"{s.Server}\n{s.Source}", s.AvgMs is double ms ? $"✓ {ms:0} ms avg" : "✓", RowKind.Good)
                    : new($"{s.Server}\n{s.Source}", "✕ " + string.Join("\n", s.Lookups.Where(l => !l.Ok).Select(l => $"{l.Name}: {l.Status}")), RowKind.Error));
            }
            var custom = DnsCard.Input.Trim();
            if (custom.Length > 0 && _dns.Count > 0)
            {
                var answers = _dns.Select(s => (s.Server, L: s.Lookups.FirstOrDefault(l => l.Name == custom))).ToList();
                int distinct = answers.Where(a => a.L != null).Select(a => string.Join(",", a.L!.Answers.OrderBy(x => x))).Distinct().Count();
                rows.Add(distinct > 1 ? RowVm.Warn($"{custom}: servers give different answers (split DNS)") : RowVm.Heading($"{custom}: all servers agree"));
                foreach (var (server, l) in answers) rows.Add(new(server, l is null ? null : l.Ok ? string.Join(", ", l.Answers) : l.Status));
            }
            DnsCard.Rows = rows;
            DnsCard.Phase = _dnsPhase;
            DnsCard.ActionEnabled = _dnsPhase != Phase.Running;
        }

        // Ping
        {
            var rows = new List<RowVm>();
            if (_pings.Count == 0) rows.Add(RowVm.Note("Pings the gateway, DNS server and internet hosts from the selected adapter's address."));
            foreach (var p in _pings)
            {
                string label = $"{p.Label}\n{p.Target}";
                if (p.Pending) rows.Add(new(label, "…"));
                else if (!p.Ok) rows.Add(new(label, "✕ " + (p.Error ?? "failed"), RowKind.Error));
                else rows.Add(new(label,
                    $"{p.LossPercent:0}% loss · {F1(p.Avg ?? 0)} ms avg · {F1(p.Min ?? 0)} / {F1(p.Max ?? 0)}",
                    p.LossPercent == 0 ? RowKind.Good : RowKind.Error));
            }
            PingCard.Rows = rows;
            PingCard.Phase = _pingPhase;
            PingCard.ActionEnabled = _pingPhase != Phase.Running;
        }

        // Internet
        {
            var rows = new List<RowVm>
            {
                new("Public IPv4", _publicIP.IPv4),
                new("Public IPv6", _publicIP.IPv6),
                new("ISP", _publicIP.Isp, Mono: false),
                new("Location", _publicIP.Location, Mono: false),
            };
            if (_publicError is string e) rows.Add(RowVm.Warn(e));
            InternetCard.Rows = rows;
            InternetCard.Phase = _publicPhase;
        }

        // Speedtest
        {
            var rows = new List<RowVm>();
            if (_speedPhase == Phase.Running) rows.Add(RowVm.Note("Measuring against speed.cloudflare.com (about 20 s)…"));
            else if (_speed is null && _speedError is null) rows.Add(RowVm.Note("Measures download and upload from this adapter using Cloudflare's speed test."));
            if (_speed is { } s)
            {
                rows.Add(new("Download", F1(s.DownloadMbps) + " Mbps"));
                rows.Add(new("Upload", F1(s.UploadMbps) + " Mbps"));
                rows.Add(new("Idle Latency", s.IdleLatencyMs is double l ? F1(l) + " ms" : null));
                rows.Add(new("Server", s.Server));
            }
            if (_speedError is string err) rows.Add(RowVm.Warn(err));
            SpeedCard.Rows = rows;
            SpeedCard.Phase = _speedPhase;
            SpeedCard.ActionEnabled = _speedPhase != Phase.Running;
        }
    }
}
