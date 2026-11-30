using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

namespace SwitchScout.App.Platform;

/// Thin P/Invoke layer over Npcap's wpcap.dll (the same libpcap API the macOS app uses).
/// Npcap installs it to System32\Npcap, which isn't on the DLL search path, so a resolver points there.
internal static class Npcap
{
    public const string DownloadUrl = "https://npcap.com/#download";
    private const string Lib = "wpcap";
    public const int PCAP_ERRBUF_SIZE = 256;
    public const int DLT_EN10MB = 1;
    public const int PCAP_D_IN = 1;
    public const int PCAP_ERROR_PERM_DENIED = -8;

    static Npcap()
    {
        NativeLibrary.SetDllImportResolver(typeof(Npcap).Assembly, (name, asm, path) =>
        {
            if (name != Lib) return IntPtr.Zero;
            var npcapDir = Path.Combine(Environment.SystemDirectory, "Npcap");
            // Packet.dll sits next to wpcap.dll and must load from there too.
            SetDllDirectory(npcapDir);
            if (NativeLibrary.TryLoad(Path.Combine(npcapDir, "wpcap.dll"), out var h)) return h;
            return NativeLibrary.TryLoad("wpcap.dll", asm, path, out h) ? h : IntPtr.Zero;
        });
    }

    private static bool? _available;
    public static bool IsInstalled
    {
        get
        {
            if (_available is bool b) return b;
            try { _ = pcap_lib_version(); _available = true; }
            catch (DllNotFoundException) { _available = false; }
            catch (EntryPointNotFoundException) { _available = false; }
            return _available.Value;
        }
    }

    public static string Version => IsInstalled ? Marshal.PtrToStringAnsi(pcap_lib_version()) ?? "" : "";

    /// True when the npcap driver service exists but isn't running (it may be set to Manual start).
    public static bool DriverStopped
    {
        get
        {
            try
            {
                // npcap is a kernel driver, so it's listed under Win32_SystemDriver rather than Win32_Service.
                using var s = new System.Management.ManagementObjectSearcher("SELECT State FROM Win32_SystemDriver WHERE Name = 'npcap'");
                return s.Get().Cast<System.Management.ManagementObject>().Any(o => (string)o["State"] != "Running");
            }
            catch (System.Management.ManagementException) { return false; }
        }
    }

    /// Starts the npcap driver (UAC prompt) and sets it to start with Windows. Returns false if cancelled or failed.
    public static async Task<bool> StartDriverElevatedAsync()
    {
        var psi = new System.Diagnostics.ProcessStartInfo("cmd.exe", "/c sc.exe config npcap start= system & sc.exe start npcap")
        {
            UseShellExecute = true, Verb = "runas", WindowStyle = System.Diagnostics.ProcessWindowStyle.Hidden,
        };
        try
        {
            using var p = System.Diagnostics.Process.Start(psi);
            if (p is null) return false;
            await p.WaitForExitAsync();
        }
        catch (System.ComponentModel.Win32Exception) { return false; }   // UAC cancelled
        return !DriverStopped;
    }

    /// Opens `device` for capture. Returns the handle, or an error message.
    public static (IntPtr Handle, string? Error, bool PermissionDenied) Open(string device, int timeoutMs)
    {
        var err = new StringBuilder(PCAP_ERRBUF_SIZE);
        var p = pcap_create(device, err);
        if (p == IntPtr.Zero) return (IntPtr.Zero, err.ToString(), false);
        pcap_set_snaplen(p, 2048);
        pcap_set_promisc(p, 1);
        pcap_set_timeout(p, timeoutMs);
        pcap_set_immediate_mode(p, 1);
        int rc = pcap_activate(p);
        if (rc < 0)
        {
            var msg = GetError(p);
            pcap_close(p);
            bool denied = rc == PCAP_ERROR_PERM_DENIED || msg.Contains("access", StringComparison.OrdinalIgnoreCase)
                          || msg.Contains("permission", StringComparison.OrdinalIgnoreCase);
            return (IntPtr.Zero, msg, denied);
        }
        return (p, null, false);
    }

    public static bool SetFilter(IntPtr p, string filter)
    {
        var prog = Marshal.AllocHGlobal(16);   // struct bpf_program { u_int bf_len; struct bpf_insn *bf_insns; }
        try
        {
            if (pcap_compile(p, prog, filter, 1, 0xffffffff) != 0) return false;
            int rc = pcap_setfilter(p, prog);
            pcap_freecode(prog);
            return rc == 0;
        }
        finally { Marshal.FreeHGlobal(prog); }
    }

    /// 1 = packet, 0 = timeout, negative = error / end.
    public static int Next(IntPtr p, out byte[] frame)
    {
        frame = Array.Empty<byte>();
        int r = pcap_next_ex(p, out var hdr, out var data);
        if (r != 1 || hdr == IntPtr.Zero || data == IntPtr.Zero) return r;
        // struct pcap_pkthdr { struct timeval ts (2 x 32-bit long on Windows); bpf_u_int32 caplen; bpf_u_int32 len; }
        int caplen = Marshal.ReadInt32(hdr, 8);
        frame = new byte[caplen];
        Marshal.Copy(data, frame, 0, caplen);
        return 1;
    }

    public static string GetError(IntPtr p) => Marshal.PtrToStringAnsi(pcap_geterr(p)) ?? "unknown pcap error";

    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetDllDirectory(string path);

    [DllImport(Lib)] private static extern IntPtr pcap_lib_version();
    [DllImport(Lib, CharSet = CharSet.Ansi)] private static extern IntPtr pcap_create(string source, StringBuilder errbuf);
    [DllImport(Lib)] private static extern int pcap_set_snaplen(IntPtr p, int snaplen);
    [DllImport(Lib)] private static extern int pcap_set_promisc(IntPtr p, int promisc);
    [DllImport(Lib)] private static extern int pcap_set_timeout(IntPtr p, int ms);
    [DllImport(Lib)] private static extern int pcap_set_immediate_mode(IntPtr p, int on);
    [DllImport(Lib)] private static extern int pcap_activate(IntPtr p);
    [DllImport(Lib)] public static extern int pcap_datalink(IntPtr p);
    [DllImport(Lib)] public static extern int pcap_setdirection(IntPtr p, int dir);
    [DllImport(Lib, CharSet = CharSet.Ansi)] private static extern int pcap_compile(IntPtr p, IntPtr fp, string str, int optimize, uint netmask);
    [DllImport(Lib)] private static extern int pcap_setfilter(IntPtr p, IntPtr fp);
    [DllImport(Lib)] private static extern void pcap_freecode(IntPtr fp);
    [DllImport(Lib)] private static extern int pcap_next_ex(IntPtr p, out IntPtr header, out IntPtr data);
    [DllImport(Lib)] public static extern int pcap_sendpacket(IntPtr p, byte[] buf, int size);
    [DllImport(Lib)] private static extern IntPtr pcap_geterr(IntPtr p);
    [DllImport(Lib)] public static extern void pcap_close(IntPtr p);
}
