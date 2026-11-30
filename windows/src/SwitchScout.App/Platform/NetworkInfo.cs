using System.Management;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using SwitchScout.Core;

namespace SwitchScout.App.Platform;

/// Adapter, link, addressing and DHCP lease details from Windows.
/// The macOS app gets these from SystemConfiguration, ifconfig, netstat, scutil and ipconfig.
internal static class NetworkInfo
{
    // MARK: Interfaces

    /// Physical wired and Wi-Fi adapters, wired first. Virtual adapters (VPN, Hyper-V, VMware…) are left out.
    public static List<NetInterface> Interfaces()
    {
        var physical = PhysicalAdapterIds();
        var list = new List<NetInterface>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            bool wired = ni.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.GigabitEthernet
                or NetworkInterfaceType.FastEthernetT or NetworkInterfaceType.FastEthernetFx or NetworkInterfaceType.Ethernet3Megabit;
            bool wifi = ni.NetworkInterfaceType == NetworkInterfaceType.Wireless80211;
            if (!wired && !wifi) continue;
            if (physical != null && !physical.Contains(ni.Id)) continue;
            list.Add(new NetInterface(ni.Id, ni.Name, ni.Description, wired));
        }
        return list.OrderBy(i => i.IsWired ? 0 : 1).ThenBy(i => i.Name, StringComparer.OrdinalIgnoreCase).ToList();
    }

    /// GUIDs of adapters with a physical connector (what Get-NetAdapter -Physical shows). Null if WMI fails.
    private static HashSet<string>? PhysicalAdapterIds()
    {
        try
        {
            using var s = new ManagementObjectSearcher(@"root\StandardCimv2",
                "SELECT DeviceID FROM MSFT_NetAdapter WHERE ConnectorPresent = TRUE");
            return s.Get().Cast<ManagementObject>().Select(o => (string)o["DeviceID"]).ToHashSet(StringComparer.OrdinalIgnoreCase);
        }
        catch (ManagementException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public static NetworkInterface? Find(string id) =>
        NetworkInterface.GetAllNetworkInterfaces().FirstOrDefault(n => n.Id == id);

    // MARK: Link

    /// Cheap carrier check suitable for fast polling.
    public static bool? LinkActive(string id) => Find(id) is { } ni ? ni.OperationalStatus == OperationalStatus.Up : null;

    public static LinkStatus Link(string id)
    {
        var s = new LinkStatus();
        if (Find(id) is not { } ni) return s;
        s.Active = ni.OperationalStatus == OperationalStatus.Up;
        var mac = ni.GetPhysicalAddress().GetAddressBytes();
        if (mac.Length == 6) s.Mac = Bytes.Mac(mac);
        try { s.Mtu = ni.GetIPProperties().GetIPv4Properties()?.Mtu; } catch (NetworkInformationException) { }
        if (!s.Active) return s;
        if (ni.Speed > 0) s.SpeedMbps = ni.Speed / 1_000_000;
        try
        {
            using var a = new ManagementObjectSearcher(@"root\StandardCimv2",
                $"SELECT FullDuplex FROM MSFT_NetAdapter WHERE DeviceID = '{id}'");
            foreach (ManagementObject o in a.Get()) s.FullDuplex = o["FullDuplex"] as bool?;

            // *SpeedDuplex 0 = Auto Negotiation; anything else is a forced speed/duplex.
            using var p = new ManagementObjectSearcher(@"root\StandardCimv2",
                $"SELECT RegistryValue FROM MSFT_NetAdapterAdvancedPropertySettingData WHERE InstanceID LIKE '{id}%' AND RegistryKeyword = '*SpeedDuplex'");
            foreach (ManagementObject o in p.Get())
                if (o["RegistryValue"] is string[] v && v.Length > 0) s.AutoNegotiation = v[0] == "0";
        }
        catch (ManagementException) { }
        catch (UnauthorizedAccessException) { }
        return s;
    }

    /// Current IPv4 addresses on the adapter.
    public static List<string> IPv4Addresses(string id) =>
        Find(id)?.GetIPProperties().UnicastAddresses
            .Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
            .Select(a => a.Address.ToString()).ToList() ?? new();

    // MARK: IP addressing

    public static IPConfig IPConfig(string id)
    {
        var c = new IPConfig();
        if (Find(id) is not { } ni) return c;
        var props = ni.GetIPProperties();
        foreach (var a in props.UnicastAddresses)
        {
            if (a.Address.AddressFamily == AddressFamily.InterNetwork)
                c.IPv4.Add(new IPv4Addr(a.Address.ToString(), a.IPv4Mask.ToString(), a.PrefixLength));
            else if (a.Address.AddressFamily == AddressFamily.InterNetworkV6)
            {
                var ip = a.Address;
                var text = new IPAddress(ip.GetAddressBytes()).ToString();   // without %scope
                string scope = ip.IsIPv6LinkLocal ? "link-local" : (ip.GetAddressBytes()[0] & 0xfe) == 0xfc ? "unique-local" : "global";
                c.IPv6.Add(new IPv6Addr(text, a.PrefixLength, scope));
            }
        }
        foreach (var g in props.GatewayAddresses.Select(g => g.Address))
        {
            if (g.AddressFamily == AddressFamily.InterNetwork && !g.Equals(IPAddress.Any)) c.Gateway4 ??= g.ToString();
            if (g.AddressFamily == AddressFamily.InterNetworkV6) c.Gateway6 ??= new IPAddress(g.GetAddressBytes()).ToString();
        }
        c.DnsServers = props.DnsAddresses
            .Where(d => !(d.IsIPv6SiteLocal && d.ToString().StartsWith("fec0:0:0:ffff", StringComparison.OrdinalIgnoreCase)))
            .Select(d => d.AddressFamily == AddressFamily.InterNetworkV6 ? new IPAddress(d.GetAddressBytes()).ToString() : d.ToString())
            .Distinct().ToList();
        if (!string.IsNullOrEmpty(props.DnsSuffix)) c.SearchDomains.Add(props.DnsSuffix);
        var global = IPGlobalProperties.GetIPGlobalProperties().DomainName;
        if (!string.IsNullOrEmpty(global) && !c.SearchDomains.Contains(global)) c.SearchDomains.Add(global);
        return c;
    }

    // MARK: DHCP

    public static DhcpInfo? Dhcp(string id)
    {
        try
        {
            using var s = new ManagementObjectSearcher(
                "SELECT DHCPEnabled, DHCPServer, DHCPLeaseObtained, DHCPLeaseExpires, DNSDomain, IPAddress, IPSubnet, " +
                $"DefaultIPGateway, DNSServerSearchOrder FROM Win32_NetworkAdapterConfiguration WHERE SettingID = '{id}'");
            foreach (ManagementObject o in s.Get())
            {
                if (o["DHCPEnabled"] is not true || o["DHCPServer"] is not string server) return null;
                var ips = o["IPAddress"] as string[] ?? Array.Empty<string>();
                var masks = o["IPSubnet"] as string[] ?? Array.Empty<string>();
                int v4 = Array.FindIndex(ips, ip => !ip.Contains(':'));
                if (v4 >= 0 && ips[v4].StartsWith("169.254.")) return null;
                var info = new DhcpInfo
                {
                    Server = server,
                    AssignedIP = v4 >= 0 ? ips[v4] : null,
                    SubnetMask = v4 >= 0 && v4 < masks.Length ? masks[v4] : null,
                    Routers = (o["DefaultIPGateway"] as string[] ?? Array.Empty<string>()).Where(g => !g.Contains(':')).ToList(),
                    Dns = (o["DNSServerSearchOrder"] as string[] ?? Array.Empty<string>()).ToList(),
                    Domain = o["DNSDomain"] as string,
                    LeaseStart = CimDate(o["DHCPLeaseObtained"]),
                    LeaseExpires = CimDate(o["DHCPLeaseExpires"]),
                };
                if (info.LeaseStart is DateTime a && info.LeaseExpires is DateTime b && b > a)
                    info.LeaseSeconds = (int)Math.Min(int.MaxValue, (b - a).TotalSeconds);
                return info;
            }
        }
        catch (ManagementException) { }
        catch (UnauthorizedAccessException) { }
        return null;
    }

    private static DateTime? CimDate(object? v) =>
        v is string s && s.Length > 0 ? ManagementDateTimeConverter.ToDateTime(s) : null;
}
