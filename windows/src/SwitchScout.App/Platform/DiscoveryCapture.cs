using System.Threading;
using SwitchScout.Core;

namespace SwitchScout.App.Platform;

/// Listens passively on an adapter for LLDP / CDP / STP frames and 802.1Q-tagged traffic.
/// Ported from macos/Sources/SwitchScout/PacketCapture.swift. Events are raised on the capture thread.
internal sealed class DiscoveryCapture
{
    public abstract record Event;
    public sealed record Discovered(SwitchInfo Info) : Event;
    public sealed record Stp(StpInfo Info) : Event;
    public sealed record VlanTag(int Vid) : Event;
    public sealed record Failed(string Message, bool NpcapMissing, bool PermissionDenied, bool DriverStopped = false) : Event;

    private volatile bool _cancelled;

    public void Stop() => _cancelled = true;

    /// Listens until Stop(). Every frame is reported, so details stay current as the switch re-announces.
    public void Start(NetInterface iface, string? ownMac, Action<Event> handler)
    {
        var t = new Thread(() => Run(iface, ownMac, handler)) { IsBackground = true, Name = "DiscoveryCapture" };
        t.Start();
    }

    private void Run(NetInterface iface, string? ownMac, Action<Event> handler)
    {
        if (!Npcap.IsInstalled)
        {
            handler(new Failed("Npcap is not installed.", NpcapMissing: true, PermissionDenied: false));
            return;
        }
        var (p, err, denied) = Npcap.Open(iface.CaptureName, 250);
        if (p == IntPtr.Zero)
        {
            handler(new Failed(err ?? "Could not open adapter", false, denied, Npcap.DriverStopped));
            return;
        }
        try
        {
            if (Npcap.pcap_datalink(p) != Npcap.DLT_EN10MB)
            {
                handler(new Failed($"{iface.Name} is not an Ethernet-type adapter", false, false));
                return;
            }
            // Inbound only where Npcap supports it; frames from our own MAC are dropped below either way.
            Npcap.pcap_setdirection(p, Npcap.PCAP_D_IN);
            Npcap.SetFilter(p, "ether proto 0x88cc or ether dst 01:00:0c:cc:cc:cc or ether proto 0x8100"
                               + " or ether dst 01:80:c2:00:00:00 or ether dst 01:00:0c:cc:cc:cd");

            var seenTags = new HashSet<int>();
            while (!_cancelled)
            {
                int r = Npcap.Next(p, out var frame);
                if (r == 0) continue;
                if (r < 0)
                {
                    if (!_cancelled) handler(new Failed(Npcap.GetError(p), false, false));
                    return;
                }
                if (frame.Length < 14) continue;
                if (ownMac != null && Bytes.Mac(frame.AsSpan(6, 6)) == ownMac) continue;

                if (Bytes.U16(frame, 12) == 0x8100)
                {
                    int vid = Bytes.U16(frame, 14) & 0x0fff;
                    if (vid > 0 && seenTags.Add(vid)) handler(new VlanTag(vid));
                }
                if ((LldpParser.Parse(frame) ?? CdpParser.Parse(frame)) is { } info) handler(new Discovered(info));
                else if (StpParser.Parse(frame) is { } stp) handler(new Stp(stp));
            }
        }
        finally { Npcap.pcap_close(p); }
    }
}

/// Finds every DHCP server on the segment by broadcasting a DHCPDISCOVER and collecting OFFERs.
/// No DHCPREQUEST is sent, so no lease is taken. Ported from macos/Sources/SwitchScout/DHCPProbe.swift.
internal static class DhcpProbe
{
    public static Task<List<DhcpServerSeen>?> ServersAsync(NetInterface iface, string mac, double listenSeconds = 4) =>
        Task.Run(() => Run(iface, mac, listenSeconds));

    private static List<DhcpServerSeen>? Run(NetInterface iface, string mac, double listenSeconds)
    {
        var macBytes = mac.Split(':').Select(h => Convert.ToByte(h, 16)).ToArray();
        if (macBytes.Length != 6 || !Npcap.IsInstalled) return null;
        var (p, _, _) = Npcap.Open(iface.CaptureName, 100);
        if (p == IntPtr.Zero) return null;
        try
        {
            Npcap.SetFilter(p, "udp src port 67");
            uint xid = (uint)Random.Shared.NextInt64(1, uint.MaxValue);
            var frame = DhcpFrames.DiscoverFrame(macBytes, xid);
            if (Npcap.pcap_sendpacket(p, frame, frame.Length) != 0) return null;

            var seen = new List<DhcpServerSeen>();
            var deadline = DateTime.UtcNow.AddSeconds(listenSeconds);
            while (DateTime.UtcNow < deadline)
            {
                int r = Npcap.Next(p, out var f);
                if (r == 0) continue;
                if (r < 0) break;
                if (DhcpFrames.ParseOffer(f) is { } o && o.Xid == xid && seen.All(s => s.Name != o.Server.Name))
                    seen.Add(o.Server);
            }
            return seen;
        }
        finally { Npcap.pcap_close(p); }
    }
}
