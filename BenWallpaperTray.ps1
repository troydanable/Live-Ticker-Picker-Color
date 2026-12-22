# BenWallpaperTray.ps1 - stock price-coloured desktop wallpaper tray app (default BEN.AX, ticker changeable from the tray menu)
# v1.5: renamed Live Ticker Picker Color; added Check for Updates (UpdateUrl in state.json).
# v1.7: tray icon style selector (IconStyle in state.json: Cacti default, Face, Coin), decals morph with price t.
# v1.7.2: Update URL defaults to the permanent GitHub version.json (blank/missing saved UpdateUrl -> default).
# v1.7.1: Coin replaced by Sunset Cactus (Cacti default, Sunset Cactus, Face); saved Coin/unknown -> Cacti.
# v1.6: optional Faded image overlay wallpaper style (FadedOverlay in state.json, default off = solid colour).
# Polls the last traded price of the active ticker every 5 minutes from public Yahoo Finance data (no login).
# Colour: MinPrice (default $10.00) = full red #B81D24, MaxPrice (default $11.00) = full blue #1D4ED8,
# linear RGB blend red -> purple -> blue in between; clamped at max red below MinPrice and max blue above MaxPrice.

$ErrorActionPreference = 'Stop'

# ---- single instance ----
$createdNew = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'Local\BenWallpaperTray_Troy', [ref]$createdNew)
if (-not $createdNew) { exit }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

Add-Type -Namespace BenWp -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
[DllImport("user32.dll", SetLastError = true)]
public static extern bool DestroyIcon(IntPtr hIcon);
[DllImport("user32.dll")]
public static extern bool SetSysColors(int cElements, int[] lpaElements, int[] lpaRgbValues);
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
[DllImport("user32.dll", SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@

$script:Dir        = 'C:\Users\Troy\BenWallpaperTray'
$script:LogFile    = Join-Path $Dir 'status.log'
$script:StateFile  = Join-Path $Dir 'state.json'
$script:OrigFile   = Join-Path $Dir 'original_wallpaper.json'
$script:WallA      = Join-Path $Dir 'wallpaper_a.bmp'
$script:WallB      = Join-Path $Dir 'wallpaper_b.bmp'
$script:IntervalMs = 300000
$script:MinPrice = 10.00
$script:MaxPrice = 11.00
$script:Range2Enabled = $true
$script:Range2Min = 10.05
$script:Range2Max = 10.15
$script:MinColorHex = '#B81D24'
$script:MaxColorHex = '#1D4ED8'
$script:Range2ColorHex = '#EC4899'
$script:AppName    = 'Live Ticker Picker Color'
$script:AppVersion = '1.8.0'
$script:DefaultUpdateUrl = 'https://raw.githubusercontent.com/troydanable/Live-Ticker-Picker-Color/main/version.json'
$script:UpdateUrl  = $script:DefaultUpdateUrl
$script:FadedOverlay = $false
$script:IconStyle = 'Cacti'
$script:InverseTextColor = $false
$script:MarketHoursOnly = $true   # v1.8.0: pause 5-min polls while the picked market is closed
$script:MarketPaused = $false

if (-not (Test-Path $Dir)) { New-Item -ItemType Directory -Path $Dir | Out-Null }

$script:Enabled       = $true
$script:Ticker        = 'BEN.AX'
$script:DefaultTicker = 'BEN.AX'
$script:LastPrice     = $null
$script:PrevPollPrice = $null
$script:LastColor     = $null
$script:LastHex       = $null
$script:UseWallA      = $true
$script:IconHandle    = [IntPtr]::Zero
$script:Original      = $null

function Write-Log([string]$msg) {
    try {
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $msg
        Add-Content -Path $script:LogFile -Value $line -Encoding UTF8
        $all = @(Get-Content -Path $script:LogFile)
        if ($all.Count -gt 2000) { $all[-1000..-1] | Set-Content -Path $script:LogFile -Encoding UTF8 }
    } catch {}
}

# ---------- colour mapping ----------
function ConvertFrom-Hsl([double]$h, [double]$s, [double]$l) {
    $h = (($h % 360) + 360) % 360
    $c = (1 - [Math]::Abs(2 * $l - 1)) * $s
    $hp = $h / 60.0
    $x = $c * (1 - [Math]::Abs(($hp % 2) - 1))
    if     ($hp -lt 1) { $r = $c; $g = $x; $b = 0 }
    elseif ($hp -lt 2) { $r = $x; $g = $c; $b = 0 }
    elseif ($hp -lt 3) { $r = 0; $g = $c; $b = $x }
    elseif ($hp -lt 4) { $r = 0; $g = $x; $b = $c }
    elseif ($hp -lt 5) { $r = $x; $g = 0; $b = $c }
    else               { $r = $c; $g = 0; $b = $x }
    $m = $l - $c / 2
    return [System.Drawing.Color]::FromArgb([int][Math]::Round(($r + $m) * 255), [int][Math]::Round(($g + $m) * 255), [int][Math]::Round(($b + $m) * 255))
}

function Get-PriceColor([double]$price) {
    # Proportional linear RGB blend: t = clamp((price - MinPrice) / (MaxPrice - MinPrice), 0, 1)
    # t = 0 -> full red #B81D24, t = 1 -> full blue #1D4ED8. Clamped at full red below MinPrice, full blue above MaxPrice.
    $t = ($price - $script:MinPrice) / ($script:MaxPrice - $script:MinPrice)
    $t = [Math]::Max(0.0, [Math]::Min(1.0, $t))
    $c0 = ConvertFrom-Hex $script:MinColorHex ([System.Drawing.Color]::FromArgb(0xB8, 0x1D, 0x24))
    $c1 = ConvertFrom-Hex $script:MaxColorHex ([System.Drawing.Color]::FromArgb(0x1D, 0x4E, 0xD8))
    $r = [int][Math]::Round($c0.R * (1 - $t) + $c1.R * $t, [MidpointRounding]::AwayFromZero)
    $g = [int][Math]::Round($c0.G * (1 - $t) + $c1.G * $t, [MidpointRounding]::AwayFromZero)
    $b = [int][Math]::Round($c0.B * (1 - $t) + $c1.B * $t, [MidpointRounding]::AwayFromZero)
    if (Test-InHighlightRange $price) { return (ConvertFrom-Hex $script:Range2ColorHex ([System.Drawing.Color]::FromArgb(0xEC, 0x48, 0x99))) }
    return [System.Drawing.Color]::FromArgb($r, $g, $b)
}

function Test-InHighlightRange([double]$price) {
    return ($script:Range2Enabled -and ($price -ge $script:Range2Min) -and ($price -le $script:Range2Max))
}

function ConvertFrom-Hex([string]$hex, [System.Drawing.Color]$fallback) {
    try {
        $h = ([string]$hex).Trim().TrimStart('#')
        if ($h -match '^[0-9A-Fa-f]{6}$') {
            return [System.Drawing.Color]::FromArgb([Convert]::ToInt32($h.Substring(0, 2), 16), [Convert]::ToInt32($h.Substring(2, 2), 16), [Convert]::ToInt32($h.Substring(4, 2), 16))
        }
    } catch {}
    return $fallback
}

function Test-Hex([string]$hex) {
    return (([string]$hex).Trim().TrimStart('#') -match '^[0-9A-Fa-f]{6}$')
}

function Get-Hex([System.Drawing.Color]$c) { return ('#{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B) }

function Get-ColorName([double]$price) {
    if (Test-InHighlightRange $price) { return ('bright pink highlight (in ${0:0.00}-${1:0.00})' -f $script:Range2Min, $script:Range2Max) }
    $lo = '{0:0.00}' -f $script:MinPrice
    $hi = '{0:0.00}' -f $script:MaxPrice
    if ($price -le $script:MinPrice) { return ('max red (at/below $' + $lo + ')') }
    if ($price -ge $script:MaxPrice) { return ('max blue (at/above $' + $hi + ')') }
    $t = ($price - $script:MinPrice) / ($script:MaxPrice - $script:MinPrice)
    if ($t -lt 0.25) { return 'red-magenta' }
    if ($t -lt 0.50) { return 'purple' }
    if ($t -lt 0.75) { return 'violet' }
    return 'indigo'
}

function ConvertTo-Ticker([string]$raw) {
    $t = ''
    if ($raw) { $t = $raw.Trim().ToUpperInvariant() }
    $t = ($t -replace '\s', '')
    if ([string]::IsNullOrEmpty($t)) { return $script:DefaultTicker }
    if ($t -eq 'BEN') { return 'BEN.AX' }
    return $t
}

function Test-TickerFormat([string]$t) {
    return ($t -match '^[A-Z0-9\.\-\^=]{1,20}$')
}

function Get-YahooQuote([string]$symbol) {
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36'
    $enc = [Uri]::EscapeDataString($symbol)
    $errs = @()
    foreach ($host_ in 'query1', 'query2') {
        $u = "https://$host_.finance.yahoo.com/v8/finance/chart/$enc" + '?interval=5m&range=1d'
        try {
            $resp = Invoke-RestMethod -Uri $u -UserAgent $ua -TimeoutSec 20
            if (-not $resp.chart.result) { throw 'no data' }
            $meta = $resp.chart.result[0].meta
            if ($meta.symbol -and ($meta.symbol.ToUpperInvariant() -ne $symbol)) { throw "unexpected symbol $($meta.symbol)" }
            $p = [double]$meta.regularMarketPrice
            if ($p -le 0) { throw 'no regularMarketPrice' }
            $pc = $null
            if ($meta.chartPreviousClose) { $pc = [double]$meta.chartPreviousClose }
            elseif ($meta.previousClose) { $pc = [double]$meta.previousClose }
            $mt = $null
            if ($meta.regularMarketTime) { $mt = [DateTimeOffset]::FromUnixTimeSeconds([long]$meta.regularMarketTime).LocalDateTime }
            return @{ Symbol = $symbol; Price = $p; PrevClose = $pc; MarketTime = $mt; Currency = [string]$meta.currency; Source = $u }
        } catch { $errs += "$u : $($_.Exception.Message)" }
    }
    throw ($errs -join ' | ')
}

function Get-Quote {
    # Active ticker as-is first; a bare symbol without a dot that returns no data falls back to <SYMBOL>.AX
    $sym = $script:Ticker
    try {
        return Get-YahooQuote $sym
    } catch {
        $first = $_.Exception.Message
        if ($sym -notmatch '\.' -and $sym -notmatch '[\^=]') {
            $alt = "$sym.AX"
            try {
                $q = Get-YahooQuote $alt
                Write-Log "$sym returned no data; using $alt instead"
                return $q
            } catch { throw "$first | $alt : $($_.Exception.Message)" }
        }
        throw $first
    }
}

# ---------- wallpaper ----------
function Get-CurrentWallpaper {
    return [string](Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallPaper -ErrorAction SilentlyContinue).WallPaper
}

function Save-OriginalWallpaper {
    if (Test-Path $script:OrigFile) {
        $script:Original = Get-Content -Path $script:OrigFile -Raw | ConvertFrom-Json
        return
    }
    $cur = Get-CurrentWallpaper
    $style = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -ErrorAction SilentlyContinue).WallpaperStyle
    $tile  = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -ErrorAction SilentlyContinue).TileWallpaper
    if ($cur -and $cur.StartsWith($script:Dir, [StringComparison]::OrdinalIgnoreCase)) { $cur = '' }
    $script:Original = [pscustomobject]@{ Path = $cur; Style = [string]$style; Tile = [string]$tile; SavedAt = (Get-Date -Format 's') }
    $script:Original | ConvertTo-Json | Set-Content -Path $script:OrigFile -Encoding UTF8
    Write-Log "Saved original wallpaper: '$cur'"
}

function Get-OriginalWallpaperImagePath {
    $p = ''
    try { if ($script:Original -and $script:Original.Path) { $p = [string]$script:Original.Path } } catch {}
    if (-not $p) {
        try {
            if (Test-Path $script:OrigFile) {
                $o = Get-Content -Path $script:OrigFile -Raw | ConvertFrom-Json
                if ($o.Path) { $p = [string]$o.Path }
            }
        } catch {}
    }
    if (-not $p) { return '' }
    # never use one of the app's own generated wallpapers as the "original" image
    if ($p.StartsWith($script:Dir, [StringComparison]::OrdinalIgnoreCase)) { return '' }
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return '' }
    return $p
}

function Draw-CoverImage([System.Drawing.Graphics]$gfx, [string]$imgPath, [int]$w, [int]$h) {
    $fs = $null; $img = $null
    try {
        $fs = [System.IO.File]::Open($imgPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $img = [System.Drawing.Image]::FromStream($fs)
        $scale = [Math]::Max($w / [double]$img.Width, $h / [double]$img.Height)
        $dw = [int][Math]::Ceiling($img.Width * $scale)
        $dh = [int][Math]::Ceiling($img.Height * $scale)
        $dx = [int][Math]::Floor(($w - $dw) / 2.0)
        $dy = [int][Math]::Floor(($h - $dh) / 2.0)
        $gfx.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $gfx.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $dest = New-Object System.Drawing.Rectangle($dx, $dy, $dw, $dh)
        $gfx.DrawImage($img, $dest, 0, 0, $img.Width, $img.Height, [System.Drawing.GraphicsUnit]::Pixel)
        return $true
    } catch {
        Write-Log "Faded overlay: could not load original image '$imgPath': $($_.Exception.Message)"
        return $false
    } finally {
        if ($img) { $img.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Draw-FallbackDunes([System.Drawing.Graphics]$gfx, [int]$w, [int]$h) {
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $sky = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, [System.Drawing.Color]::FromArgb(255, 236, 214, 170), [System.Drawing.Color]::FromArgb(255, 214, 160, 104), [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $gfx.FillRectangle($sky, $rect)
    $sky.Dispose()
    $gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    # soft sun glow
    $glowPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    $glowPath.AddEllipse([int]($w * 0.55), [int](-$h * 0.25), [int]($w * 0.45), [int]($h * 0.7))
    $glow = New-Object System.Drawing.Drawing2D.PathGradientBrush($glowPath)
    $glow.CenterColor = [System.Drawing.Color]::FromArgb(150, 255, 246, 220)
    $glow.SurroundColors = [System.Drawing.Color[]]@([System.Drawing.Color]::FromArgb(0, 255, 246, 220))
    $gfx.FillPath($glow, $glowPath)
    $glow.Dispose(); $glowPath.Dispose()
    # layered dune ridges
    $layers = @(
        @{ Base = 0.42; Amp = 0.07; Freq = 1.3; Phase = 0.4; Color = [System.Drawing.Color]::FromArgb(255, 222, 176, 118) },
        @{ Base = 0.55; Amp = 0.08; Freq = 1.0; Phase = 2.1; Color = [System.Drawing.Color]::FromArgb(255, 204, 150, 92) },
        @{ Base = 0.68; Amp = 0.07; Freq = 1.6; Phase = 4.0; Color = [System.Drawing.Color]::FromArgb(255, 184, 126, 72) },
        @{ Base = 0.82; Amp = 0.06; Freq = 1.1; Phase = 5.3; Color = [System.Drawing.Color]::FromArgb(255, 160, 104, 58) }
    )
    foreach ($L in $layers) {
        $pts = New-Object System.Collections.Generic.List[System.Drawing.PointF]
        $steps = 64
        for ($i = 0; $i -le $steps; $i++) {
            $x = $w * $i / [double]$steps
            $t = $i / [double]$steps
            $y = $h * ($L.Base + $L.Amp * [Math]::Sin(2 * [Math]::PI * $L.Freq * $t + $L.Phase) + 0.025 * [Math]::Sin(2 * [Math]::PI * 3.1 * $t + $L.Phase * 2))
            $pts.Add((New-Object System.Drawing.PointF([single]$x, [single]$y)))
        }
        $pts.Add((New-Object System.Drawing.PointF([single]$w, [single]$h)))
        $pts.Add((New-Object System.Drawing.PointF([single]0, [single]$h)))
        $b = New-Object System.Drawing.SolidBrush($L.Color)
        $gfx.FillPolygon($b, $pts.ToArray())
        $b.Dispose()
    }
}

function Draw-PriceTint([System.Drawing.Graphics]$gfx, [System.Drawing.Color]$c, [int]$w, [int]$h) {
    # translucent vertical gradient in the price colour: ~55% alpha at the top to ~70% at the bottom
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $top = [System.Drawing.Color]::FromArgb(140, [Math]::Min(255, [int]($c.R * 1.10) + 3), [Math]::Min(255, [int]($c.G * 1.10) + 3), [Math]::Min(255, [int]($c.B * 1.10) + 3))
    $bot = [System.Drawing.Color]::FromArgb(178, [int]($c.R * 0.85), [int]($c.G * 0.85), [int]($c.B * 0.85))
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $top, $bot, [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
    $gfx.FillRectangle($brush, $rect)
    $brush.Dispose()
}

function New-WallpaperImage([System.Drawing.Color]$c, [string]$path) {
    $w = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
    $h = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Height
    if ($w -lt 640) { $w = 1920 }
    if ($h -lt 480) { $h = 1080 }
    $top = [System.Drawing.Color]::FromArgb([Math]::Min(255, [int]($c.R * 1.18) + 4), [Math]::Min(255, [int]($c.G * 1.18) + 4), [Math]::Min(255, [int]($c.B * 1.18) + 4))
    $bot = [System.Drawing.Color]::FromArgb([int]($c.R * 0.72), [int]($c.G * 0.72), [int]($c.B * 0.72))
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    if ($script:FadedOverlay) {
        $drawn = $false
        $origPath = Get-OriginalWallpaperImagePath
        if ($origPath) { $drawn = Draw-CoverImage $gfx $origPath $w $h }
        if (-not $drawn) { Draw-FallbackDunes $gfx $w $h }
        Draw-PriceTint $gfx $c $w $h
        $gfx.Dispose()
    } else {
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $top, $bot, [System.Drawing.Drawing2D.LinearGradientMode]::Vertical)
        $gfx.FillRectangle($brush, $rect)
        $brush.Dispose(); $gfx.Dispose()
    }
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Bmp)
    $bmp.Dispose()
}

function Set-Wallpaper([string]$path) {
    # 20 = SPI_SETDESKWALLPAPER, 3 = SPIF_UPDATEINIFILE | SPIF_SENDCHANGE
    $r = [BenWp.Native]::SystemParametersInfo(20, 0, $path, 3)
    return ($r -ne 0)
}

function Apply-PriceWallpaper([System.Drawing.Color]$c) {
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value '0'
    # alternate files so Windows never reads a cached copy of the same path
    if ($script:UseWallA) { $target = $script:WallA } else { $target = $script:WallB }
    $script:UseWallA = -not $script:UseWallA
    New-WallpaperImage $c $target
    $okWall = Set-Wallpaper $target
    [void](Apply-SystemColors $c)
    return $okWall
}

function Restore-OriginalWallpaper {
    $o = $script:Original
    if ($o) {
        if ($o.Style) { Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value $o.Style }
        if ($o.Tile)  { Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value $o.Tile }
        [void](Set-Wallpaper ([string]$o.Path))
        Write-Log "Restored original wallpaper: '$($o.Path)'"
    }
    Restore-SystemColors
}

# ---------- tray visuals ----------
# ---------- Windows desktop background + Start/taskbar accent colour ----------
$script:RegColors   = 'HKCU:\Control Panel\Colors'
$script:RegPersonal = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$script:RegDwm      = 'HKCU:\SOFTWARE\Microsoft\Windows\DWM'
$script:RegAccent   = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Accent'
$script:ColorBackup = Join-Path $Dir 'original_colors_backup.json'

function Read-RegEntry([string]$path, [string]$name) {
    try {
        if (Test-Path $path) {
            $k = Get-Item -Path $path
            if ($k.GetValueNames() -contains $name) {
                $kind = $k.GetValueKind($name).ToString()
                $v = $k.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if ($v -is [byte[]]) { $v = [Convert]::ToBase64String($v) }
                elseif ($kind -eq 'DWord') { $v = [uint32]([int64]$v -band 0xFFFFFFFFL) }
                return [pscustomobject]@{ Exists = $true; Kind = $kind; Value = $v }
            }
        }
    } catch {}
    return [pscustomobject]@{ Exists = $false; Kind = $null; Value = $null }
}

function Write-RegEntry([string]$path, [string]$name, $entry) {
    if (-not $entry -or -not $entry.Exists) {
        if (Test-Path $path) { Remove-ItemProperty -Path $path -Name $name -ErrorAction SilentlyContinue }
        return
    }
    if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    switch ($entry.Kind) {
        'DWord'  {
            $u = [uint32]$entry.Value
            $signed = [BitConverter]::ToInt32([BitConverter]::GetBytes($u), 0)
            Set-ItemProperty -Path $path -Name $name -Value $signed -Type DWord
        }
        'Binary' { Set-ItemProperty -Path $path -Name $name -Value ([Convert]::FromBase64String([string]$entry.Value)) -Type Binary }
        default  { Set-ItemProperty -Path $path -Name $name -Value ([string]$entry.Value) -Type String }
    }
}

function Set-Dword([string]$path, [string]$name, [uint32]$u) {
    if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    $signed = [BitConverter]::ToInt32([BitConverter]::GetBytes($u), 0)
    Set-ItemProperty -Path $path -Name $name -Value $signed -Type DWord
}

function Save-OriginalColors {
    $o = $script:Original
    if ($o -and ($o.PSObject.Properties.Name -contains 'Colors') -and $o.Colors) { return }
    $colors = [ordered]@{
        Background           = Read-RegEntry $script:RegColors 'Background'
        ColorPrevalence      = Read-RegEntry $script:RegPersonal 'ColorPrevalence'
        SystemUsesLightTheme = Read-RegEntry $script:RegPersonal 'SystemUsesLightTheme'
        DwmAccentColor       = Read-RegEntry $script:RegDwm 'AccentColor'
        ColorizationColor    = Read-RegEntry $script:RegDwm 'ColorizationColor'
        ColorizationAfterglow = Read-RegEntry $script:RegDwm 'ColorizationAfterglow'
        DwmColorPrevalence   = Read-RegEntry $script:RegDwm 'ColorPrevalence'
        AccentColorMenu      = Read-RegEntry $script:RegAccent 'AccentColorMenu'
        StartColorMenu       = Read-RegEntry $script:RegAccent 'StartColorMenu'
        AccentPalette        = Read-RegEntry $script:RegAccent 'AccentPalette'
        SavedAt              = (Get-Date -Format 's')
    }
    if (-not (Test-Path $script:ColorBackup)) { $colors | ConvertTo-Json -Depth 5 | Set-Content -Path $script:ColorBackup -Encoding UTF8 }
    if (-not $o) { $o = [pscustomobject]@{} }
    $o | Add-Member -NotePropertyName Colors -NotePropertyValue ([pscustomobject]$colors) -Force
    $script:Original = $o
    $o | ConvertTo-Json -Depth 5 | Set-Content -Path $script:OrigFile -Encoding UTF8
    Write-Log 'Saved original desktop background colour and Start/taskbar accent settings'
}

function Send-ColorBroadcast {
    $r = [UIntPtr]::Zero
    [void][BenWp.Native]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$r)
    [void][BenWp.Native]::SendMessageTimeout([IntPtr]0xffff, 0x0320, [UIntPtr]::Zero, [IntPtr]::Zero, 2, 2000, [ref]$r)
}

function Apply-SystemColors([System.Drawing.Color]$c) {
    try {
        # Desktop solid background colour
        $rgb = [int]$c.R -bor ([int]$c.G -shl 8) -bor ([int]$c.B -shl 16)
        [void][BenWp.Native]::SetSysColors(1, [int[]]@(1), [int[]]@($rgb))
        Set-ItemProperty -Path $script:RegColors -Name Background -Value ('{0} {1} {2}' -f $c.R, $c.G, $c.B) -Type String

        # Accent on Start & taskbar
        Set-Dword $script:RegPersonal 'ColorPrevalence' 1
        Set-Dword $script:RegPersonal 'SystemUsesLightTheme' 0
        $abgr = [uint32](0xFF000000 -bor ([uint32]$c.B -shl 16) -bor ([uint32]$c.G -shl 8) -bor [uint32]$c.R)
        $argb = [uint32](0xC4000000 -bor ([uint32]$c.R -shl 16) -bor ([uint32]$c.G -shl 8) -bor [uint32]$c.B)
        Set-Dword $script:RegDwm 'AccentColor' $abgr
        Set-Dword $script:RegDwm 'ColorizationColor' $argb
        Set-Dword $script:RegDwm 'ColorizationAfterglow' $argb
        Set-Dword $script:RegDwm 'ColorPrevalence' 1
        Set-Dword $script:RegAccent 'AccentColorMenu' $abgr
        Set-Dword $script:RegAccent 'StartColorMenu' $abgr

        # 8 shades, light -> dark, RGBA
        $factors = @(1.6, 1.4, 1.2, 1.0, 0.85, 0.7, 0.55, 0.4)
        $pal = New-Object byte[] 32
        for ($i = 0; $i -lt 8; $i++) {
            $f = $factors[$i]
            if ($f -gt 1) {
                $rr = $c.R + (255 - $c.R) * ($f - 1) / 0.6
                $gg = $c.G + (255 - $c.G) * ($f - 1) / 0.6
                $bb = $c.B + (255 - $c.B) * ($f - 1) / 0.6
            } else {
                $rr = $c.R * $f; $gg = $c.G * $f; $bb = $c.B * $f
            }
            $pal[$i * 4]     = [byte][Math]::Min(255, [Math]::Round($rr))
            $pal[$i * 4 + 1] = [byte][Math]::Min(255, [Math]::Round($gg))
            $pal[$i * 4 + 2] = [byte][Math]::Min(255, [Math]::Round($bb))
            $pal[$i * 4 + 3] = 0
        }
        if (-not (Test-Path $script:RegAccent)) { New-Item -Path $script:RegAccent -Force | Out-Null }
        Set-ItemProperty -Path $script:RegAccent -Name AccentPalette -Value $pal -Type Binary

        Send-ColorBroadcast
        return $true
    } catch {
        Write-Log "Accent/background colour update failed: $($_.Exception.Message)"
        return $false
    }
}

function Restore-SystemColors {
    $o = $script:Original
    if (-not $o -or -not ($o.PSObject.Properties.Name -contains 'Colors') -or -not $o.Colors) { return }
    try {
        $cs = $o.Colors
        # desktop background colour
        Write-RegEntry $script:RegColors 'Background' $cs.Background
        $bg = '0 0 0'
        if ($cs.Background.Exists) { $bg = [string]$cs.Background.Value }
        $parts = $bg -split '\s+' | Where-Object { $_ -ne '' }
        if ($parts.Count -ge 3) {
            $rgb = [int]$parts[0] -bor ([int]$parts[1] -shl 8) -bor ([int]$parts[2] -shl 16)
            [void][BenWp.Native]::SetSysColors(1, [int[]]@(1), [int[]]@($rgb))
        }
        Write-RegEntry $script:RegPersonal 'ColorPrevalence' $cs.ColorPrevalence
        Write-RegEntry $script:RegPersonal 'SystemUsesLightTheme' $cs.SystemUsesLightTheme
        Write-RegEntry $script:RegDwm 'AccentColor' $cs.DwmAccentColor
        Write-RegEntry $script:RegDwm 'ColorizationColor' $cs.ColorizationColor
        Write-RegEntry $script:RegDwm 'ColorizationAfterglow' $cs.ColorizationAfterglow
        Write-RegEntry $script:RegDwm 'ColorPrevalence' $cs.DwmColorPrevalence
        Write-RegEntry $script:RegAccent 'AccentColorMenu' $cs.AccentColorMenu
        Write-RegEntry $script:RegAccent 'StartColorMenu' $cs.StartColorMenu
        Write-RegEntry $script:RegAccent 'AccentPalette' $cs.AccentPalette
        Send-ColorBroadcast
        Write-Log "Restored original desktop background colour and Start/taskbar accent settings"
    } catch {
        Write-Log "Restoring original colours failed: $($_.Exception.Message)"
    }
}

# ---------- tray icon decals (v1.7) ----------
function Get-IconT {
    if ($null -eq $script:LastPrice) { return 0.5 }
    $span = $script:MaxPrice - $script:MinPrice
    if ($span -le 0) { return 0.5 }
    $t = ([double]$script:LastPrice - $script:MinPrice) / $span
    return [Math]::Max(0.0, [Math]::Min(1.0, $t))
}

function Get-RelativeLuminance([System.Drawing.Color]$c) {
    $lin = @()
    foreach ($v in @($c.R, $c.G, $c.B)) {
        $x = [double]$v / 255.0
        if ($x -le 0.04045) { $lin += $x / 12.92 } else { $lin += [Math]::Pow(($x + 0.055) / 1.055, 2.4) }
    }
    return 0.2126 * $lin[0] + 0.7152 * $lin[1] + 0.0722 * $lin[2]
}

# v1.7.7 inverse (complementary) colour (255-R, 255-G, 255-B); if |lum(inv) - lum(bg)| < 0.25 (near mid-grey),
# push brighter when the background is dark/mid, or darker when it is very bright.
function Get-InverseColor([System.Drawing.Color]$bg) {
    $r = 255 - $bg.R; $g = 255 - $bg.G; $b = 255 - $bg.B
    $inv = [System.Drawing.Color]::FromArgb(255, $r, $g, $b)
    $lb = Get-RelativeLuminance $bg
    if ([Math]::Abs((Get-RelativeLuminance $inv) - $lb) -ge 0.25) { return $inv }
    $brighten = $lb -lt 0.6
    for ($step = 1; $step -le 20; $step++) {
        $f = $step / 20.0
        if ($brighten) {
            $nr = [int][Math]::Round($r + (255 - $r) * $f); $ng = [int][Math]::Round($g + (255 - $g) * $f); $nb = [int][Math]::Round($b + (255 - $b) * $f)
        } else {
            $nr = [int][Math]::Round($r * (1 - $f)); $ng = [int][Math]::Round($g * (1 - $f)); $nb = [int][Math]::Round($b * (1 - $f))
        }
        $cand = [System.Drawing.Color]::FromArgb(255, $nr, $ng, $nb)
        if ([Math]::Abs((Get-RelativeLuminance $cand) - $lb) -ge 0.25) { return $cand }
    }
    if ($brighten) { return [System.Drawing.Color]::White } else { return [System.Drawing.Color]::Black }
}

function ConvertTo-IconStyle([string]$s) {
    if ($s) {
        foreach ($v in 'Cacti', 'Sunset Cactus', 'Face') { if ($s.Trim() -eq $v) { return $v } }
        foreach ($v in 'Cacti', 'Sunset Cactus', 'Face') { if ($s.Trim().ToLowerInvariant() -eq $v.ToLowerInvariant()) { return $v } }
    }
    return 'Cacti'
}

function New-RoundPen([System.Drawing.Color]$ink, [single]$w) {
    $p = New-Object System.Drawing.Pen($ink, $w)
    $p.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $p.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $p.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    return $p
}

function Draw-CactusDecal([System.Drawing.Graphics]$g, [System.Drawing.Brush]$ink, [double]$t) {
    # minimalist saguaro silhouette: compact at t=0, taller with raised arms + tiny blossom at t=1
    $top  = 11.5 - 5.0 * $t
    $bw   = 5.6 + 0.6 * $t
    $bot  = 26.5
    $body = New-Object System.Drawing.Drawing2D.GraphicsPath
    $body.AddArc([single](16 - $bw / 2), [single]$top, [single]$bw, [single]$bw, 180, 180)
    $body.AddLine([single](16 + $bw / 2), [single]($top + $bw / 2), [single](16 + $bw / 2), [single]($bot - 1.5))
    $body.AddArc([single](16 - $bw / 2), [single]($bot - 3), [single]$bw, 3.0, 0, 180)
    $body.CloseFigure()
    $g.FillPath($ink, $body)
    $body.Dispose()

    $aw = 3.0
    # left arm
    $ly  = 18.5 - 4.0 * $t          # height where the arm turns upward
    $lt  = $ly - (2.0 + 4.5 * $t)   # top of the raised arm
    $lox = 8.6
    $la = New-Object System.Drawing.Drawing2D.GraphicsPath
    $la.AddLine([single]14.0, [single]($ly + $aw), [single]($lox + $aw / 2 + 0.6), [single]($ly + $aw))
    $la.AddArc([single]$lox, [single]$ly, [single]$aw, [single]$aw, 90, 90)
    $la.AddLine([single]$lox, [single]($ly + $aw / 2), [single]$lox, [single]($lt + $aw / 2))
    $la.AddArc([single]$lox, [single]$lt, [single]$aw, [single]$aw, 180, 180)
    $la.AddLine([single]($lox + $aw), [single]($lt + $aw / 2), [single]($lox + $aw), [single]($ly - 0.2))
    $la.AddArc([single]($lox + $aw), [single]($ly - $aw), [single]$aw, [single]$aw, 90, -90)
    $la.AddLine([single]($lox + 2 * $aw), [single]$ly, [single]14.0, [single]$ly)
    $la.CloseFigure()
    $g.FillPath($ink, $la)
    $la.Dispose()

    # right arm (slightly higher, classic saguaro asymmetry)
    $ry  = 16.5 - 3.5 * $t
    $rt  = $ry - (1.5 + 4.0 * $t)
    $rox = 23.4 - $aw
    $ra = New-Object System.Drawing.Drawing2D.GraphicsPath
    $ra.AddLine([single]18.0, [single]$ry, [single]($rox - $aw), [single]$ry)
    $ra.AddArc([single]($rox - $aw), [single]($ry - $aw), [single]$aw, [single]$aw, 180, -90)
    $ra.AddLine([single]$rox, [single]($ry - 0.2), [single]$rox, [single]($rt + $aw / 2))
    $ra.AddArc([single]$rox, [single]$rt, [single]$aw, [single]$aw, 180, 180)
    $ra.AddLine([single]($rox + $aw), [single]($rt + $aw / 2), [single]($rox + $aw), [single]($ry + $aw / 2))
    $ra.AddArc([single]$rox, [single]$ry, [single]$aw, [single]$aw, 0, 90)
    $ra.AddLine([single]($rox + $aw / 2), [single]($ry + $aw), [single]18.0, [single]($ry + $aw))
    $ra.CloseFigure()
    $g.FillPath($ink, $ra)
    $ra.Dispose()

    if ($t -gt 0.6) {
        $a = [int](255 * [Math]::Min(1.0, ($t - 0.6) / 0.3))
        $fb = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb($a, 255, 214, 236))
        $g.FillEllipse($fb, [single]14.6, [single]($top - 2.6), 2.8, 2.8)
        $fb.Dispose()
    }
}

function Draw-FaceDecal([System.Drawing.Graphics]$g, [System.Drawing.Color]$ink, [System.Drawing.Color]$fill, [double]$t) {
    # softened v1.7.1 face: soft rounded dot eyes, subtle brows (gentle playful tilt at t=0 -> smooth confident arch at t=1),
    # one smooth mouth stroke (subtle mischievous half-smirk at t=0 -> soft understated grin at t=1)
    $b = New-Object System.Drawing.SolidBrush($ink)
    # eyes: clean rounded dots, easing very slightly smaller as t rises
    $d = 3.0 - 0.4 * $t
    $g.FillEllipse($b, [single](10.6 - $d / 2), [single](14.6 - $d / 2), [single]$d, [single]$d)
    $g.FillEllipse($b, [single](21.4 - $d / 2), [single](14.6 - $d / 2), [single]$d, [single]$d)
    $b.Dispose()

    # brows: thin soft strokes
    $bp = New-RoundPen $ink 1.4
    # left brow: outer end slightly raised (playful tilt) at t=0, level with a soft arch at t=1
    $g.DrawBezier($bp, 7.6, [single](10.0 + 0.6 * $t), 10.4, [single](10.4 - 1.4 * $t), 12.0, [single](10.9 - 1.7 * $t), 13.6, [single](11.6 - 1.2 * $t))
    # right brow: slightly lower at t=0, matching soft arch at t=1
    $g.DrawBezier($bp, 18.4, [single](11.8 - 1.4 * $t), 20.0, [single](11.3 - 2.1 * $t), 21.6, [single](10.8 - 1.8 * $t), 24.4, [single](11.2 - 0.6 * $t))
    $bp.Dispose()

    # mouth: single smooth stroke; right corner lifts for the half-smirk, both corners lift gently for the soft grin
    $mp = New-RoundPen $ink 1.8
    $lx = 11.4 - 0.6 * $t
    $ly = 21.9 - 1.7 * $t
    $rx = 20.6 + 1.0 * $t
    $ry = 19.4 - 0.4 * $t
    $c1y = 22.1 + 1.3 * $t
    $c2y = 21.9 + 1.5 * $t
    $g.DrawBezier($mp, [single]$lx, [single]$ly, [single](13.8 - 0.3 * $t), [single]$c1y, [single](18.0 + 0.3 * $t), [single]$c2y, [single]$rx, [single]$ry)
    $mp.Dispose()
}

function Draw-SunsetCactusDecal([System.Drawing.Graphics]$g, [System.Drawing.Color]$ink, [System.Drawing.Brush]$inkBrush, [double]$t) {
    # minimalist saguaro silhouette in front of a soft glowing sun disc and a subtle horizon line;
    # as t rises the sun rises slightly and the cactus grows taller
    $state = $g.Save()
    $clip = New-Object System.Drawing.Drawing2D.GraphicsPath
    $clip.AddEllipse(3.0, 3.0, 26.0, 26.0)
    $g.SetClip($clip)
    # v1.7.6: sun nudged slightly further to the upper-right, away from the cactus silhouette
    $cx = 21.2
    $cy = 15.4 - 4.2 * $t
    # soft glow
    $gp = New-Object System.Drawing.Drawing2D.GraphicsPath
    $gp.AddEllipse([single]($cx - 9.0), [single]($cy - 9.0), 18.0, 18.0)
    $glow = New-Object System.Drawing.Drawing2D.PathGradientBrush($gp)
    $glow.CenterColor = [System.Drawing.Color]::FromArgb(150, 255, 226, 150)
    $glow.SurroundColors = [System.Drawing.Color[]]@([System.Drawing.Color]::FromArgb(0, 255, 226, 150))
    $g.FillPath($glow, $gp)
    $glow.Dispose(); $gp.Dispose()
    # sun disc
    $sun = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(235, 255, 214, 120))
    $g.FillEllipse($sun, [single]($cx - 5.4), [single]($cy - 5.4), 10.8, 10.8)
    $sun.Dispose()
    # subtle horizon line
    $hz = New-RoundPen ([System.Drawing.Color]::FromArgb(120, $ink.R, $ink.G, $ink.B)) 1.2
    $g.DrawLine($hz, 4.0, 23.6, 28.0, 23.6)
    $hz.Dispose()
    $g.Restore($state)
    $clip.Dispose()

    # cactus in front: compact at t=0, taller at t=1, base sitting on the horizon
    $top = 13.0 - 5.0 * $t
    $bw  = 4.8 + 0.4 * $t
    $bx  = 13.6
    $bot = 25.6
    $body = New-Object System.Drawing.Drawing2D.GraphicsPath
    $body.AddArc([single]($bx - $bw / 2), [single]$top, [single]$bw, [single]$bw, 180, 180)
    $body.AddLine([single]($bx + $bw / 2), [single]($top + $bw / 2), [single]($bx + $bw / 2), [single]($bot - 1.2))
    $body.AddArc([single]($bx - $bw / 2), [single]($bot - 2.4), [single]$bw, 2.4, 0, 180)
    $body.CloseFigure()
    $g.FillPath($inkBrush, $body)
    $body.Dispose()

    $aw = 2.6
    # left arm
    $ly = 19.0 - 2.6 * $t
    $lt = $ly - (1.8 + 3.6 * $t)
    $lox = 7.4
    $la = New-Object System.Drawing.Drawing2D.GraphicsPath
    $la.AddLine([single]($bx - 1.0), [single]($ly + $aw), [single]($lox + $aw / 2 + 0.5), [single]($ly + $aw))
    $la.AddArc([single]$lox, [single]$ly, [single]$aw, [single]$aw, 90, 90)
    $la.AddLine([single]$lox, [single]($ly + $aw / 2), [single]$lox, [single]($lt + $aw / 2))
    $la.AddArc([single]$lox, [single]$lt, [single]$aw, [single]$aw, 180, 180)
    $la.AddLine([single]($lox + $aw), [single]($lt + $aw / 2), [single]($lox + $aw), [single]($ly - 0.2))
    $la.AddArc([single]($lox + $aw), [single]($ly - $aw), [single]$aw, [single]$aw, 90, -90)
    $la.AddLine([single]($lox + 2 * $aw), [single]$ly, [single]($bx - 1.0), [single]$ly)
    $la.CloseFigure()
    $g.FillPath($inkBrush, $la)
    $la.Dispose()

    # right arm (slightly higher)
    $ry = 17.6 - 2.4 * $t
    $rt = $ry - (1.4 + 3.2 * $t)
    $rox = 19.8
    $ra = New-Object System.Drawing.Drawing2D.GraphicsPath
    $ra.AddLine([single]($bx + 1.0), [single]$ry, [single]($rox - $aw), [single]$ry)
    $ra.AddArc([single]($rox - $aw), [single]($ry - $aw), [single]$aw, [single]$aw, 180, -90)
    $ra.AddLine([single]$rox, [single]($ry - 0.2), [single]$rox, [single]($rt + $aw / 2))
    $ra.AddArc([single]$rox, [single]$rt, [single]$aw, [single]$aw, 180, 180)
    $ra.AddLine([single]($rox + $aw), [single]($rt + $aw / 2), [single]($rox + $aw), [single]($ry + $aw / 2))
    $ra.AddArc([single]$rox, [single]$ry, [single]$aw, [single]$aw, 0, 90)
    $ra.AddLine([single]($rox + $aw / 2), [single]($ry + $aw), [single]($bx + 1.0), [single]($ry + $aw))
    $ra.CloseFigure()
    $g.FillPath($inkBrush, $ra)
    $ra.Dispose()
}

function New-TrayBitmap([System.Drawing.Color]$c, [bool]$grey, [double]$t, [string]$style) {
    $bmp = New-Object System.Drawing.Bitmap(32, 32)
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gfx.Clear([System.Drawing.Color]::Transparent)
    if ($grey) { $fill = [System.Drawing.Color]::FromArgb(140, 140, 140) }
    else { $fill = [System.Drawing.Color]::FromArgb([Math]::Min(255, [int]($c.R * 1.9) + 30), [Math]::Min(255, [int]($c.G * 1.9) + 30), [Math]::Min(255, [int]($c.B * 1.9) + 30)) }
    $b = New-Object System.Drawing.SolidBrush($fill)
    $gfx.FillEllipse($b, 2, 2, 28, 28)
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(230, 230, 230), 2)
    $gfx.DrawEllipse($pen, 2, 2, 28, 28)
    $b.Dispose(); $pen.Dispose()
    $lum = 0.299 * $fill.R + 0.587 * $fill.G + 0.114 * $fill.B
    if ($lum -gt 125) { $ink = [System.Drawing.Color]::FromArgb(255, 28, 22, 26) } else { $ink = [System.Drawing.Color]::FromArgb(255, 245, 245, 245) }
    # v1.7.7: Inverse text color -> tray icon decal uses the inverse of the icon's price-coloured fill
    if ($script:InverseTextColor -and -not $grey) { $ink = Get-InverseColor $fill }
    $ib = New-Object System.Drawing.SolidBrush($ink)
    switch (ConvertTo-IconStyle $style) {
        'Face' { Draw-FaceDecal $gfx $ink $fill $t }
        'Sunset Cactus' { Draw-SunsetCactusDecal $gfx $ink $ib $t }
        default { Draw-CactusDecal $gfx $ib $t }
    }
    $ib.Dispose()
    $gfx.Dispose()
    return $bmp
}

function Set-TrayIcon([System.Drawing.Color]$c, [bool]$grey) {
    $bmp = New-TrayBitmap $c $grey (Get-IconT) $script:IconStyle
    $h = $bmp.GetHicon()
    $ico = [System.Drawing.Icon]::FromHandle($h)
    $script:Notify.Icon = $ico.Clone()
    $ico.Dispose(); $bmp.Dispose()
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][BenWp.Native]::DestroyIcon($script:IconHandle) }
    $script:IconHandle = $h
}

function Get-DirectionText {
    if ($null -eq $script:LastPrice) { return '' }
    if ($null -eq $script:PrevPollPrice) { return 'first poll' }
    $d = $script:LastPrice - $script:PrevPollPrice
    if ($d -gt 0) { return ('up {0:+0.00;-0.00} vs prev poll' -f $d) }
    if ($d -lt 0) { return ('down {0:+0.00;-0.00} vs prev poll' -f $d) }
    return 'unchanged vs prev poll'
}

# ---------- v1.8.0 market hours ----------
function Get-MarketZoneTime([string]$iana, [string]$winId, [datetime]$utc) {
    # IANA id works on PowerShell 7 / .NET 6+; Windows PowerShell 5.1 falls back to the equivalent Windows zone id.
    $tz = $null
    try { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById($iana) } catch { $tz = $null }
    if ($null -eq $tz) { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById($winId) }
    return [System.TimeZoneInfo]::ConvertTimeFromUtc($utc, $tz)
}

function Test-MarketWindow([string]$iana, [string]$winId, [int]$openMin, [int]$closeMin, [datetime]$utc) {
    $t = Get-MarketZoneTime $iana $winId $utc
    if ($t.DayOfWeek -eq [DayOfWeek]::Saturday -or $t.DayOfWeek -eq [DayOfWeek]::Sunday) { return $false }
    $m = $t.Hour * 60 + $t.Minute
    return ($m -ge $openMin -and $m -lt $closeMin)
}

function Test-MarketOpen([string]$ticker, [datetime]$utc) {
    # Mon-Fri windows in the exchange's own time zone. Crypto (-USD, -AUD, -BTC, ...) and FX (=X) are 24/7;
    # unknown suffixes are treated as always open. Public holidays are not modelled.
    $t = ConvertTo-Ticker $ticker
    if ($t.EndsWith('=X')) { return $true }
    $dash = $t.LastIndexOf('-')
    if ($dash -gt 0 -and ($t.Length - $dash - 1) -ge 2) { return $true }   # crypto pair (BRK-B share classes have 1 letter)
    $dot = $t.LastIndexOf('.')
    $suffix = ''
    if ($dot -ge 0) { $suffix = $t.Substring($dot + 1) }
    switch ($suffix) {
        'AX' { return (Test-MarketWindow 'Australia/Sydney' 'AUS Eastern Standard Time' 595 975 $utc) }
        ''   { return (Test-MarketWindow 'America/New_York' 'Eastern Standard Time' 565 965 $utc) }
        'US' { return (Test-MarketWindow 'America/New_York' 'Eastern Standard Time' 565 965 $utc) }
        'NZ' { return (Test-MarketWindow 'Pacific/Auckland' 'New Zealand Standard Time' 595 1010 $utc) }
        'L'  { return (Test-MarketWindow 'Europe/London' 'GMT Standard Time' 475 995 $utc) }
        'TO' { return (Test-MarketWindow 'America/Toronto' 'Eastern Standard Time' 565 965 $utc) }
        'V'  { return (Test-MarketWindow 'America/Toronto' 'Eastern Standard Time' 565 965 $utc) }
        'HK' { return (Test-MarketWindow 'Asia/Hong_Kong' 'China Standard Time' 565 965 $utc) }
        'T'  { return (Test-MarketWindow 'Asia/Tokyo' 'Tokyo Standard Time' 535 930 $utc) }
        default { return $true }
    }
}

function Test-MarketPausedNow {
    if (-not $script:MarketHoursOnly) { return $false }
    try { return (-not (Test-MarketOpen $script:Ticker ([datetime]::UtcNow))) } catch { return $false }
}

function Invoke-ScheduledPoll {
    # 5-minute timer tick only: skip the network fetch and wallpaper redraw while the market is closed.
    if (Test-MarketPausedNow) {
        if (-not $script:MarketPaused) { Write-Log "$($script:Ticker) market closed - paused (5-min polls skipped until it reopens)" }
        $script:MarketPaused = $true
        Update-Tooltip
        return
    }
    if ($script:MarketPaused) { Write-Log "$($script:Ticker) market open - 5-min polls resumed" }
    Invoke-Poll '5-min poll'
}

function Update-Tooltip {
    if ($script:Enabled) { $state = 'On' } else { $state = 'Off' }
    if ($null -eq $script:LastPrice) { $t = "$($script:Ticker): no price yet ($state)" }
    else { $t = '{4} ${0:0.00} {1} | {2} ({3})' -f $script:LastPrice, $script:LastHex, (Get-DirectionText), $state, $script:Ticker }
    if ($script:MarketPaused -and $script:MarketHoursOnly) { $t = 'Market closed ' + [char]0x2014 + ' paused | ' + $t }
    if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }
    $script:Notify.Text = $t
}

function Save-State {
    [pscustomobject]@{ Enabled = $script:Enabled; Ticker = $script:Ticker; MinPrice = $script:MinPrice; MaxPrice = $script:MaxPrice; Range2Enabled = $script:Range2Enabled; Range2Min = $script:Range2Min; Range2Max = $script:Range2Max; MinColorHex = $script:MinColorHex; MaxColorHex = $script:MaxColorHex; Range2ColorHex = $script:Range2ColorHex; UpdateUrl = $script:UpdateUrl; FadedOverlay = [bool]$script:FadedOverlay; IconStyle = $script:IconStyle; InverseTextColor = [bool]$script:InverseTextColor; MarketHoursOnly = [bool]$script:MarketHoursOnly } | ConvertTo-Json | Set-Content -Path $script:StateFile -Encoding UTF8
}

function Update-SettingsMenu {
    if ($script:MenuSettings) {
        $script:MenuSettings.Text = 'Settings ({0} · ${1:0.##}-${2:0.##})...' -f $script:Ticker, $script:MinPrice, $script:MaxPrice
    }
}

function ConvertTo-Price([string]$text, [ref]$value) {
    $t = ''
    if ($text) { $t = $text.Trim().TrimStart('$').Trim() }
    $v = 0.0
    $styles = [Globalization.NumberStyles]::Float
    if ([double]::TryParse($t, $styles, [Globalization.CultureInfo]::InvariantCulture, [ref]$v) -or
        [double]::TryParse($t, $styles, [Globalization.CultureInfo]::CurrentCulture, [ref]$v)) {
        if ($v -gt 0) { $value.Value = [Math]::Round($v, 4); return $true }
    }
    return $false
}

function New-Swatch([string]$name, [int]$x, [int]$y, [string]$hex, [string]$fallback) {
    $b = New-Object System.Windows.Forms.Button
    $b.Name = $name
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size(44, 24)
    $b.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $b.FlatAppearance.BorderColor = [System.Drawing.Color]::DimGray
    $b.BackColor = ConvertFrom-Hex $hex ([System.Drawing.ColorTranslator]::FromHtml($fallback))
    $b.UseVisualStyleBackColor = $false
    $b.Tag = $null
    $b.TabStop = $false
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.AccessibleName = 'Pick colour'
    $b.Add_Click({
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.FullOpen = $true
        $cd.Color = $this.BackColor
        if ($cd.ShowDialog($this.FindForm()) -eq [System.Windows.Forms.DialogResult]::OK) { $this.BackColor = [System.Drawing.Color]::FromArgb(255, $cd.Color.R, $cd.Color.G, $cd.Color.B) }
        $cd.Dispose()
    })
    return $b
}

# ---------- updates (v1.5) ----------
function Show-AppMessage([string]$text, $owner, [string]$buttons = 'OK', [string]$icon = 'Information') {
    $b = [System.Windows.Forms.MessageBoxButtons]::$buttons
    $i = [System.Windows.Forms.MessageBoxIcon]::$icon
    if ($owner) { return [System.Windows.Forms.MessageBox]::Show($owner, $text, $script:AppName, $b, $i) }
    return [System.Windows.Forms.MessageBox]::Show($text, $script:AppName, $b, $i)
}

function ConvertTo-VersionSafe([string]$v) {
    if (-not $v) { return $null }
    $t = $v.Trim().TrimStart('v', 'V').Trim()
    if ($t -notmatch '^\d+(\.\d+){0,3}$') { return $null }
    while (($t.Split('.')).Count -lt 2) { $t += '.0' }
    try { return [version]$t } catch { return $null }
}

function Test-HttpsUrl([string]$u) {
    $uri = $null
    if ([Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$uri)) { return ($uri.Scheme -eq 'https') }
    return $false
}

function Get-UpdateText([string]$url) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $wc = New-Object System.Net.WebClient
    try {
        $wc.Encoding = [System.Text.Encoding]::UTF8
        $wc.Headers.Add('User-Agent', 'LiveTickerPickerColor/' + $script:AppVersion)
        $wc.Headers.Add('Cache-Control', 'no-cache')
        return [string]$wc.DownloadString($url)
    } finally { $wc.Dispose() }
}

function Save-UpdateFile([string]$url, [string]$path) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $wc = New-Object System.Net.WebClient
    try {
        $wc.Headers.Add('User-Agent', 'LiveTickerPickerColor/' + $script:AppVersion)
        $wc.DownloadFile($url, $path)
    } finally { $wc.Dispose() }
}

function Test-UpdateScript([string]$path, [ref]$reason) {
    if (-not (Test-Path $path) -or (Get-Item $path).Length -lt 200) { $reason.Value = 'the download is empty or too small'; return $false }
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errs)
    if (@($errs).Count -gt 0) {
        $reason.Value = ('syntax check failed ({0} error(s), first at line {1}: {2})' -f @($errs).Count, $errs[0].Extent.StartLineNumber, $errs[0].Message)
        return $false
    }
    $txt = [IO.File]::ReadAllText($path)
    if ($txt -notmatch 'BenWallpaperTray' -or $txt -notmatch 'NotifyIcon') { $reason.Value = 'the download does not look like a Live Ticker Picker Color script'; return $false }
    return $true
}

function Install-Update([string]$scriptUrl, $owner) {
    $target = Join-Path $script:Dir 'BenWallpaperTray.ps1'
    $tmp    = Join-Path $script:Dir 'BenWallpaperTray.update.ps1'
    $bak    = Join-Path $script:Dir 'BenWallpaperTray.ps1.bak'
    if (-not (Test-HttpsUrl $scriptUrl)) {
        [void](Show-AppMessage "Update not installed: the script link must be an https:// URL.`n$scriptUrl" $owner 'OK' 'Error'); return
    }
    try {
        if (Test-Path $tmp) { Remove-Item $tmp -Force }
        Save-UpdateFile $scriptUrl $tmp
    } catch {
        [void](Show-AppMessage "Update download failed:`n$($_.Exception.Message)" $owner 'OK' 'Error')
        Write-Log "Update download failed ($scriptUrl): $($_.Exception.Message)"
        return
    }
    $reason = ''
    if (-not (Test-UpdateScript $tmp ([ref]$reason))) {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        [void](Show-AppMessage "Update not installed: $reason.`nYour current version was not changed." $owner 'OK' 'Error')
        Write-Log "Update rejected: $reason"
        return
    }
    try {
        Copy-Item -Path $target -Destination $bak -Force
        Copy-Item -Path $tmp -Destination $target -Force
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
    } catch {
        $msg = $_.Exception.Message
        try { if ((Test-Path $bak) -and -not (Test-Path $target)) { Copy-Item $bak $target -Force } } catch {}
        [void](Show-AppMessage "Update install failed:`n$msg" $owner 'OK' 'Error')
        Write-Log "Update install failed: $msg"
        return
    }
    Write-Log "Update installed from $scriptUrl (previous script saved as BenWallpaperTray.ps1.bak). Restarting."
    # Relaunch after a short delay so this process has released the single-instance mutex first.
    $vbs = Join-Path $script:Dir 'Start-BenWallpaperTray.vbs'
    $relaunch = 'Start-Sleep -Seconds 3; Start-Process -FilePath wscript.exe -ArgumentList ''"' + $vbs + '"'''
    Start-Process -FilePath powershell.exe -WindowStyle Hidden -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-Command', $relaunch)
    if ($owner) { try { $owner.Close() } catch {} }
    try { $script:Timer.Stop() } catch {}
    $script:Notify.Visible = $false
    $script:Notify.Dispose()
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][BenWp.Native]::DestroyIcon($script:IconHandle) }
    try { $script:Mutex.ReleaseMutex() } catch {}
    [System.Windows.Forms.Application]::Exit()
}

function Invoke-UpdateCheck($owner) {
    $url = ''
    if (-not $script:UpdateUrl -or -not ([string]$script:UpdateUrl).Trim()) { $script:UpdateUrl = $script:DefaultUpdateUrl }
    if ($script:UpdateUrl) { $url = ([string]$script:UpdateUrl).Trim() }
    if (-not $url) {
        [void](Show-AppMessage 'Set an Update URL in Settings first (a version.json or .ps1 link).' $owner 'OK' 'Information')
        return
    }
    if (-not (Test-HttpsUrl $url)) {
        [void](Show-AppMessage "The Update URL must be an https:// link.`n$url" $owner 'OK' 'Warning')
        return
    }
    $prevCursor = [System.Windows.Forms.Cursor]::Current
    [System.Windows.Forms.Cursor]::Current = [System.Windows.Forms.Cursors]::WaitCursor
    try {
        $path = ([Uri]$url).AbsolutePath
        if ($path.EndsWith('.ps1', [StringComparison]::OrdinalIgnoreCase)) {
            $r = Show-AppMessage "Download, install, and restart $($script:AppName) from this .ps1 link?`n$url" $owner 'YesNo' 'Question'
            if ($r -eq [System.Windows.Forms.DialogResult]::Yes) { Install-Update $url $owner }
            return
        }
        try {
            $text = Get-UpdateText $url
        } catch {
            [void](Show-AppMessage "Could not check for updates:`n$($_.Exception.Message)" $owner 'OK' 'Error')
            Write-Log "Update check failed ($url): $($_.Exception.Message)"
            return
        }
        $remoteVer = $null; $scriptUrl = ''
        try {
            $j = ($text.TrimStart([char]0xFEFF)) | ConvertFrom-Json
            if ($j.PSObject.Properties.Name -contains 'windows' -and $j.windows) { $info = $j.windows } else { $info = $j }
            $remoteVer = ConvertTo-VersionSafe ([string]$info.version)
            $scriptUrl = ([string]$info.scriptUrl).Trim()
        } catch { $remoteVer = $null }
        if ($null -eq $remoteVer) {
            [void](Show-AppMessage 'Could not read the version info from the Update URL (expected a version.json with "version" and "scriptUrl").' $owner 'OK' 'Error')
            Write-Log "Update check: unreadable version info from $url"
            return
        }
        $cur = ConvertTo-VersionSafe $script:AppVersion
        if (-not ($remoteVer -gt $cur)) {
            [void](Show-AppMessage "You're up to date (v$($script:AppVersion))." $owner 'OK' 'Information')
            Write-Log "Update check: up to date (v$($script:AppVersion), remote v$remoteVer)"
            return
        }
        if (-not $scriptUrl) {
            [void](Show-AppMessage "Update available: v$remoteVer, but the version info has no scriptUrl." $owner 'OK' 'Warning')
            return
        }
        $r = Show-AppMessage "Update available: v$remoteVer. Download, install, and restart $($script:AppName)?" $owner 'YesNo' 'Question'
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) { Install-Update $scriptUrl $owner }
    } finally {
        [System.Windows.Forms.Cursor]::Current = $prevCursor
    }
}

function Show-SettingsDialog {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Live Ticker Picker Color - Settings'
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.TopMost = $true
    $form.ClientSize = New-Object System.Drawing.Size(426, 524)
    $form.ShowInTaskbar = $true

    $lblT = New-Object System.Windows.Forms.Label
    $lblT.Text = 'Stock Ticker'
    $lblT.AutoSize = $true
    $lblT.Location = New-Object System.Drawing.Point(14, 20)
    $form.Controls.Add($lblT)
    $lblSrc = New-Object System.Windows.Forms.Label
    $lblSrc.Text = '(yahoo finance)'
    $lblSrc.AutoSize = $true
    $lblSrc.Font = New-Object System.Drawing.Font($lblT.Font.FontFamily, 7.5)
    $lblSrc.ForeColor = [System.Drawing.SystemColors]::GrayText
    $lblSrc.Location = New-Object System.Drawing.Point(344, 21)
    $form.Controls.Add($lblSrc)
    $boxT = New-Object System.Windows.Forms.TextBox
    $boxT.Location = New-Object System.Drawing.Point(150, 16)
    $boxT.Size = New-Object System.Drawing.Size(190, 24)
    $boxT.CharacterCasing = [System.Windows.Forms.CharacterCasing]::Upper
    $boxT.Text = $script:Ticker
    $form.Controls.Add($boxT)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'e.g. BEN, BEN.AX, CBA.AX, AAPL, TSLA (blank = BEN.AX)'
    $hint.AutoSize = $true
    $hint.ForeColor = [System.Drawing.Color]::DimGray
    $hint.Location = New-Object System.Drawing.Point(14, 44)
    $form.Controls.Add($hint)

    $lblMin = New-Object System.Windows.Forms.Label
    $lblMin.Text = 'Min Price ($)  = red'
    $lblMin.AutoSize = $true
    $lblMin.Location = New-Object System.Drawing.Point(14, 78)
    $form.Controls.Add($lblMin)
    $boxMin = New-Object System.Windows.Forms.TextBox
    $boxMin.Location = New-Object System.Drawing.Point(150, 74)
    $boxMin.Size = New-Object System.Drawing.Size(190, 24)
    $boxMin.Text = '{0:0.00}' -f $script:MinPrice
    $form.Controls.Add($boxMin)

    $lblMax = New-Object System.Windows.Forms.Label
    $lblMax.Text = 'Max Price ($)  = blue'
    $lblMax.AutoSize = $true
    $lblMax.Location = New-Object System.Drawing.Point(14, 112)
    $form.Controls.Add($lblMax)
    $boxMax = New-Object System.Windows.Forms.TextBox
    $boxMax.Location = New-Object System.Drawing.Point(150, 108)
    $boxMax.Size = New-Object System.Drawing.Size(190, 24)
    $boxMax.Text = '{0:0.00}' -f $script:MaxPrice
    $form.Controls.Add($boxMax)
    $form.Controls.Add((New-Swatch 'swMin' 348 74 $script:MinColorHex '#B81D24'))
    $form.Controls.Add((New-Swatch 'swMax' 348 108 $script:MaxColorHex '#1D4ED8'))

    $chk2 = New-Object System.Windows.Forms.CheckBox
    $chk2.Name = 'chkRange2'
    $chk2.Text = 'Enable highlight range (bright pink)'
    $chk2.AutoSize = $true
    $chk2.Location = New-Object System.Drawing.Point(14, 146)
    $chk2.Checked = [bool]$script:Range2Enabled
    $form.Controls.Add($chk2)
    $form.Controls.Add((New-Swatch 'swRange2' 348 142 $script:Range2ColorHex '#EC4899'))
    if (-not $script:Range2Enabled) { $sw0 = $form.Controls['swRange2']; $sw0.Tag = $sw0.BackColor; $sw0.Enabled = $false; $sw0.BackColor = [System.Drawing.Color]::Gainsboro }

    $lblMin2 = New-Object System.Windows.Forms.Label
    $lblMin2.Text = 'Highlight Min ($)'
    $lblMin2.AutoSize = $true
    $lblMin2.Location = New-Object System.Drawing.Point(32, 178)
    $form.Controls.Add($lblMin2)
    $boxMin2 = New-Object System.Windows.Forms.TextBox
    $boxMin2.Name = 'txtMin2'
    $boxMin2.Location = New-Object System.Drawing.Point(150, 174)
    $boxMin2.Size = New-Object System.Drawing.Size(190, 24)
    $boxMin2.Text = '{0:0.00}' -f $script:Range2Min
    $boxMin2.Enabled = [bool]$script:Range2Enabled
    $form.Controls.Add($boxMin2)

    $lblMax2 = New-Object System.Windows.Forms.Label
    $lblMax2.Text = 'Highlight Max ($)'
    $lblMax2.AutoSize = $true
    $lblMax2.Location = New-Object System.Drawing.Point(32, 210)
    $form.Controls.Add($lblMax2)
    $boxMax2 = New-Object System.Windows.Forms.TextBox
    $boxMax2.Name = 'txtMax2'
    $boxMax2.Location = New-Object System.Drawing.Point(150, 206)
    $boxMax2.Size = New-Object System.Drawing.Size(190, 24)
    $boxMax2.Text = '{0:0.00}' -f $script:Range2Max
    $boxMax2.Enabled = [bool]$script:Range2Enabled
    $form.Controls.Add($boxMax2)

    $chk2.Add_CheckedChanged({
        $f = $this.FindForm()
        if ($f) {
            $f.Controls['txtMin2'].Enabled = $this.Checked
            $f.Controls['txtMax2'].Enabled = $this.Checked
            $sw = $f.Controls['swRange2']
            if ($this.Checked) { if ($sw.Tag) { $sw.BackColor = $sw.Tag }; $sw.Tag = $null; $sw.Enabled = $true }
            else { $sw.Tag = $sw.BackColor; $sw.Enabled = $false; $sw.BackColor = [System.Drawing.Color]::Gainsboro }
        }
    })

    $chkInv = New-Object System.Windows.Forms.CheckBox
    $chkInv.Name = 'chkInverseText'
    $chkInv.Text = 'Inverse text color'
    $chkInv.AutoSize = $true
    $chkInv.Location = New-Object System.Drawing.Point(14, 238)
    $chkInv.Checked = [bool]$script:InverseTextColor
    $form.Controls.Add($chkInv)
    $hintInv = New-Object System.Windows.Forms.Label
    $hintInv.Text = 'Tray icon decal uses the opposite of the price colour'
    $hintInv.AutoSize = $true
    $hintInv.ForeColor = [System.Drawing.Color]::DimGray
    $hintInv.Location = New-Object System.Drawing.Point(170, 240)
    $form.Controls.Add($hintInv)

    $chkFade = New-Object System.Windows.Forms.CheckBox
    $chkFade.Name = 'chkFaded'
    $chkFade.Text = 'Faded image overlay'
    $chkFade.AutoSize = $true
    $chkFade.Location = New-Object System.Drawing.Point(14, 266)
    $chkFade.Checked = [bool]$script:FadedOverlay
    $form.Controls.Add($chkFade)
    $hintFade = New-Object System.Windows.Forms.Label
    $hintFade.Text = 'Tint over original wallpaper instead of solid fill'
    $hintFade.AutoSize = $true
    $hintFade.ForeColor = [System.Drawing.Color]::DimGray
    $hintFade.Location = New-Object System.Drawing.Point(170, 268)
    $form.Controls.Add($hintFade)

    # v1.8.0 Market hours only (default ON)
    $chkMkt = New-Object System.Windows.Forms.CheckBox
    $chkMkt.Name = 'chkMarketHours'
    $chkMkt.Text = 'Market hours only'
    $chkMkt.AutoSize = $true
    $chkMkt.Location = New-Object System.Drawing.Point(14, 322)
    $chkMkt.Checked = [bool]$script:MarketHoursOnly
    $form.Controls.Add($chkMkt)
    $hintMkt = New-Object System.Windows.Forms.Label
    $hintMkt.Text = 'Pause 5-min updates while the market is closed'
    $hintMkt.AutoSize = $true
    $hintMkt.ForeColor = [System.Drawing.Color]::DimGray
    $hintMkt.Location = New-Object System.Drawing.Point(170, 324)
    $form.Controls.Add($hintMkt)

    $lblIcon = New-Object System.Windows.Forms.Label
    $lblIcon.Text = 'Icon Style'
    $lblIcon.AutoSize = $true
    $lblIcon.Location = New-Object System.Drawing.Point(14, 298)
    $form.Controls.Add($lblIcon)
    $cmbIcon = New-Object System.Windows.Forms.ComboBox
    $cmbIcon.Name = 'cmbIconStyle'
    $cmbIcon.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbIcon.Location = New-Object System.Drawing.Point(150, 294)
    $cmbIcon.Size = New-Object System.Drawing.Size(150, 24)
    [void]$cmbIcon.Items.Add('Cacti')
    [void]$cmbIcon.Items.Add('Sunset Cactus')
    [void]$cmbIcon.Items.Add('Face')
    $cmbIcon.SelectedItem = ConvertTo-IconStyle $script:IconStyle
    $form.Controls.Add($cmbIcon)
    $hintIcon = New-Object System.Windows.Forms.Label
    $hintIcon.Text = 'tray icon decal'
    $hintIcon.AutoSize = $true
    $hintIcon.ForeColor = [System.Drawing.Color]::DimGray
    $hintIcon.Location = New-Object System.Drawing.Point(306, 298)
    $form.Controls.Add($hintIcon)

    $err = New-Object System.Windows.Forms.Label
    $err.Text = ''
    $err.AutoSize = $true
    $err.ForeColor = [System.Drawing.Color]::Firebrick
    $lblUpd = New-Object System.Windows.Forms.Label
    $lblUpd.Text = 'Update URL'
    $lblUpd.AutoSize = $true
    $lblUpd.Location = New-Object System.Drawing.Point(14, 376)
    $form.Controls.Add($lblUpd)
    $boxUpd = New-Object System.Windows.Forms.TextBox
    $boxUpd.Name = 'txtUpdateUrl'
    $boxUpd.Location = New-Object System.Drawing.Point(150, 372)
    $boxUpd.Size = New-Object System.Drawing.Size(242, 24)
    $boxUpd.Text = [string]$script:UpdateUrl
    $form.Controls.Add($boxUpd)
    $hintUpd = New-Object System.Windows.Forms.Label
    $hintUpd.Text = 'version.json or .ps1 link (https)'
    $hintUpd.AutoSize = $true
    $hintUpd.ForeColor = [System.Drawing.Color]::DimGray
    $hintUpd.Location = New-Object System.Drawing.Point(150, 398)
    $form.Controls.Add($hintUpd)

    $btnUpd = New-Object System.Windows.Forms.Button
    $btnUpd.Text = 'Check for Updates'
    $btnUpd.Location = New-Object System.Drawing.Point(14, 420)
    $btnUpd.Size = New-Object System.Drawing.Size(130, 28)
    $form.Controls.Add($btnUpd)
    $lblVer = New-Object System.Windows.Forms.Label
    $lblVer.Text = 'v' + $script:AppVersion
    $lblVer.AutoSize = $true
    $lblVer.ForeColor = [System.Drawing.Color]::DimGray
    $lblVer.Location = New-Object System.Drawing.Point(150, 427)
    $form.Controls.Add($lblVer)
    $btnUpd.Add_Click({
        $f = $this.FindForm()
        if (-not $f.Controls['txtUpdateUrl'].Text.Trim()) { $f.Controls['txtUpdateUrl'].Text = $script:DefaultUpdateUrl }
        $u = $f.Controls['txtUpdateUrl'].Text.Trim()
        if ($u -ne [string]$script:UpdateUrl) { $script:UpdateUrl = $u; Save-State; Write-Log "Update URL saved: '$u'" }
        Invoke-UpdateCheck $f
    })

    $err.Location = New-Object System.Drawing.Point(14, 456)
    $form.Controls.Add($err)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Save'
    $ok.Location = New-Object System.Drawing.Point(246, 482)
    $ok.Size = New-Object System.Drawing.Size(75, 28)
    $form.Controls.Add($ok)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancel.Location = New-Object System.Drawing.Point(331, 482)
    $cancel.Size = New-Object System.Drawing.Size(75, 28)
    $form.Controls.Add($cancel)

    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    $form.Add_Shown({ $form.Activate(); $boxT.SelectAll(); [void]$boxT.Focus() })

    $boxT.Name = 'txtTicker'; $boxMin.Name = 'txtMin'; $boxMax.Name = 'txtMax'; $err.Name = 'lblErr'

    # Validate only; the values are read and applied AFTER ShowDialog returns, in the main script scope.
    $ok.Add_Click({
        $f = $this.FindForm()
        $e = $f.Controls['lblErr']
        $tk = ConvertTo-Ticker $f.Controls['txtTicker'].Text
        if (-not (Test-TickerFormat $tk)) { $e.Text = 'Ticker contains invalid characters.'; return }
        [double]$mn = 0; [double]$mx = 0
        if (-not (ConvertTo-Price $f.Controls['txtMin'].Text ([ref]$mn))) { $e.Text = 'Min Price must be a number above 0.'; return }
        if (-not (ConvertTo-Price $f.Controls['txtMax'].Text ([ref]$mx))) { $e.Text = 'Max Price must be a number above 0.'; return }
        if (-not ($mx -gt $mn)) { $e.Text = 'Max Price must be greater than Min Price.'; return }
        if ($f.Controls['chkRange2'].Checked) {
            [double]$mn2 = 0; [double]$mx2 = 0
            if (-not (ConvertTo-Price $f.Controls['txtMin2'].Text ([ref]$mn2))) { $e.Text = 'Highlight Min must be a number above 0.'; return }
            if (-not (ConvertTo-Price $f.Controls['txtMax2'].Text ([ref]$mx2))) { $e.Text = 'Highlight Max must be a number above 0.'; return }
            if (-not ($mx2 -ge $mn2)) { $e.Text = 'Highlight Max must be greater than or equal to Highlight Min.'; return }
        }
        $f.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $f.Close()
    })

    $result = $form.ShowDialog()
    $inTicker = $form.Controls['txtTicker'].Text
    $inMin = $form.Controls['txtMin'].Text
    $inMax = $form.Controls['txtMax'].Text
    $inR2 = [bool]$form.Controls['chkRange2'].Checked
    $inMin2 = $form.Controls['txtMin2'].Text
    $inMax2 = $form.Controls['txtMax2'].Text
    $inUpd = $form.Controls['txtUpdateUrl'].Text.Trim()
    $inFade = [bool]$form.Controls['chkFaded'].Checked
    $inInv = [bool]$form.Controls['chkInverseText'].Checked
    $inMkt = [bool]$form.Controls['chkMarketHours'].Checked
    $inIcon = ConvertTo-IconStyle ([string]$form.Controls['cmbIconStyle'].SelectedItem)
    $inMinColor = Get-Hex $form.Controls['swMin'].BackColor
    $inMaxColor = Get-Hex $form.Controls['swMax'].BackColor
    $sw2 = $form.Controls['swRange2']
    if ((-not $sw2.Enabled) -and $sw2.Tag) { $inR2Color = Get-Hex $sw2.Tag } else { $inR2Color = Get-Hex $sw2.BackColor }
    $form.Dispose()

    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        $tk = ConvertTo-Ticker $inTicker
        [double]$mn = 0; [double]$mx = 0
        if ((Test-TickerFormat $tk) -and (ConvertTo-Price $inMin ([ref]$mn)) -and (ConvertTo-Price $inMax ([ref]$mx)) -and ($mx -gt $mn)) {
            $oldTicker = $script:Ticker
            $script:Ticker = $tk
            $script:MinPrice = $mn
            $script:MaxPrice = $mx
            $r2ok = $true
            [double]$mn2 = 0; [double]$mx2 = 0
            if ($inR2) {
                $r2ok = (ConvertTo-Price $inMin2 ([ref]$mn2)) -and (ConvertTo-Price $inMax2 ([ref]$mx2)) -and ($mx2 -ge $mn2)
            } else {
                # keep the stored highlight values; update them if the (disabled) fields still hold valid numbers
                if ((ConvertTo-Price $inMin2 ([ref]$mn2)) -and (ConvertTo-Price $inMax2 ([ref]$mx2)) -and ($mx2 -ge $mn2)) { $script:Range2Min = $mn2; $script:Range2Max = $mx2 }
            }
            if ($r2ok) {
                if ($inR2) { $script:Range2Min = $mn2; $script:Range2Max = $mx2 }
                $script:Range2Enabled = $inR2
            }
            $script:MinColorHex = $inMinColor
            $script:MaxColorHex = $inMaxColor
            $script:Range2ColorHex = $inR2Color
            if (-not $inUpd) { $inUpd = $script:DefaultUpdateUrl }
            $script:UpdateUrl = $inUpd
            $script:FadedOverlay = $inFade
            $script:InverseTextColor = $inInv
            $script:MarketHoursOnly = $inMkt
            if (-not $inMkt) { $script:MarketPaused = $false }
            $script:IconStyle = $inIcon
            if ($oldTicker -ne $tk) { $script:LastPrice = $null; $script:PrevPollPrice = $null }
            Save-State
            Update-SettingsMenu
            $r2txt = 'highlight range off'
            if ($script:Range2Enabled) { $r2txt = 'highlight range on ${0:0.00}-${1:0.00} (bright pink)' -f $script:Range2Min, $script:Range2Max }
            if (-not $r2ok) { $r2txt = "highlight range NOT changed (invalid highlight min/max '$inMin2'/'$inMax2')" }
            Write-Log (('Settings saved: ticker {0} -> {1}, range ${2:0.00}-${3:0.00}, ' -f $oldTicker, $tk, $mn, $mx) + $r2txt + (' | colours min {0}, max {1}, highlight {2}' -f $script:MinColorHex, $script:MaxColorHex, $script:Range2ColorHex))
            Invoke-Poll 'settings saved'
        } else {
            Write-Log "Settings not applied (invalid input): ticker '$inTicker', min '$inMin', max '$inMax'"
        }
    }
}

function Invoke-Poll([string]$reason) {
    $script:MarketPaused = $false
    try {
        $q = Get-Quote
    } catch {
        Write-Log "Poll failed ($reason): $($_.Exception.Message)"
        if ($script:Enabled) { $st = 'On' } else { $st = 'Off' }
        $script:Notify.Text = "$($script:Ticker): quote fetch failed ($st)"
        return
    }
    $price = [Math]::Round([double]$q.Price, 3)
    $script:PrevPollPrice = $script:LastPrice
    $script:LastPrice = $price
    $color = Get-PriceColor $price
    $script:LastColor = $color
    $hex = Get-Hex $color
    $script:LastHex = $hex
    $highlight = Test-InHighlightRange $price

    if ($null -ne $script:PrevPollPrice) {
        $dir = '{0:+0.000;-0.000;0.000} vs prev poll {1:0.00}' -f ($price - $script:PrevPollPrice), $script:PrevPollPrice
    } elseif ($null -ne $q.PrevClose) {
        $dir = '{0:+0.000;-0.000;0.000} vs prev close {1:0.00} (first poll)' -f ($price - $q.PrevClose), $q.PrevClose
    } else { $dir = 'first poll' }

    $pct = [Math]::Max(0.0, [Math]::Min(1.0, ($price - $script:MinPrice) / ($script:MaxPrice - $script:MinPrice))) * 100
    $pos = '{0:0}% of the way from ${1:0.00} (red) to ${2:0.00} (blue)' -f $pct, $script:MinPrice, $script:MaxPrice
    $mt = ''
    if ($q.MarketTime) { $mt = ', last trade ' + $q.MarketTime.ToString('yyyy-MM-dd HH:mm') }

    if ($script:Enabled) {
        $ok = Apply-PriceWallpaper $color
        if ($ok) { $applied = "wallpaper applied $hex" } else { $applied = "wallpaper apply FAILED $hex" }
        if ($script:FadedOverlay) { $applied += ' (faded image overlay)' }
        if ($highlight) { $applied += ' + desktop background + Start/taskbar accent' }
        Set-TrayIcon $color $false
    } else {
        $applied = "wallpaper not changed (Off), mapped colour $hex"
        Set-TrayIcon $color $true
    }
    Update-Tooltip
    $src = 'Yahoo'
    $shownTicker = $script:Ticker
    if ($q.Symbol -and $q.Symbol -ne $script:Ticker) { $shownTicker = "$($script:Ticker) -> $($q.Symbol)" }
    if ($q.Source -like '*google*') { $src = 'Google' }
    if ($highlight) { $applied = 'BRIGHT PINK HIGHLIGHT RANGE TRIGGERED | ' + $applied }
    Write-Log ('{8} last {0:0.00} ({1}) | {2} | {3} | {4} [{5}, {6}{7}]' -f $price, $dir, (Get-ColorName $price), $pos, $applied, $reason, $src, $mt, $shownTicker)
}

function Set-Enabled([bool]$on) {
    $script:Enabled = $on
    $script:MenuEnabled.Checked = $on
    Save-State
    if ($on) {
        Write-Log 'Toggled On'
        Invoke-Poll 'toggle on'
    } else {
        Restore-OriginalWallpaper
        if ($script:LastColor) { Set-TrayIcon $script:LastColor $true } else { Set-TrayIcon ([System.Drawing.Color]::Gray) $true }
        Update-Tooltip
        Write-Log 'Toggled Off'
    }
}

# ---------- UI ----------
try {
    if (Test-Path $script:StateFile) {
        $s = Get-Content -Path $script:StateFile -Raw | ConvertFrom-Json
        if ($null -ne $s.Enabled) { $script:Enabled = [bool]$s.Enabled }
        if ($s.Ticker) { $script:Ticker = ConvertTo-Ticker ([string]$s.Ticker) }
        if (-not (Test-TickerFormat $script:Ticker)) { $script:Ticker = $script:DefaultTicker }
        if ($null -ne $s.MinPrice -and $null -ne $s.MaxPrice) {
            $mn = [double]$s.MinPrice; $mx = [double]$s.MaxPrice
            if ($mn -gt 0 -and $mx -gt $mn) { $script:MinPrice = $mn; $script:MaxPrice = $mx }
        }
        if ($null -ne $s.Range2Min -and $null -ne $s.Range2Max) {
            $mn2 = [double]$s.Range2Min; $mx2 = [double]$s.Range2Max
            if ($mn2 -gt 0 -and $mx2 -ge $mn2) { $script:Range2Min = $mn2; $script:Range2Max = $mx2 }
        }
        if ($s.PSObject.Properties.Name -contains 'Range2Enabled' -and $null -ne $s.Range2Enabled) { $script:Range2Enabled = [bool]$s.Range2Enabled } else { $script:Range2Enabled = $true }
        if ($s.MinColorHex -and (Test-Hex $s.MinColorHex)) { $script:MinColorHex = Get-Hex (ConvertFrom-Hex $s.MinColorHex ([System.Drawing.Color]::Black)) }
        if ($s.MaxColorHex -and (Test-Hex $s.MaxColorHex)) { $script:MaxColorHex = Get-Hex (ConvertFrom-Hex $s.MaxColorHex ([System.Drawing.Color]::Black)) }
        if ($s.Range2ColorHex -and (Test-Hex $s.Range2ColorHex)) { $script:Range2ColorHex = Get-Hex (ConvertFrom-Hex $s.Range2ColorHex ([System.Drawing.Color]::Black)) }
        if ($s.PSObject.Properties.Name -contains 'UpdateUrl' -and $null -ne $s.UpdateUrl) { $script:UpdateUrl = ([string]$s.UpdateUrl).Trim() }
        if (-not $script:UpdateUrl) { $script:UpdateUrl = $script:DefaultUpdateUrl }
        if ($s.PSObject.Properties.Name -contains 'FadedOverlay' -and $null -ne $s.FadedOverlay) { $script:FadedOverlay = [bool]$s.FadedOverlay } else { $script:FadedOverlay = $false }
        if ($s.PSObject.Properties.Name -contains 'IconStyle' -and $s.IconStyle) { $script:IconStyle = ConvertTo-IconStyle ([string]$s.IconStyle) } else { $script:IconStyle = 'Cacti' }
        if ($s.PSObject.Properties.Name -contains 'InverseTextColor' -and $null -ne $s.InverseTextColor) { $script:InverseTextColor = [bool]$s.InverseTextColor } else { $script:InverseTextColor = $false }
        if ($s.PSObject.Properties.Name -contains 'MarketHoursOnly' -and $null -ne $s.MarketHoursOnly) { $script:MarketHoursOnly = [bool]$s.MarketHoursOnly } else { $script:MarketHoursOnly = $true }
    }
} catch {}

Save-OriginalWallpaper
Save-OriginalColors
Write-Log ("Started. Enabled=$($script:Enabled) Ticker=$($script:Ticker) Range=" + ('${0:0.00}-${1:0.00}' -f $script:MinPrice, $script:MaxPrice))

$script:Notify = New-Object System.Windows.Forms.NotifyIcon
$script:Notify.Text = 'Live Ticker Picker Color: starting...'
Set-TrayIcon ([System.Drawing.Color]::Gray) $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$script:MenuEnabled = New-Object System.Windows.Forms.ToolStripMenuItem('Enabled (Toggle On/Off)')
$script:MenuEnabled.Checked = $script:Enabled
$script:MenuSettings = New-Object System.Windows.Forms.ToolStripMenuItem('')
Update-SettingsMenu
$menuRefresh = New-Object System.Windows.Forms.ToolStripMenuItem('Refresh Now')
$menuFolder  = New-Object System.Windows.Forms.ToolStripMenuItem('Open Folder')
$menuUpdate  = New-Object System.Windows.Forms.ToolStripMenuItem('Check for Updates')
$menuExit    = New-Object System.Windows.Forms.ToolStripMenuItem('Exit')
[void]$menu.Items.Add($script:MenuEnabled)
[void]$menu.Items.Add($script:MenuSettings)
[void]$menu.Items.Add($menuRefresh)
[void]$menu.Items.Add($menuFolder)
[void]$menu.Items.Add($menuUpdate)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($menuExit)
$script:Notify.ContextMenuStrip = $menu

$script:MenuEnabled.Add_Click({ Set-Enabled (-not $script:Enabled) })
$script:MenuSettings.Add_Click({ Show-SettingsDialog })
$menuRefresh.Add_Click({ Invoke-Poll 'refresh now' })
$menuUpdate.Add_Click({ Invoke-UpdateCheck $null })
$menuFolder.Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $script:Dir + '"') })
$menuExit.Add_Click({
    Write-Log 'Exit requested'
    $script:Timer.Stop()
    $script:Notify.Visible = $false
    $script:Notify.Dispose()
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][BenWp.Native]::DestroyIcon($script:IconHandle) }
    [System.Windows.Forms.Application]::Exit()
})

$script:Timer = New-Object System.Windows.Forms.Timer
$script:Timer.Interval = $script:IntervalMs
$script:Timer.Add_Tick({ Invoke-ScheduledPoll })

$script:Notify.Visible = $true
if ($script:Enabled) { Invoke-Poll 'launch' } else { Invoke-Poll 'launch (off)' }
$script:Timer.Start()

try {
    [System.Windows.Forms.Application]::Run()
} finally {
    $script:Notify.Visible = $false
    $script:Notify.Dispose()
    Write-Log 'Stopped'
    try { $script:Mutex.ReleaseMutex() } catch {}
}
