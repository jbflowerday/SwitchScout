# SwitchScout for Windows (in progress)

A Windows port of SwitchScout. The macOS app lives at the repo root (`Sources/`, `Tests/`); this folder is a
separate .NET solution that ports its logic.

## Layout

| Project | What it is |
| --- | --- |
| `src/SwitchScout.Core` | Platform-neutral logic: LLDP, CDP and STP parsers and the `SwitchInfo` / `StpInfo` models. |
| `src/SwitchScout.App` | WPF desktop app (placeholder window for now). |
| `tests/SwitchScout.Tests` | xUnit tests that use the same hand-built frames as the Swift tests. |

## Build and test

Requires the .NET 10 SDK (pinned in `global.json`): `winget install Microsoft.DotNet.SDK.10`

```powershell
cd windows
dotnet build
dotnet test
```

## Porting status

| macOS source | Windows | Notes |
| --- | --- | --- |
| `DiscoveryParsers.swift`, `STPParser.swift`, `SwitchInfo.swift` | Ported | `SwitchScout.Core` |
| `DHCPProbe.swift` | Not started | Frame building/parsing is portable; sending needs Npcap |
| `PacketCapture.swift` | Not started | libpcap → Npcap (e.g. SharpPcap) |
| `NetworkInfo.swift` | Not started | `ipconfig`/`networksetup` → `System.Net.NetworkInformation` + WMI |
| `Diagnostics.swift` | Not started | Ping, DNS, public IP; speedtest has no `networkQuality` equivalent |
| `History.swift`, `Checks.swift` | Not started | Records, warnings, CSV/PDF export |
| `Views.swift`, `MoreViews.swift`, `AppModel.swift` | Not started | SwiftUI → WPF |

When a parser changes on the Mac side, update the matching C# file and keep the test frames in step.
