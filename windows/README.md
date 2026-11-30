# SwitchScout for Windows (preview)

The Windows version of SwitchScout: plug a PC into a network port and see which switch, port and VLANs it's on,
how it's addressed, and how well it performs. The macOS app lives in [`../macos`](../macos). This folder is a
separate .NET 10 / WPF app that ports its logic.

## Requirements

- Windows 10 or 11, x64
- **.NET 10 Desktop Runtime.** The setup checks for it and, only if it's missing, downloads it from Microsoft and
  installs it first. It isn't bundled.
- **[Npcap](https://npcap.com/#download)** (free) for LLDP, CDP, spanning tree and the extra-DHCP-server probe.
  Everything else works without it. If Npcap is missing, or its driver isn't running, the Switch card says so and
  offers a download link or a **Start Npcap driver** button (asks for admin once, then sets it to start with
  Windows). Npcap's licence doesn't allow bundling it in the installer.

## What works

| Card | Windows source |
| --- | --- |
| Switch (LLDP / CDP), Spanning Tree, 802.1Q tags | Npcap (`wpcap.dll`) capture, same parsers as macOS in `SwitchScout.Core` |
| Link | `NetworkInterface` + `MSFT_NetAdapter` (duplex) + the adapter's `*SpeedDuplex` setting (auto-negotiation) |
| IP Configuration | `NetworkInterface.GetIPProperties()` |
| DHCP | `Win32_NetworkAdapterConfiguration` (server, lease times), time-to-address on cable plug-in, rogue DHCP probe via Npcap |
| ICMP Ping | `IcmpSendEcho2Ex` bound to the adapter's IPv4 address (IPv6 uses the OS route) |
| DNS | Built-in DNS client (`DnsMessage`) sending from the adapter's address, plus split-DNS comparison |
| Internet | ipinfo.io / ipify over connections bound to the adapter |
| Speedtest | speed.cloudflare.com, 4 streams each way (replaces Apple's `networkQuality`) |
| Warnings, report, history, CSV | `SwitchScout.Core` (`Checks`, `Report`, `HistoryStore`) |

Settings (gear menu): run all tests when a cable is plugged in, and save results automatically. History is kept in
`%APPDATA%\SwitchScout\history.json`.

Not ported yet: PDF export, the full DHCP option list (Windows doesn't expose the raw lease packet), the DHCPv6
packet view, and a tray icon to match the macOS menu bar extra.

## Layout

| Project | What it is |
| --- | --- |
| `src/SwitchScout.Core` | Platform-neutral logic and models: LLDP/CDP/STP parsers, DHCP frames, DNS codec, warnings, reports, history. |
| `src/SwitchScout.App` | WPF app (Windows 11 Fluent theme, follows light/dark). `Platform/` holds the Windows-specific code. |
| `tests/SwitchScout.Tests` | xUnit tests. Parser tests use the same hand-built frames as the Swift tests. |
| `installer/Msi` | WiX MSI: installs `SwitchScout.exe` to Program Files with a Start menu shortcut. |
| `installer/Bundle` | WiX Burn setup that checks for / downloads the .NET Desktop Runtime, then installs the MSI. |

## Build, test, run

Requires the .NET 10 SDK (pinned in `global.json`): `winget install Microsoft.DotNet.SDK.10`

```powershell
cd windows
dotnet test
dotnet run --project src/SwitchScout.App
```

`SwitchScout.exe --screenshot out.png [seconds]` renders the window to a PNG after a delay and exits.

## Installer

```powershell
powershell -ExecutionPolicy Bypass -File windows\scripts\build-installer.ps1
```

Produces `windows/artifacts/SwitchScout-<version>-Setup.exe` (about 2 MB) and a `.sha256` file:

1. Runs the tests.
2. Publishes `SwitchScout.exe` as a small framework-dependent app.
3. Packs it into an MSI (per-machine, Start menu shortcut, upgrades in place).
4. Wraps that in a setup bootstrapper. At install time it looks for the .NET 10 Desktop Runtime and, if it's
   missing, downloads Microsoft's installer from `builds.dotnet.microsoft.com` and runs it first. The download URL,
   size and SHA-512 come from Microsoft's release metadata when you build, and the setup checks the download
   against them. `-DotNetVersion 10.0.x` pins a specific runtime instead of the latest.

The MSI on its own is also left in `artifacts/msi/` for machines that already have the runtime.

- **Version:** set `Version` in [`Directory.Build.props`](Directory.Build.props).
- **Signing:** set `SIGN_CERT_THUMBPRINT` to a code-signing certificate and have `signtool.exe` and the `wix` CLI
  on `PATH`. The exe, MSI and setup (including its engine) are signed. Unsigned builds install fine, but SmartScreen
  warns on other PCs.
- **Icon:** `scripts\make-icon.ps1` regenerates the icon and logo from `docs/screenshots/icon.png`.

When a parser changes on the Mac side, update the matching C# file and keep the test frames in step.
