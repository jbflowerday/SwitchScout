<p align="center">
  <img src="docs/screenshots/icon.png" width="128" alt="SwitchScout icon">
</p>

<h1 align="center">SwitchScout</h1>

<p align="center">
  Plug your Mac or PC into a network port and see which switch, port and VLANs it's on, plus how it's addressed and how well it performs.<br>
  Native apps for macOS and Windows, for network techs, installers and anyone checking a wired drop.
</p>

<p align="center">
  <a href="https://github.com/jbflowerday/SwitchScout/releases/latest"><b>⬇︎ Download the latest release</b></a>
</p>

<p align="center">
  <b>macOS</b>: 14 Sonoma or later &nbsp;·&nbsp; Apple silicon &amp; Intel &nbsp;·&nbsp; signed &amp; notarized<br>
  <b>Windows</b> (preview): 10 or 11, x64 &nbsp;·&nbsp; installs .NET 10 if needed &nbsp;·&nbsp; unsigned for now
</p>

![SwitchScout main window](docs/screenshots/main.png)

Screenshots are from the macOS app. The Windows app has the same cards and layout in the Windows 11 style; see
[what's different on Windows](#windows) below.

## What it shows

### The switch you're plugged into (LLDP / CDP)
SwitchScout listens passively for the switch's LLDP and Cisco CDP announcements and shows:

- **Untagged (native) VLAN**, **tagged VLANs** and **voice VLAN**
- **Switch port** and **port description**
- **Switch hostname**, **description** (model / software version) and **management IP**
- **Auto‑negotiation**: supported/enabled, advertised modes and the speed/duplex the switch negotiated
- Max frame size, PoE class/allocation, capabilities and chassis ID
- Any 802.1Q VLAN tags seen on the wire

It keeps listening the whole time, so details update as the switch re‑announces (LLDP about every 30 s, CDP about every 60 s).

### Spanning tree
Root bridge, root path cost, the switch's bridge ID, port ID and port role (RSTP/MSTP), timers, and topology‑change warnings. Shows each VLAN separately for Cisco PVST+ / Rapid PVST+.

### Link, IP and DHCP
- **Link:** up/down, speed and duplex, auto‑negotiation, MTU, MAC address
- **IP:** IPv4 address and subnet mask, IPv6 (global, unique‑local, link‑local), IPv4/IPv6 gateways, DNS servers, search domains
- **DHCP:** server, domain, lease time, renew/rebind timers, lease start/expiry, and every DHCP option
- **Time to address:** how long DHCP took from the moment the cable went in
- **Additional DHCP servers:** a DHCP discover (no lease is taken) finds any other DHCP server on the segment, such as a rogue router

### Connectivity and internet
- **ICMP ping** to the gateway, DNS server, 1.1.1.1, 8.8.8.8, a DNS‑resolved host, IPv6, and a custom host, all sent out of the selected interface
- **DNS test:** lookup times against every DNS server, plus a split‑DNS comparison for an internal name
- **Public IP:** IPv4 and IPv6, with ISP and location
- **Speedtest:** download, upload and idle latency, using Apple's built‑in `networkQuality` on macOS (which also reports responsiveness) and Cloudflare's speed test on Windows

![Spanning tree, DNS, ping and internet cards](docs/screenshots/main-lower.png)

### Warnings
A warning bar appears when something looks wrong:
- the switch and the computer disagree on speed or duplex
- the link came up at 10/100 Mbps or half duplex
- auto‑negotiation is off
- the computer self‑assigned a 169.254 address
- spanning tree is changing topology

## Built for working through a floor of ports
- **Auto‑run on plug‑in:** all tests start as soon as the cable is connected.
- **Port labels and history:** label a port (e.g. "Level 3 – Desk 3.14"), save the result (⌘S / Ctrl+S) or let auto‑save do it, and review everything later in **History** (⌘Y on macOS, the History button on Windows).
- **Export** selected (or all) results to **CSV** for spreadsheets, or to **PDF** for handover reports on macOS. **Copy Report** (⇧⌘C / Ctrl+Shift+C) puts a plain‑text summary on the clipboard.

![History window with saved results](docs/screenshots/history.png)

## Menu bar (macOS)
An RJ45 icon in the menu bar shows link state and the untagged VLAN at a glance. Click it for a scrollable summary: switch, IP, link, ping and internet, plus Run All, Save, Open Window and Settings.

While the menu bar icon is on (the default), SwitchScout lives in the menu bar. It launches straight into the menu bar with no window, and its Dock icon shows only while the main window is open. Open the window from the popover's **Open Window** button, or by opening SwitchScout again from Finder, Spotlight or Launchpad. To make it a normal Dock app that quits when you close the window, turn off **Show in menu bar** in Settings (⌘, or the ⚙︎ button in the popover).

Closing the main window leaves SwitchScout running in the menu bar.

<p align="center"><img src="docs/screenshots/menubar.png" width="380" alt="Menu bar popover"></p>

## Install

### macOS
1. Download **SwitchScout.zip** from the [latest release](https://github.com/jbflowerday/SwitchScout/releases/latest).
2. Unzip it and drag **SwitchScout** into **Applications**.
3. Open it. It's signed with a Developer ID and notarized by Apple, so no Gatekeeper workaround is needed.

**Packet capture permission.** Reading LLDP, CDP and spanning tree needs access to the Mac's packet capture devices (`/dev/bpf*`).
- If you've installed Wireshark with its **ChmodBPF** helper, you're already set.
- Otherwise the Switch card shows **Grant Capture Access…**. It asks for an admin password and lets admin users capture until the next restart.

Everything else (IP, DHCP, ping, DNS, speedtest) works without it.

### Windows
1. Download **SwitchScout-x.y.z-Setup.exe** from the [latest release](https://github.com/jbflowerday/SwitchScout/releases/latest).
2. Run it. It isn't code-signed yet, so SmartScreen may say "Windows protected your PC": choose **More info → Run anyway**.
3. If the PC doesn't have the **.NET 10 Desktop Runtime**, the setup downloads it from Microsoft and installs it first. Then it installs SwitchScout to Program Files with a Start menu shortcut.

**Packet capture.** Reading LLDP, CDP and spanning tree (and looking for extra DHCP servers) needs **[Npcap](https://npcap.com/#download)**, the free capture driver Wireshark uses. Its licence doesn't allow bundling it, so install it separately.
- If Npcap is missing, the Switch card links to the download.
- If it's installed but its driver isn't running, the Switch card shows **Start Npcap driver**. It asks for admin approval once and sets the driver to start with Windows.

Everything else works without it.

<a id="windows"></a>**What's different on Windows (preview).** The cards, warnings, history and CSV export match the Mac app. Not there yet: PDF export, the full list of DHCP options (Windows doesn't expose the raw lease packet), and a tray icon like the macOS menu bar extra. Pings, DNS lookups and the internet tests are sent from the selected adapter's address. IPv6 pings use the system's route. See [windows/README.md](windows/README.md) for details.

## Privacy
SwitchScout has no accounts, analytics or telemetry, and saved history stays on your computer (`~/Library/Application Support/SwitchScout/` on macOS, `%APPDATA%\SwitchScout\` on Windows). The only outside services it contacts are the ones the tests need:

| Test | Contacts |
|---|---|
| Public IP | `ipinfo.io`, `api.ipify.org`, `api6.ipify.org` |
| Speedtest | Apple's `networkQuality` servers (macOS), `speed.cloudflare.com` (Windows) |
| Ping / DNS test | 1.1.1.1, 8.8.8.8, apple.com, google.com, microsoft.com, and your own gateway/DNS servers |
| Windows setup | `builds.dotnet.microsoft.com`, only if the .NET 10 Desktop Runtime needs installing |

## Why it isn't on the Mac App Store
App Store apps must run in Apple's sandbox, and the sandbox blocks the raw packet capture needed for LLDP, CDP and spanning tree. So SwitchScout is distributed as a notarized download instead.

## Repository layout
| Folder | What's in it |
|---|---|
| [`macos/`](macos) | The macOS app (Swift / SwiftUI) |
| [`windows/`](windows) | Windows version, in preview (.NET 10 / WPF). See [windows/README.md](windows/README.md) for requirements and building |
| [`docs/`](docs) | Screenshots used in this README |

## Building from source (macOS)
Requires Xcode 15 or later (Swift 5.10+).

```bash
git clone https://github.com/jbflowerday/SwitchScout.git
cd SwitchScout/macos
./build-app.sh            # → build/SwitchScout.app and build/SwitchScout.zip (universal)
swift test                # unit tests (LIVE_TESTS=1 swift test also hits the network)
```

`build-app.sh` signs with `$SIGN_IDENTITY` if set; otherwise it uses a *Developer ID Application* certificate, then *Apple Development*, then ad‑hoc. To notarize a release:

```bash
xcrun notarytool store-credentials notary --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID   # once
NOTARY_PROFILE=notary ./build-app.sh
```

Other handy bits (run from `macos/`):
- `open build/SwitchScout.app --args --demo` launches with sample data and touches no real network. That's how the screenshots were made.
- `scripts/make-icon.sh` regenerates the app icon from the same RJ45 drawing used in the menu bar.

### How it works (macOS)
| Area | Source |
|---|---|
| LLDP, CDP, STP, 802.1Q tags | libpcap / BPF, parsed in Swift (`DiscoveryParsers.swift`, `STPParser.swift`) |
| Extra DHCP servers | Raw DHCPDISCOVER over BPF, collecting OFFERs (`DHCPProbe.swift`) |
| Link, addresses, routes | `getifaddrs`, SystemConfiguration, `ifconfig`, `netstat` |
| DHCP lease | `ipconfig getpacket` / `getsummary` |
| DNS | `scutil --dns`, `dig` |
| Ping / public IP / speedtest | `ping` (bound to the interface), `curl --interface`, `networkQuality -I` |

## Building from source (Windows)
Requires the .NET 10 SDK (`winget install Microsoft.DotNet.SDK.10`).

```powershell
git clone https://github.com/jbflowerday/SwitchScout.git
cd SwitchScout\windows
dotnet test                                    # unit tests, including the same LLDP/CDP/STP frames as the Swift tests
dotnet run --project src/SwitchScout.App       # run the app
powershell -ExecutionPolicy Bypass -File scripts\build-installer.ps1   # → artifacts\SwitchScout-<version>-Setup.exe
```

The LLDP, CDP and STP parsers are line-for-line ports of the Swift ones, in `windows/src/SwitchScout.Core`. Capture goes through Npcap's `wpcap.dll`, which has the same libpcap API the Mac app uses. [windows/README.md](windows/README.md) covers the rest: how each card gets its data on Windows, the installer and signing.

## License
SwitchScout is released under the [MIT License](LICENSE).
