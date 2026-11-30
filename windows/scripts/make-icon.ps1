# Builds windows/src/SwitchScout.App/Assets/SwitchScout.ico from docs/screenshots/icon.png
# (the same artwork as the macOS icon). Each size is stored as a PNG inside the .ico.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$root = Resolve-Path "$PSScriptRoot\..\.."
$src  = Join-Path $root 'docs\screenshots\icon.png'
$out  = Join-Path $root 'windows\src\SwitchScout.App\Assets\SwitchScout.ico'
New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null

$sizes  = 16, 24, 32, 48, 64, 128, 256
$source = [Drawing.Image]::FromFile($src)
$images = foreach ($s in $sizes) {
    $bmp = New-Object Drawing.Bitmap $s, $s
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.PixelOffsetMode = 'HighQuality'
    $g.DrawImage($source, 0, 0, $s, $s)
    $g.Dispose()
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    , $ms.ToArray()
}
$source.Dispose()

# 64 px logo for the setup bootstrapper's window
[IO.File]::WriteAllBytes((Join-Path (Split-Path $out) 'SwitchScout-64.png'), $images[[array]::IndexOf($sizes, 64)])

$fs = [IO.File]::Create($out)
$w = New-Object IO.BinaryWriter $fs
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)     # ICONDIR
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {                                      # ICONDIRENTRY
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$images[$i].Length); $w.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $w.Write($img) }
$w.Dispose()
Copy-Item $src (Join-Path (Split-Path $out) 'SwitchScout.png') -Force
Write-Host "Wrote $out"
