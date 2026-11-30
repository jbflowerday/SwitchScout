# Builds the Windows installer: windows/artifacts/SwitchScout-<version>-Setup.exe
#
#   powershell -ExecutionPolicy Bypass -File windows\scripts\build-installer.ps1
#
# 1. Runs the tests.
# 2. Publishes SwitchScout.exe as a small framework-dependent app (it runs on the shared .NET Desktop Runtime).
# 3. Packs it into SwitchScout-<version>-x64.msi.
# 4. Wraps the MSI in a setup bootstrapper that checks for the .NET 10 Desktop Runtime and, only if it's
#    missing, downloads it from Microsoft (builds.dotnet.microsoft.com) and installs it first. The runtime is
#    not embedded: its download URL, size and SHA-512 are read from Microsoft's release metadata at build time
#    and the bootstrapper verifies the download against them.
#
# Code signing (optional): set $env:SIGN_CERT_THUMBPRINT to a code-signing certificate in your store and have
# signtool.exe (Windows SDK) on PATH. The exe, MSI and setup are signed. Unsigned builds work but SmartScreen
# warns on other PCs.
param(
    [switch]$SkipTests,
    # Pin a specific .NET Desktop Runtime (e.g. 10.0.15) instead of the latest 10.0 release.
    [string]$DotNetVersion
)
$ErrorActionPreference = 'Stop'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'

$win       = (Resolve-Path "$PSScriptRoot\..").Path
$artifacts = Join-Path $win 'artifacts'
$publish   = Join-Path $artifacts 'publish'
$msiOut    = Join-Path $artifacts 'msi'
Remove-Item -Recurse -Force $artifacts -ErrorAction SilentlyContinue

function Invoke-Step($name, [scriptblock]$cmd) {
    Write-Host "==> $name" -ForegroundColor Cyan
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "$name failed (exit $LASTEXITCODE)" }
}

function Invoke-Sign($file) {
    if (-not $env:SIGN_CERT_THUMBPRINT) { return }
    Invoke-Step "Sign $(Split-Path $file -Leaf)" {
        signtool sign /sha1 $env:SIGN_CERT_THUMBPRINT /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 $file
    }
}

# --- .NET Desktop Runtime download details (from Microsoft) ---
Write-Host "==> Look up .NET Desktop Runtime" -ForegroundColor Cyan
$meta = Invoke-RestMethod 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json'
$release = if ($DotNetVersion) {
    $meta.releases | Where-Object { $_.windowsdesktop.version -eq $DotNetVersion } | Select-Object -First 1
} else {
    $meta.releases | Where-Object { $_.'release-version' -eq $meta.'latest-release' } | Select-Object -First 1
}
if (-not $release) { throw ".NET Desktop Runtime $DotNetVersion not found in Microsoft's 10.0 release metadata" }
$rt = $release.windowsdesktop.files | Where-Object { $_.rid -eq 'win-x64' -and $_.name -like '*.exe' } | Select-Object -First 1
if ($rt.url -notmatch '^https://builds\.dotnet\.microsoft\.com/') { throw "Unexpected runtime download host: $($rt.url)" }
$rtSize = (Invoke-WebRequest -Method Head -Uri $rt.url -UseBasicParsing).Headers['Content-Length']
$rtVersion = $release.windowsdesktop.version
Write-Host "    Desktop Runtime $rtVersion, $([math]::Round($rtSize / 1MB, 1)) MB, $($rt.url)"

# --- App ---
if (-not $SkipTests) {
    Invoke-Step 'Test' { dotnet test (Join-Path $win 'SwitchScout.sln') -c Release -nologo -v q }
}
Invoke-Step 'Publish app' {
    dotnet publish (Join-Path $win 'src\SwitchScout.App\SwitchScout.App.csproj') -c Release -o $publish -nologo -v q
}
Invoke-Sign (Join-Path $publish 'SwitchScout.exe')

# --- MSI ---
Invoke-Step 'Build MSI' {
    dotnet build (Join-Path $win 'installer\Msi\SwitchScout.Msi.wixproj') -c Release -nologo -v q `
        "-p:PublishDir=$publish\" "-p:OutputPath=$msiOut\"
}
$msi = Get-ChildItem $msiOut -Filter 'SwitchScout-*.msi' | Select-Object -First 1
Invoke-Sign $msi.FullName

# --- Setup bootstrapper ---
Invoke-Step 'Build setup' {
    dotnet build (Join-Path $win 'installer\Bundle\SwitchScout.Bundle.wixproj') -c Release -nologo -v q `
        "-p:OutputPath=$artifacts\" "-p:MsiPath=$($msi.FullName)" `
        "-p:DotNetVersion=$rtVersion" "-p:DotNetUrl=$($rt.url)" "-p:DotNetHash=$($rt.hash)" "-p:DotNetSize=$rtSize"
}
$setup = Get-ChildItem $artifacts -Filter 'SwitchScout-*-Setup.exe' | Select-Object -First 1
if ($env:SIGN_CERT_THUMBPRINT) {
    # A bundle's embedded engine must be signed separately before the bundle itself.
    $engine = Join-Path $artifacts 'engine.exe'
    Invoke-Step 'Detach engine' { wix burn detach $setup.FullName -engine $engine }
    Invoke-Sign $engine
    Invoke-Step 'Reattach engine' { wix burn reattach $setup.FullName -engine $engine -o $setup.FullName }
    Remove-Item $engine
    Invoke-Sign $setup.FullName
}
Get-ChildItem $artifacts -Filter '*.wixpdb' | Remove-Item

$hash = (Get-FileHash $setup.FullName -Algorithm SHA256).Hash.ToLower()
Set-Content "$($setup.FullName).sha256" "$hash  $($setup.Name)" -Encoding ascii
Write-Host ""
Write-Host "Built $($setup.FullName) ($([math]::Round($setup.Length / 1MB, 1)) MB)" -ForegroundColor Green
Write-Host "      $($msi.FullName) (MSI only, needs .NET $rtVersion Desktop Runtime already installed)"
Write-Host "SHA256 $hash"
if (-not $env:SIGN_CERT_THUMBPRINT) { Write-Host "Unsigned: set SIGN_CERT_THUMBPRINT to sign." -ForegroundColor Yellow }
