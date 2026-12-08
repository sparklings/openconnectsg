#Requires -Version 5.1
<#
.SYNOPSIS
  Generates the multi-resolution tray/window icons (src\icons\ocsg-<state>.ico) used by openconnectsg-tray.ps1.
.DESCRIPTION
  Draws a shield + lock motif per connection state with GDI+ (anti-aliased) at 16/24/32/48/64/256 px
  and writes real .ico files (<=48 px as 32-bit DIB, >=64 px as PNG frames). Development tool, not shipped.
  States: connected (emerald), connecting (amber), disconnected (slate gray), error (slate + red badge).
.NOTES
  Save encoding: UTF-8 with BOM, CRLF line endings.
  Usage: powershell -NoProfile -File tools\New-TrayIcons.ps1 [-OutDir <dir>] [-Preview <png>]
#>
param(
  [string]$OutDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\icons'),
  [string]$Preview
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$script:Sizes = 16, 24, 32, 48, 64, 256
$script:Palette = @{
  connected    = @{ Fill = [System.Drawing.Color]::FromArgb(16, 168, 106);  Edge = [System.Drawing.Color]::FromArgb(8, 110, 70) }
  connecting   = @{ Fill = [System.Drawing.Color]::FromArgb(245, 166, 35);  Edge = [System.Drawing.Color]::FromArgb(176, 108, 0) }
  disconnected = @{ Fill = [System.Drawing.Color]::FromArgb(100, 116, 139); Edge = [System.Drawing.Color]::FromArgb(51, 65, 85) }
  error        = @{ Fill = [System.Drawing.Color]::FromArgb(100, 116, 139); Edge = [System.Drawing.Color]::FromArgb(51, 65, 85) }
}

function New-StateBitmap([string]$state, [int]$px) {
  $bmp = New-Object System.Drawing.Bitmap($px, $px, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'; $g.Clear([System.Drawing.Color]::Transparent)
  $g.ScaleTransform($px / 64.0, $px / 64.0)          # design on a 64x64 grid
  $c = $script:Palette[$state]
  $shield = New-Object System.Drawing.Drawing2D.GraphicsPath
  $shield.AddLine(32, 3, 57, 11)
  $shield.AddBezier(57, 11, 57, 38, 47, 53, 32, 61)
  $shield.AddBezier(32, 61, 17, 53, 7, 38, 7, 11)
  $shield.CloseFigure()
  $edgeW = [Math]::Max(2.0, 64.0 / $px * 1.2)         # keep a visible outline at 16 px
  $g.FillPath((New-Object System.Drawing.SolidBrush($c.Fill)), $shield)
  $g.DrawPath((New-Object System.Drawing.Pen($c.Edge, $edgeW)), $shield)
  $white = [System.Drawing.Color]::White
  $pen = New-Object System.Drawing.Pen($white, 5.5); $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
  $wb = New-Object System.Drawing.SolidBrush($white)
  switch ($state) {
    'connected' {      # closed lock
      $g.DrawArc($pen, 24, 15, 16, 18, 180, 180)
      $g.DrawLine($pen, 24, 24, 24, 31); $g.DrawLine($pen, 40, 24, 40, 31)
      $g.FillRectangle($wb, 20, 30, 24, 19)
      $g.FillEllipse((New-Object System.Drawing.SolidBrush($c.Edge)), 29.5, 35, 5, 5)
    }
    'connecting' {     # progress ring with arrow head
      $g.DrawArc($pen, 19, 19, 26, 26, -60, 270)
      $tri = [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF(41, 14)), (New-Object System.Drawing.PointF(50, 24)), (New-Object System.Drawing.PointF(38, 26)))
      $g.FillPolygon($wb, $tri)
    }
    default {          # open lock (disconnected / error)
      $g.DrawArc($pen, 24, 13, 16, 18, 180, 150)
      $g.DrawLine($pen, 24, 22, 24, 29)
      $g.FillRectangle($wb, 20, 30, 24, 19)
      $g.FillEllipse((New-Object System.Drawing.SolidBrush($c.Edge)), 29.5, 35, 5, 5)
    }
  }
  if ($state -eq 'error') {   # red badge, bottom right
    $g.FillEllipse($wb, 33, 33, 30, 30)
    $g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(220, 38, 38))), 36, 36, 24, 24)
    $g.FillRectangle($wb, 46.5, 40, 3.5, 11); $g.FillEllipse($wb, 46, 53, 4.5, 4.5)
  }
  $g.Dispose()
  return $bmp
}

function ConvertTo-DibBytes([System.Drawing.Bitmap]$bmp) {
  $w = $bmp.Width; $h = $bmp.Height
  $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
  $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $stride = $data.Stride
  $raw = New-Object byte[] ($stride * $h)
  [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $raw, 0, $raw.Length)
  $bmp.UnlockBits($data)
  $ms = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($ms)
  $bw.Write([int]40); $bw.Write([int]$w); $bw.Write([int]($h * 2)); $bw.Write([int16]1); $bw.Write([int16]32)
  $bw.Write([int]0); $bw.Write([int]($w * 4 * $h)); $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0)
  for ($y = $h - 1; $y -ge 0; $y--) { $bw.Write($raw, $y * $stride, $w * 4) }   # bottom-up BGRA
  $maskStride = [int]([Math]::Ceiling($w / 32.0) * 4)
  $bw.Write((New-Object byte[] ($maskStride * $h)))                              # AND mask (alpha channel is used)
  $bw.Flush(); return ,([byte[]]$ms.ToArray())
}

function Write-IcoFile([string]$path, [string]$state) {
  $frames = @()
  foreach ($px in $script:Sizes) {
    $bmp = New-StateBitmap $state $px
    if ($px -ge 64) { $ms = New-Object System.IO.MemoryStream; $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $bytes = $ms.ToArray() }
    else { $bytes = [byte[]](ConvertTo-DibBytes $bmp) }
    $frames += [pscustomobject]@{ Px = $px; Bytes = $bytes }
    $bmp.Dispose()
  }
  $fs = [System.IO.File]::Create($path)
  $bw = New-Object System.IO.BinaryWriter($fs)
  $bw.Write([int16]0); $bw.Write([int16]1); $bw.Write([int16]$frames.Count)
  $offset = 6 + 16 * $frames.Count
  foreach ($f in $frames) {
    $dim = if ($f.Px -ge 256) { 0 } else { $f.Px }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([int16]1); $bw.Write([int16]32); $bw.Write([int]$f.Bytes.Length); $bw.Write([int]$offset)
    $offset += $f.Bytes.Length
  }
  foreach ($f in $frames) { $bw.Write([byte[]]$f.Bytes, 0, $f.Bytes.Length) }
  $bw.Close(); $fs.Close()
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
foreach ($state in 'connected', 'connecting', 'disconnected', 'error') {
  $p = Join-Path $OutDir "ocsg-$state.ico"
  Write-IcoFile $p $state
  Write-Host ("{0}  ({1:N0} bytes)" -f $p, (Get-Item $p).Length)
}

if ($Preview) {   # contact sheet: each state at 16/32/64/256 on light and dark backgrounds
  $sheet = New-Object System.Drawing.Bitmap(1240, 700)
  $g = [System.Drawing.Graphics]::FromImage($sheet); $g.InterpolationMode = 'NearestNeighbor'
  $y = 0
  foreach ($bg in @([System.Drawing.Color]::White, [System.Drawing.Color]::FromArgb(32, 32, 32))) {
    $g.FillRectangle((New-Object System.Drawing.SolidBrush($bg)), 0, $y, 1240, 350)
    $x = 10
    foreach ($state in 'connected', 'connecting', 'disconnected', 'error') {
      $b256 = New-StateBitmap $state 256   # Icon.ToBitmap() cannot decode PNG frames, so draw the large preview directly
      $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($b256, $x, $y + 10, 200, 200)
      $g.InterpolationMode = 'NearestNeighbor'
      $xx = $x
      foreach ($px in 16, 24, 32, 48) {
        $i2 = New-Object System.Drawing.Icon((Join-Path $OutDir "ocsg-$state.ico"), $px, $px)
        $g.DrawImage($i2.ToBitmap(), $xx, $y + 230, $px * 2, $px * 2); $xx += $px * 2 + 6
      }
      $x += 305
    }
    $y += 350
  }
  $g.Dispose(); $sheet.Save($Preview, [System.Drawing.Imaging.ImageFormat]::Png)
  Write-Host "Preview: $Preview"
}
