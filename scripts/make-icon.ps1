<#
.SYNOPSIS
    Draws the Argus icon (the eye from the web app's top bar) into assets\argus.ico.

.DESCRIPTION
    Used by tray.ps1 for the notification area, its window and its shortcuts. Windows only
    (System.Drawing). Run it again after changing the drawing. Small sizes get a thicker ring so the
    eye is still an eye at 16 px.

.EXAMPLE
    .\scripts\make-icon.ps1
#>
[CmdletBinding()]
param([string]$OutFile = (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\argus.ico'))

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-EyeBitmap([int]$size) {
    $bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    # Rounded square, --accent to --accent-dim. The eye itself is white: accent on the app's dark
    # background disappears into a dark taskbar.
    $d = 2 * [Math]::Max(2.0, $size * 0.2)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $d, $d, 180, 90)
    $path.AddArc($size - $d, 0, $d, $d, 270, 90)
    $path.AddArc($size - $d, $size - $d, $d, $d, 0, 90)
    $path.AddArc(0, $size - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $rect = New-Object System.Drawing.RectangleF 0, 0, $size, $size
    $fill = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect,
        ([System.Drawing.ColorTranslator]::FromHtml('#4c9aff')),
        ([System.Drawing.ColorTranslator]::FromHtml('#2c5da8')), 45.0
    $g.FillPath($fill, $path)

    $stroke = $size * $(if ($size -le 24) { 0.115 } else { 0.085 })
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), ([single]$stroke)
    $ring = $size * 0.6
    $g.DrawEllipse($pen, [single](($size - $ring) / 2), [single](($size - $ring) / 2), [single]$ring, [single]$ring)
    $dot = $size * 0.26
    $g.FillEllipse([System.Drawing.Brushes]::White, [single](($size - $dot) / 2), [single](($size - $dot) / 2), [single]$dot, [single]$dot)

    $pen.Dispose(); $fill.Dispose(); $path.Dispose(); $g.Dispose()
    $bmp
}

# An .ico holding PNG images, which Windows reads at every size.
$sizes = @(16, 20, 24, 32, 40, 48, 64, 128, 256)
$images = foreach ($s in $sizes) {
    $bmp = New-EyeBitmap $s
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    , $ms.ToArray()
}

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutFile) | Out-Null
$out = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$images[$i].Length); $bw.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($png in $images) { $bw.Write([byte[]]$png) }
$bw.Flush()
[System.IO.File]::WriteAllBytes($OutFile, $out.ToArray())
$bw.Dispose()
Write-Host "Wrote $OutFile"
