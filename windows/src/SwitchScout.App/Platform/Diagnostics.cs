using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text.Json;
using SwitchScout.Core;

namespace SwitchScout.App.Platform;

/// Ping, DNS, public IP and speedtest, each sent out of the selected adapter by binding to its address.
/// Ported from macos/Sources/SwitchScout/Diagnostics.swift (which shells out to ping, dig, curl, networkQuality).
internal static class Diagnostics
{
    // MARK: Ping

    public static Task<PingResult> PingAsync(string label, string target, IPAddress? source4, int count = 5) =>
        Task.Run(() => Ping(label, target, source4, count));

    private static PingResult Ping(string label, string target, IPAddress? source4, int count)
    {
        var res = new PingResult { Label = label, Target = target };
        IPAddress dest;
        try
        {
            dest = IPAddress.TryParse(target, out var ip) ? ip
                : Dns.GetHostAddresses(target).OrderBy(a => a.AddressFamily == AddressFamily.InterNetwork ? 0 : 1).First();
        }
        catch (Exception e) when (e is SocketException or InvalidOperationException)
        {
            res.Error = "Could not resolve " + target;
            return res;
        }

        var times = new List<double>();
        string? lastError = null;
        for (int i = 0; i < count; i++)
        {
            if (i > 0) Thread.Sleep(200);
            res.Sent++;
            var (rtt, err) = dest.AddressFamily == AddressFamily.InterNetwork
                ? Icmp.Echo4(source4, dest, 2000)
                : Icmp.Echo6(dest, 2000);
            if (rtt is double t) times.Add(t); else lastError = err;
        }
        res.Received = times.Count;
        res.LossPercent = 100.0 * (res.Sent - res.Received) / res.Sent;
        if (times.Count > 0) { res.Min = times.Min(); res.Avg = times.Average(); res.Max = times.Max(); }
        else res.Error = lastError ?? "No response";
        return res;
    }

    /// ICMP echo through iphlpapi so IPv4 pings leave from the chosen adapter's address.
    private static class Icmp
    {
        public static (double? Ms, string? Error) Echo4(IPAddress? source, IPAddress dest, uint timeoutMs)
        {
            if (source is null) return (null, "No IPv4 address on this adapter");
            var h = IcmpCreateFile();
            if (h == IntPtr.Zero || h == new IntPtr(-1)) return (null, "ICMP unavailable");
            var data = new byte[32];
            int replySize = 64 + data.Length + 8;
            var reply = Marshal.AllocHGlobal(replySize);
            try
            {
                var sw = Stopwatch.StartNew();
                uint n = IcmpSendEcho2Ex(h, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero,
                    ToUInt(source), ToUInt(dest), data, (ushort)data.Length, IntPtr.Zero, reply, (uint)replySize, timeoutMs);
                sw.Stop();
                if (n == 0) return (null, StatusText((uint)Marshal.GetLastWin32Error()));
                // ICMP_ECHO_REPLY { IPAddr Address; ULONG Status; ULONG RoundTripTime; ... }
                uint status = (uint)Marshal.ReadInt32(reply, 4);
                if (status != 0) return (null, StatusText(status));
                return (sw.Elapsed.TotalMilliseconds, null);
            }
            finally
            {
                Marshal.FreeHGlobal(reply);
                IcmpCloseHandle(h);
            }
        }

        /// IPv6 goes through the OS route (the Ping class can't pick a source address).
        public static (double? Ms, string? Error) Echo6(IPAddress dest, int timeoutMs)
        {
            using var p = new Ping();
            try
            {
                var r = p.Send(dest, timeoutMs);
                return r.Status == IPStatus.Success ? (Math.Max(r.RoundtripTime, 0.1), null) : (null, StatusText((uint)r.Status));
            }
            catch (PingException e) { return (null, e.InnerException?.Message ?? e.Message); }
        }

        private static uint ToUInt(IPAddress a) => BitConverter.ToUInt32(a.GetAddressBytes(), 0);

        private static string StatusText(uint s) => s switch
        {
            11002 => "Destination network unreachable",
            11003 => "Destination host unreachable",
            11010 => "Request timed out",
            11013 => "TTL expired in transit",
            11050 => "General failure (no route?)",
            1231 => "Network unreachable",
            1232 => "Host unreachable",
            _ => $"Ping failed ({s})",
        };

        [DllImport("iphlpapi.dll", SetLastError = true)] private static extern IntPtr IcmpCreateFile();
        [DllImport("iphlpapi.dll", SetLastError = true)] private static extern bool IcmpCloseHandle(IntPtr h);
        [DllImport("iphlpapi.dll", SetLastError = true)]
        private static extern uint IcmpSendEcho2Ex(IntPtr h, IntPtr evt, IntPtr apc, IntPtr ctx, uint source, uint dest,
            byte[] data, ushort size, IntPtr options, IntPtr reply, uint replySize, uint timeout);
    }

    // MARK: DNS

    public static readonly string[] DnsTestNames = { "apple.com", "google.com", "microsoft.com" };

    public static async Task<DnsLookup> DnsLookupAsync(string server, string name, IPAddress? source)
    {
        var res = new DnsLookup { Name = name };
        if (!IPAddress.TryParse(server, out var serverIp)) { res.Status = "BADSERVER"; return res; }
        using var udp = new UdpClient(serverIp.AddressFamily);
        try
        {
            if (source != null && source.AddressFamily == serverIp.AddressFamily) udp.Client.Bind(new IPEndPoint(source, 0));
            ushort id = (ushort)Random.Shared.Next(1, 0xffff);
            var q = DnsMessage.BuildQuery(id, name);
            var sw = Stopwatch.StartNew();
            await udp.SendAsync(q, q.Length, new IPEndPoint(serverIp, 53));
            using var cts = new CancellationTokenSource(2000);
            while (true)
            {
                var r = await udp.ReceiveAsync(cts.Token);
                if (DnsMessage.ParseResponse(r.Buffer) is not { } m || m.Id != id) continue;
                res.TimeMs = (int)Math.Round(sw.Elapsed.TotalMilliseconds);
                res.Status = m.Status;
                res.Answers = m.Answers;
                return res;
            }
        }
        catch (OperationCanceledException) { res.Status = "TIMEOUT"; }
        catch (SocketException e) { res.Status = e.SocketErrorCode.ToString().ToUpperInvariant(); }
        catch (ArgumentException) { res.Status = "BADNAME"; }
        return res;
    }

    /// Times lookups of a few public names (plus an optional custom name) against each server.
    public static async Task<List<DnsServerResult>> DnsTestAsync(IEnumerable<(string Server, string Source)> servers,
        string? customName, IPAddress? source4)
    {
        var names = DnsTestNames.Concat(customName is null ? Array.Empty<string>() : new[] { customName }).ToList();
        var tasks = servers.Select(async s =>
        {
            var r = new DnsServerResult { Server = s.Server, Source = s.Source };
            foreach (var n in names) r.Lookups.Add(await DnsLookupAsync(s.Server, n, s.Server.Contains(':') ? null : source4));
            return r;
        });
        return (await Task.WhenAll(tasks)).ToList();
    }

    // MARK: HTTP bound to an adapter

    private static HttpClient BoundClient(IPAddress local, TimeSpan timeout)
    {
        var handler = new SocketsHttpHandler
        {
            ConnectCallback = async (ctx, ct) =>
            {
                var addrs = await Dns.GetHostAddressesAsync(ctx.DnsEndPoint.Host, local.AddressFamily, ct);
                var socket = new Socket(local.AddressFamily, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
                try
                {
                    socket.Bind(new IPEndPoint(local, 0));
                    await socket.ConnectAsync(addrs, ctx.DnsEndPoint.Port, ct);
                    return new NetworkStream(socket, ownsSocket: true);
                }
                catch { socket.Dispose(); throw; }
            },
        };
        var c = new HttpClient(handler) { Timeout = timeout };
        c.DefaultRequestHeaders.UserAgent.ParseAdd("SwitchScout");
        return c;
    }

    // MARK: Public IP

    public static async Task<PublicIpResult> PublicIpAsync(IPAddress? source4, IPAddress? source6)
    {
        var res = new PublicIpResult();
        async Task V4()
        {
            if (source4 is null) return;
            using var c = BoundClient(source4, TimeSpan.FromSeconds(8));
            try
            {
                using var doc = JsonDocument.Parse(await c.GetStringAsync("https://ipinfo.io/json"));
                var root = doc.RootElement;
                string? Str(string k) => root.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                res.IPv4 = Str("ip");
                res.Isp = Str("org");
                var loc = new[] { Str("city"), Str("region"), Str("country") }.Where(x => !string.IsNullOrEmpty(x)).ToList();
                if (loc.Count > 0) res.Location = string.Join(", ", loc);
            }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException or JsonException or SocketException) { }
            if (res.IPv4 is null)
            {
                try
                {
                    var ip = (await c.GetStringAsync("https://api.ipify.org")).Trim();
                    if (IPAddress.TryParse(ip, out _)) res.IPv4 = ip;
                }
                catch (Exception e) when (e is HttpRequestException or TaskCanceledException or SocketException) { }
            }
        }
        async Task V6()
        {
            if (source6 is null) return;
            using var c = BoundClient(source6, TimeSpan.FromSeconds(8));
            try
            {
                var ip = (await c.GetStringAsync("https://api6.ipify.org")).Trim();
                if (ip.Contains(':') && IPAddress.TryParse(ip, out _)) res.IPv6 = ip;
            }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException or SocketException) { }
        }
        await Task.WhenAll(V4(), V6());
        return res;
    }

    // MARK: Speedtest (Cloudflare)

    /// Download and upload throughput against speed.cloudflare.com, 4 parallel streams for ~8 s each way.
    public static async Task<SpeedtestResult> SpeedtestAsync(IPAddress source)
    {
        const string host = "https://speed.cloudflare.com";
        using var c = BoundClient(source, TimeSpan.FromSeconds(30));

        var pings = new List<double>();
        for (int i = 0; i < 5; i++)
        {
            var sw = Stopwatch.StartNew();
            using var r = await c.GetAsync(host + "/__down?bytes=0");
            r.EnsureSuccessStatusCode();
            pings.Add(sw.Elapsed.TotalMilliseconds);
        }

        var duration = TimeSpan.FromSeconds(8);
        long downBytes = 0;
        var downClock = Stopwatch.StartNew();
        await Task.WhenAll(Enumerable.Range(0, 4).Select(async _ =>
        {
            var buf = new byte[64 * 1024];
            while (downClock.Elapsed < duration)
            {
                using var resp = await c.GetAsync(host + "/__down?bytes=25000000", HttpCompletionOption.ResponseHeadersRead);
                resp.EnsureSuccessStatusCode();
                await using var s = await resp.Content.ReadAsStreamAsync();
                int n;
                while (downClock.Elapsed < duration && (n = await s.ReadAsync(buf)) > 0) Interlocked.Add(ref downBytes, n);
            }
        }));
        double downSecs = downClock.Elapsed.TotalSeconds;

        long upBytes = 0;
        var payload = new byte[4 * 1024 * 1024];
        Random.Shared.NextBytes(payload);
        var upClock = Stopwatch.StartNew();
        await Task.WhenAll(Enumerable.Range(0, 4).Select(async _ =>
        {
            while (upClock.Elapsed < duration)
            {
                using var resp = await c.PostAsync(host + "/__up", new ByteArrayContent(payload));
                resp.EnsureSuccessStatusCode();
                Interlocked.Add(ref upBytes, payload.Length);
            }
        }));
        double upSecs = upClock.Elapsed.TotalSeconds;

        return new SpeedtestResult
        {
            DownloadMbps = downBytes * 8 / downSecs / 1_000_000,
            UploadMbps = upBytes * 8 / upSecs / 1_000_000,
            IdleLatencyMs = pings.Min(),
            Server = "speed.cloudflare.com",
        };
    }
}
