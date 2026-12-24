# Builds WindowsHelperPro.exe (launcher) and WindowsHelperPro-Setup.exe (single-file installer).
# Uses the C# compiler that ships with Windows (.NET Framework 4), so nothing needs installing.
#   powershell -NoProfile -ExecutionPolicy Bypass -File installer\build.ps1
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$app = Split-Path $here -Parent
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '.NET Framework 4 C# compiler (csc.exe) was not found.' }

# ---- icon: teal rounded tile with a white tick, drawn here so there is no binary asset to keep ----
Add-Type -AssemblyName System.Drawing
function New-IconBitmap([int]$Size) {
    $bmp = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([System.Drawing.Color]::Transparent)
    $s = [single]$Size
    $r = $s * 0.22; $d = $r * 2; $m = $s * 0.04; $w = $s - 2 * $m
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc($m, $m, $d, $d, 180, 90)
    $path.AddArc($m + $w - $d, $m, $d, $d, 270, 90)
    $path.AddArc($m + $w - $d, $m + $w - $d, $d, $d, 0, 90)
    $path.AddArc($m, $m + $w - $d, $d, $d, 90, 90)
    $path.CloseFigure()
    $fill = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 14, 143, 126))
    $g.FillPath($fill, $path)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), ($s * 0.11)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
    $pts = [System.Drawing.PointF[]]@(
        (New-Object System.Drawing.PointF(($s * 0.27), ($s * 0.53))),
        (New-Object System.Drawing.PointF(($s * 0.44), ($s * 0.69))),
        (New-Object System.Drawing.PointF(($s * 0.74), ($s * 0.34))))
    $g.DrawLines($pen, $pts)
    $g.Dispose(); $fill.Dispose(); $pen.Dispose(); $path.Dispose()
    $bmp
}

function Get-IconImageBytes([System.Drawing.Bitmap]$Bmp) {
    $ms = New-Object System.IO.MemoryStream
    if ($Bmp.Width -ge 256) {
        $Bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        return , $ms.ToArray()
    }
    # Classic 32-bit DIB with an (empty) AND mask for the small sizes.
    $w = $Bmp.Width; $h = $Bmp.Height
    $bw = New-Object System.IO.BinaryWriter $ms
    $bw.Write([int]40); $bw.Write([int]$w); $bw.Write([int]($h * 2)); $bw.Write([int16]1); $bw.Write([int16]32)
    $bw.Write([int]0); $bw.Write([int]($w * $h * 4)); $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0); $bw.Write([int]0)
    for ($y = $h - 1; $y -ge 0; $y--) {
        for ($x = 0; $x -lt $w; $x++) {
            $c = $Bmp.GetPixel($x, $y)
            $bw.Write([byte]$c.B); $bw.Write([byte]$c.G); $bw.Write([byte]$c.R); $bw.Write([byte]$c.A)
        }
    }
    $maskRow = [int]([math]::Ceiling($w / 32.0) * 4)
    $bw.Write((New-Object byte[] ($maskRow * $h)))
    $bw.Flush()
    return , $ms.ToArray()
}

$ico = Join-Path $here 'app.ico'
$sizes = 16, 24, 32, 48, 256
$images = foreach ($sz in $sizes) { $b = New-IconBitmap $sz; , (Get-IconImageBytes $b); $b.Dispose() }
$out = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter $out
$bw.Write([int16]0); $bw.Write([int16]1); $bw.Write([int16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = $sizes[$i]; if ($dim -ge 256) { $dim = 0 }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([int16]1); $bw.Write([int16]32); $bw.Write([int]$images[$i].Length); $bw.Write([int]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $bw.Write([byte[]]$img) }
$bw.Flush()
[System.IO.File]::WriteAllBytes($ico, $out.ToArray())
# The running window loads its icon from this copy next to the app files.
Copy-Item -LiteralPath $ico -Destination (Join-Path $app 'WindowsHelperPro.ico') -Force

# ---- compile ----
$launcher = Join-Path $app 'WindowsHelperPro.exe'
$setup = Join-Path $app 'WindowsHelperPro-Setup.exe'

& $csc /nologo /target:winexe /optimize+ "/win32icon:$ico" "/out:$launcher" /r:System.Windows.Forms.dll (Join-Path $here 'Launcher.cs')
if ($LASTEXITCODE -ne 0) { throw 'Launcher build failed.' }

& $csc /nologo /target:winexe /optimize+ "/win32icon:$ico" "/out:$setup" `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:Microsoft.CSharp.dll `
    "/resource:$launcher,WindowsHelperPro.exe" `
    "/resource:$(Join-Path $app 'WindowsHelperPro.ps1'),WindowsHelperPro.ps1" `
    "/resource:$(Join-Path $app 'Engine.psm1'),Engine.psm1" `
    "/resource:$(Join-Path $app 'Extras.psm1'),Extras.psm1" `
    "/resource:$(Join-Path $app 'WindowsHelperPro.ico'),WindowsHelperPro.ico" `
    "/resource:$(Join-Path $app 'LICENSE.txt'),LICENSE.txt" `
    "/resource:$(Join-Path $app 'NOTICE.txt'),NOTICE.txt" `
    (Join-Path $here 'Setup.cs')
if ($LASTEXITCODE -ne 0) { throw 'Setup build failed.' }

Get-Item $launcher, $setup | ForEach-Object { '{0}  {1:N0} bytes' -f $_.Name, $_.Length }
