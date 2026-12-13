<#
.SYNOPSIS
    Argus in the Windows notification area: runs run.ps1 hidden, with a tray icon, a menu and a
    window that shows the addresses and status.

.DESCRIPTION
    .\tray.ps1 (or a shortcut made by -Shortcut) puts the eye in the notification area and nothing
    else on screen - no console window. Left-click it for the window: the addresses to open (this
    computer, Tailscale, LAN), whether the server is up, whether a password is set, and the latest
    output. Right-click for the menu. Closing or minimising the window hides it; Quit stops Argus.
    Starting it a second time opens the window of the one already running.

    run.ps1 does the actual work and is unchanged, so every start builds first. If an Argus started
    some other way (a plain run.ps1 in a console) is already on the port, the tray shows that one
    instead of starting a second, and Quit leaves it running.

    Output goes to %LOCALAPPDATA%\Argus\tray\run.log (the previous start's in run.prev.log).

    Stopping never touches the terminal host, or apps opened from Argus: both are children of the
    server as far as Windows is concerned, and both are meant to outlive it.

.PARAMETER Port
    Passed on to run.ps1. Default 5227.

.PARAMETER SkipBuild
    Passed on to run.ps1.

.PARAMETER Show
    Open the window right away.

.PARAMETER Shortcut
    Make Start menu and desktop shortcuts with the options given here, then exit.

.PARAMETER Startup
    With -Shortcut: also start Argus when you sign in to Windows (a shortcut in the Startup folder).
    Argus has to run in your desktop session, so this is a sign-in shortcut and not a service.

.PARAMETER AtSignIn
    Used by the Startup shortcut. Holds the start until the network and Tailscale have addresses, at
    most 90 seconds: the server picks its addresses once, when it starts.

.PARAMETER Detached
    Internal: this copy already runs without a console window.

.PARAMETER Snapshot
    For checking the layout: draw the window into this PNG and exit, without starting anything.

.EXAMPLE
    .\tray.ps1
.EXAMPLE
    .\tray.ps1 -Shortcut -Startup

.NOTES
    There is no -Password: a shortcut would keep it in plain text. Set the user environment variable
    Argus__Password instead - the server reads it as Argus:Password - then quit and start the tray.
#>
[CmdletBinding()]
param(
    [int]$Port = 5227,
    [switch]$SkipBuild,
    [switch]$Show,
    [switch]$Shortcut,
    [switch]$Startup,
    [switch]$AtSignIn,
    [switch]$Detached,
    [string]$Snapshot
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$runScript = Join-Path $root 'run.ps1'
$icoPath = Join-Path $root 'assets\argus.ico'
$pwshCommand = Get-Command pwsh -ErrorAction SilentlyContinue
$hostExe = if ($pwshCommand) { $pwshCommand.Source } else { (Get-Command powershell).Source }
$conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'

function Quote([string]$s) { if ($s -match '[\s"]') { '"' + ($s -replace '"', '\"') + '"' } else { $s } }

$runArgs = @('-Port', "$Port")
if ($SkipBuild) { $runArgs += '-SkipBuild' }

# conhost --headless gives this copy, and everything it starts, a console with no window - even
# where Windows Terminal is the default terminal.
$trayLaunch = @('--headless', (Quote $hostExe), '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA',
    '-File', (Quote $PSCommandPath), '-Detached') + $runArgs

# ---------------------------------------------------------------- shortcuts

if ($Startup -and -not $Shortcut) { throw '-Startup goes with -Shortcut: .\tray.ps1 -Shortcut -Startup' }

if ($Shortcut) {
    $shell = New-Object -ComObject WScript.Shell
    $targets = @(
        @{ Dir = [Environment]::GetFolderPath('Programs'); Extra = @() }
        @{ Dir = [Environment]::GetFolderPath('Desktop'); Extra = @() }
    )
    if ($Startup) { $targets += @{ Dir = [Environment]::GetFolderPath('Startup'); Extra = @('-AtSignIn') } }
    foreach ($t in $targets) {
        $file = Join-Path $t.Dir 'Argus.lnk'
        $lnk = $shell.CreateShortcut($file)
        $lnk.TargetPath = $conhost
        $lnk.Arguments = (($trayLaunch + $t.Extra) -join ' ')
        $lnk.WorkingDirectory = $root
        $lnk.IconLocation = "$icoPath,0"
        $lnk.Description = 'Argus in the notification area'
        $lnk.Save()
        Write-Host "Shortcut: $file"
    }
    if (-not $Startup) { Write-Host 'Add -Startup to also start it when you sign in to Windows.' }
    exit 0
}

# ------------------------------------- started from a console: go on without

if (-not $Detached -and -not $Snapshot) {
    if ($Show) { $trayLaunch += '-Show' }
    if ($AtSignIn) { $trayLaunch += '-AtSignIn' }
    Start-Process -FilePath $conhost -ArgumentList ($trayLaunch -join ' ') -WorkingDirectory $root
    Write-Host 'Argus is starting in the notification area (click its icon for the addresses).'
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.Net.Http
try { [void][System.Windows.Forms.Application]::SetHighDpiMode([System.Windows.Forms.HighDpiMode]::PerMonitorV2) } catch { }
[System.Windows.Forms.Application]::EnableVisualStyles()

# One tray per port: a second start opens the first one's window.
$mutex = $null
$showSignal = $null
if (-not $Snapshot) {
    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($true, "Local\argus-tray-$Port", [ref]$createdNew)
    $showSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, "Local\argus-tray-show-$Port")
    if (-not $createdNew) { [void]$showSignal.Set(); exit 0 }
}

$dataDir = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Argus'
$logDir = Join-Path $dataDir 'tray'
$logName = if ($Port -eq 5227) { 'run' } else { "run-$Port" }
$logFile = Join-Path $logDir "$logName.log"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$base = "http://127.0.0.1:$Port"

# ------------------------------------------------------------- look and icons

function C([string]$hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }
# The web app's tokens (src\Argus.Web\src\styles.scss).
$col = @{ bg = C '#0b0e14'; panel = C '#141922'; border = C '#3a465c'; text = C '#e6edf3'; muted = C '#8b96a8'
    accent = C '#4c9aff'; accentDim = C '#2c5da8'; ok = C '#3fb950'; warn = C '#d29922'; bad = C '#f85149'; code = C '#080a0f' }
$font = New-Object System.Drawing.Font 'Segoe UI', 9.5
$fontBold = New-Object System.Drawing.Font 'Segoe UI Semibold', 9.5
$fontTitle = New-Object System.Drawing.Font 'Segoe UI Semibold', 13
$fontMono = New-Object System.Drawing.Font $(if ([System.Drawing.FontFamily]::Families.Name -contains 'Cascadia Mono') { 'Cascadia Mono' } else { 'Consolas' }), 8.5

# Normal, busy (amber dot), stopped (grey).
$small = [System.Windows.Forms.SystemInformation]::SmallIconSize
$baseIcon = New-Object System.Drawing.Icon $icoPath, $small
function New-StateIcon([string]$state) {
    $w = $small.Width; $h = $small.Height
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $all = New-Object System.Drawing.Rectangle 0, 0, $w, $h
    if ($state -eq 'stopped') {
        $m = New-Object System.Drawing.Imaging.ColorMatrix (, [single[][]]@(
                [single[]]@(0.3, 0.3, 0.3, 0, 0), [single[]]@(0.59, 0.59, 0.59, 0, 0), [single[]]@(0.11, 0.11, 0.11, 0, 0),
                [single[]]@(0, 0, 0, 0.75, 0), [single[]]@(0, 0, 0, 0, 1)))
        $ia = New-Object System.Drawing.Imaging.ImageAttributes
        $ia.SetColorMatrix($m)
        $src = $baseIcon.ToBitmap()
        $g.DrawImage($src, $all, 0, 0, $src.Width, $src.Height, [System.Drawing.GraphicsUnit]::Pixel, $ia)
    }
    else {
        $g.DrawIcon($baseIcon, $all)
        if ($state -eq 'busy') {
            $d = [int]($w * 0.5)
            $g.FillEllipse((New-Object System.Drawing.SolidBrush $col.bg), $w - $d - 1, $h - $d - 1, $d + 1, $d + 1)
            $g.FillEllipse((New-Object System.Drawing.SolidBrush $col.warn), $w - $d, $h - $d, $d - 1, $d - 1)
        }
    }
    $g.Dispose()
    [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$icons = @{ running = New-StateIcon 'running'; busy = New-StateIcon 'busy'; stopped = New-StateIcon 'stopped' }

# --------------------------------------------------------------------- state

$st = [pscustomobject]@{
    Proc = $null            # the cmd.exe around run.ps1, when this tray started it
    External = 0            # pid of an Argus.Server somebody else started on this port
    Status = 'stopped'; Reason = ''; Session = $null; Attached = $null; UpSince = $null; Misses = 0
    WaitUntil = $null; Tick = 0; Quitting = $false; AddressKey = ''; Commit = ''
}

$handler = New-Object System.Net.Http.HttpClientHandler
$handler.UseProxy = $false
$http = New-Object System.Net.Http.HttpClient $handler
$http.Timeout = [TimeSpan]::FromSeconds(4)
$pending = @{}

# A GET that never blocks the window: started on one tick, read on a later one.
function Poll-Json([string]$path) {
    $t = $pending[$path]
    if (-not $t) { $pending[$path] = $http.GetAsync("$base$path"); return @{ done = $false } }
    if (-not $t.IsCompleted) { return @{ done = $false } }
    $pending.Remove($path)
    if ($t.Status -ne 'RanToCompletion') { return @{ done = $true; ok = $false } }
    $res = $t.Result
    try {
        if (-not $res.IsSuccessStatusCode) { return @{ done = $true; ok = $false } }
        return @{ done = $true; ok = $true; body = ($res.Content.ReadAsStringAsync().Result | ConvertFrom-Json) }
    }
    catch { return @{ done = $true; ok = $false } }
    finally { $res.Dispose() }
}

function Read-LogTail([int]$lines) {
    if (-not (Test-Path -LiteralPath $logFile)) { return @() }
    try {
        $fs = [System.IO.File]::Open($logFile, 'Open', 'Read', 'ReadWrite')
        try {
            $take = [int][Math]::Min($fs.Length, 65536)
            [void]$fs.Seek(-$take, 'End')
            $buf = New-Object byte[] $take
            $read = $fs.Read($buf, 0, $take)
        }
        finally { $fs.Dispose() }
        $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read) -replace "$([char]27)\[[0-9;?]*[A-Za-z]", ''
        @($text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last $lines)
    }
    catch { @() }
}

# ------------------------------------------------------------------ addresses

function Test-Tailnet([System.Net.IPAddress]$ip) {
    $b = $ip.GetAddressBytes()
    $b.Length -eq 4 -and $b[0] -eq 100 -and ($b[1] -band 0xC0) -eq 64
}
function Test-PrivateLan([System.Net.IPAddress]$ip) {
    "$ip" -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'
}

# The addresses worth typing into another device. Follows NetworkBinding on the server, except that
# LAN addresses without a gateway (VMware, Hyper-V, VPN adapters) are left out: the server listens
# on those too, but nothing else can reach them.
function Get-Addresses {
    $tail = @(); $lan = @()
    foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
        $props = $nic.GetIPProperties()
        $gateway = @($props.GatewayAddresses | Where-Object { "$($_.Address)" -notin '0.0.0.0', '::' }).Count -gt 0
        foreach ($ua in $props.UnicastAddresses) {
            if (Test-Tailnet $ua.Address) { $tail += "$($ua.Address)" }
            elseif ($gateway -and (Test-PrivateLan $ua.Address)) { $lan += "$($ua.Address)" }
        }
    }
    @{ Tailnet = @($tail | Select-Object -First 1); Lan = @($lan | Select-Object -Unique) }
}
function Get-Listeners {
    @([System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() |
            Where-Object { $_.Port -eq $Port } | ForEach-Object { "$($_.Address)" })
}
function Test-NetworkReady {
    $a = Get-Addresses
    $needTailnet = [bool](Get-Service -Name Tailscale -ErrorAction SilentlyContinue)
    $a.Lan.Count -gt 0 -and (-not $needTailnet -or $a.Tailnet.Count -gt 0)
}

# -------------------------------------------------------------------- run.ps1

function Test-Own { [bool]($st.Proc -and -not $st.Proc.HasExited) }
function Test-External { [bool]($st.External -and (Get-Process -Id $st.External -ErrorAction SilentlyContinue)) }

# Who holds the port, if anybody does.
function Find-PortOwner {
    if (@(Get-Listeners).Count -eq 0) { return $null }
    $id = Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty OwningProcess
    if ($id) { Get-Process -Id $id -ErrorAction SilentlyContinue } else { $null }
}

function Reset-Server { $st.Session = $null; $st.Attached = $null; $st.UpSince = $null; $st.Misses = 0; $pending.Clear() }

function Start-Argus {
    $st.WaitUntil = $null
    if (Test-Own) { return }
    Reset-Server
    $owner = Find-PortOwner
    if ($owner -and $owner.ProcessName -eq 'Argus.Server') {
        $st.External = $owner.Id
        Update-View
        return
    }
    $st.External = 0
    if ($owner) {
        $st.Status = 'stopped'
        $st.Reason = "Port $Port is used by $($owner.ProcessName) (pid $($owner.Id))."
        Notify 'Argus did not start' $st.Reason 'Warning'
        Update-View
        return
    }
    if (Test-Path -LiteralPath $logFile) {
        try { Move-Item -LiteralPath $logFile -Destination (Join-Path $logDir "$logName.prev.log") -Force } catch { }
    }
    $inner = @((Quote $hostExe), '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Quote $runScript)) + $runArgs
    # cmd puts stdout and stderr of run.ps1, and of everything it starts, into one log in order.
    $cmdLine = '/d /s /c "' + ($inner -join ' ') + ' > ' + (Quote $logFile) + ' 2>&1"'
    $st.Proc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList $cmdLine -WorkingDirectory $root -NoNewWindow -PassThru
    $st.Status = 'starting'; $st.Reason = ''
    Update-View
}

# Not taskkill /T. The terminal host and any app opened from Argus are children of the server, so a
# tree kill would end every open terminal and close those apps. Stops run.ps1 and what it started,
# down to the server and its console helper, and nothing below that.
function Stop-Tree([int]$rootPid) {
    $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate)
    $queue = New-Object System.Collections.Queue
    $first = $all | Where-Object { $_.ProcessId -eq $rootPid } | Select-Object -First 1
    if ($first) { $queue.Enqueue($first) }
    $kill = @()
    while ($queue.Count) {
        $p = $queue.Dequeue()
        $kill += $p
        foreach ($c in $all) {
            # A child is younger than its parent; an older one only has a reused parent pid.
            if ($c.ParentProcessId -ne $p.ProcessId -or $c.ProcessId -eq $p.ProcessId -or $c.CreationDate -lt $p.CreationDate) { continue }
            if ($p.Name -eq 'Argus.Server.exe' -and $c.Name -ne 'Argus.ConsoleInject.exe') { continue }
            $queue.Enqueue($c)
        }
    }
    # The server first, then let `dotnet run` exit by itself. It keeps its children in a job that
    # kills them all if dotnet is killed, and releases them when it sees the server end.
    $server = @($kill | Where-Object { $_.Name -like 'Argus.*' } | ForEach-Object { $_.ProcessId })
    if ($server.Count) {
        Stop-Process -Id $server -Force -ErrorAction SilentlyContinue
        Wait-Process -Id $rootPid -Timeout 10 -ErrorAction SilentlyContinue
    }
    $rest = @($kill | ForEach-Object { $_.ProcessId })
    Stop-Process -Id $rest -Force -ErrorAction SilentlyContinue
    Wait-Process -Id $rest -Timeout 10 -ErrorAction SilentlyContinue
}

function Stop-Argus {
    $st.WaitUntil = $null
    if (Test-Own) { Stop-Tree $st.Proc.Id }
    elseif (Test-External) { Stop-Tree $st.External }
    $st.External = 0
    Reset-Server
    $st.Status = 'stopped'; $st.Reason = 'Stopped from the tray.'
    Update-View
}
function Restart-Argus { Stop-Argus; Start-Argus }
function Switch-Argus { if ((Test-Own) -or (Test-External)) { Stop-Argus } else { Start-Argus } }

function Open-Url([string]$url) { if ($url) { Start-Process $url } }
function Copy-Text([string]$text) { try { [System.Windows.Forms.Clipboard]::SetText($text); $true } catch { $false } }

# --------------------------------------------------------------------- window

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Argus'
$form.Icon = New-Object System.Drawing.Icon $icoPath
$form.BackColor = $col.bg
$form.ForeColor = $col.text
$form.Font = $font
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF 96, 96
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
$form.ClientSize = New-Object System.Drawing.Size 520, 690
$form.MinimumSize = New-Object System.Drawing.Size 460, 440
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.KeyPreview = $true

$layout = New-Object System.Windows.Forms.FlowLayoutPanel
$layout.Dock = 'Fill'; $layout.FlowDirection = 'TopDown'; $layout.WrapContents = $false; $layout.AutoScroll = $true
$layout.Padding = New-Object System.Windows.Forms.Padding 16, 14, 16, 8
$form.Controls.Add($layout)

function New-Label([string]$text, $color = $col.text, $f = $font) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.ForeColor = $color; $l.Font = $f; $l.AutoSize = $true
    $l.Margin = New-Object System.Windows.Forms.Padding 0, 3, 8, 3
    $l
}
function New-Button([string]$text, [scriptblock]$onClick, [bool]$primary = $false) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.AutoSize = $true; $b.FlatStyle = 'Flat'; $b.Cursor = 'Hand'
    $b.BackColor = $(if ($primary) { $col.accentDim } else { $col.bg }); $b.ForeColor = $col.text
    $b.FlatAppearance.BorderColor = $(if ($primary) { $col.accentDim } else { $col.border })
    $b.Padding = New-Object System.Windows.Forms.Padding 6, 2, 6, 2
    $b.Margin = New-Object System.Windows.Forms.Padding 0, 0, 8, 0
    $b.Add_Click($onClick)
    $b
}
function New-Section([string]$title) {
    $l = New-Label $title $col.muted $fontBold
    $l.Margin = New-Object System.Windows.Forms.Padding 0, 14, 0, 4
    $layout.Controls.Add($l)
}
function New-Grid {
    $t = New-Object System.Windows.Forms.TableLayoutPanel
    $t.AutoSize = $true; $t.ColumnCount = 3; $t.Margin = New-Object System.Windows.Forms.Padding 0
    [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'Absolute', 118))
    [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'AutoSize'))
    [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle 'AutoSize'))
    $layout.Controls.Add($t)
    $t
}
function New-Link([string]$text, [string]$target) {
    $l = New-Object System.Windows.Forms.LinkLabel
    $l.Text = $text; $l.AutoSize = $true; $l.Tag = $target
    $l.LinkColor = $col.accent; $l.ActiveLinkColor = $col.text; $l.VisitedLinkColor = $col.accent
    $l.LinkBehavior = 'HoverUnderline'
    $l.Margin = New-Object System.Windows.Forms.Padding 0, 3, 8, 3
    $l.Add_LinkClicked({ param($s) Open-Url $s.Tag })
    $l
}
function New-CopyLink([string]$text) {
    $l = New-Object System.Windows.Forms.LinkLabel
    $l.Text = 'copy'; $l.AutoSize = $true; $l.Tag = $text; $l.LinkColor = $col.muted; $l.ActiveLinkColor = $col.text
    $l.LinkBehavior = 'HoverUnderline'
    $l.Margin = New-Object System.Windows.Forms.Padding 0, 3, 0, 3
    $l.Add_LinkClicked({ param($s) if (Copy-Text $s.Tag) { $s.Text = 'copied'; $s.LinkColor = $col.ok } })
    $l
}
function Add-Row($grid, [string]$label, $control, $extra = $null) {
    $row = $grid.RowCount
    $grid.RowCount = $row + 1
    $grid.Controls.Add((New-Label $label $col.muted), 0, $row)
    $grid.Controls.Add($control, 1, $row)
    if ($extra) { $grid.Controls.Add($extra, 2, $row) }
}

$head = New-Object System.Windows.Forms.TableLayoutPanel
$head.AutoSize = $true; $head.ColumnCount = 2; $head.Margin = New-Object System.Windows.Forms.Padding 0
$pic = New-Object System.Windows.Forms.PictureBox
$pic.Image = (New-Object System.Drawing.Icon $icoPath, 40, 40).ToBitmap()
$pic.SizeMode = 'Zoom'; $pic.Size = New-Object System.Drawing.Size 40, 40
$pic.Margin = New-Object System.Windows.Forms.Padding 0, 4, 12, 0
$titleBox = New-Object System.Windows.Forms.FlowLayoutPanel
$titleBox.FlowDirection = 'TopDown'; $titleBox.AutoSize = $true; $titleBox.WrapContents = $false
$titleBox.Margin = New-Object System.Windows.Forms.Padding 0
$titleBox.Controls.Add((New-Label 'Argus' $col.text $fontTitle))
$statusLabel = New-Label '' $col.muted
$titleBox.Controls.Add($statusLabel)
$head.Controls.Add($pic, 0, 0); $head.Controls.Add($titleBox, 1, 0)
$layout.Controls.Add($head)

New-Section 'Open it from'
$urlGrid = New-Grid
$notes = New-Label '' $col.warn
$notes.Margin = New-Object System.Windows.Forms.Padding 0, 8, 0, 0
$notes.MaximumSize = New-Object System.Drawing.Size 480, 0
$layout.Controls.Add($notes)

New-Section 'Status'
$statusGrid = New-Grid
$valServer = New-Label ''; $valServer.MaximumSize = New-Object System.Drawing.Size 360, 0; Add-Row $statusGrid 'Server' $valServer
$valLock = New-Label ''; Add-Row $statusGrid 'Password' $valLock
$valAttached = New-Label ''; Add-Row $statusGrid 'Apps watched' $valAttached
$valCommit = New-Label '' $col.muted; $valCommit.MaximumSize = New-Object System.Drawing.Size 360, 0; Add-Row $statusGrid 'Commit' $valCommit
Add-Row $statusGrid 'Log' (New-Link ($logFile -replace [regex]::Escape($env:USERPROFILE), '~') $logFile)

New-Section 'Latest output'
$out = New-Object System.Windows.Forms.TextBox
$out.Multiline = $true; $out.ReadOnly = $true; $out.WordWrap = $false; $out.ScrollBars = 'Horizontal'
$out.BackColor = $col.code; $out.ForeColor = $col.muted; $out.BorderStyle = 'FixedSingle'; $out.Font = $fontMono
$out.Size = New-Object System.Drawing.Size 480, 130
$out.Margin = New-Object System.Windows.Forms.Padding 0, 0, 0, 10
$layout.Controls.Add($out)

$buttons = New-Object System.Windows.Forms.FlowLayoutPanel
$buttons.Dock = 'Bottom'; $buttons.AutoSize = $true; $buttons.BackColor = $col.panel
$buttons.Padding = New-Object System.Windows.Forms.Padding 16, 10, 16, 10
$btnOpen = New-Button 'Open Argus' { Open-Url $base } $true
$btnRestart = New-Button 'Restart' { Restart-Argus }
$btnStartStop = New-Button 'Stop' { Switch-Argus }
$btnQuit = New-Button 'Quit' { Exit-Tray }
foreach ($b in $btnOpen, $btnRestart, $btnStartStop, $btnQuit) { $buttons.Controls.Add($b) }
$form.Controls.Add($buttons)
$layout.BringToFront()

$form.Add_Resize({
        $w = [Math]::Max(300, $layout.ClientSize.Width - $layout.Padding.Horizontal - 4)
        $out.Width = $w
        $notes.MaximumSize = New-Object System.Drawing.Size $w, 0
        foreach ($v in $valServer, $valCommit) { $v.MaximumSize = New-Object System.Drawing.Size ([Math]::Max(200, $w - 130)), 0 }
        if ($form.WindowState -eq 'Minimized' -and -not $Snapshot) { $form.Hide(); $form.WindowState = 'Normal' }
    })
# Closing hides it; Quit stops Argus.
$form.Add_FormClosing({ param($s, $e) if (-not $st.Quitting -and $e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $form.Hide() } })
$form.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { $form.Hide() } })

function Show-Window {
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    if (-not $form.Visible) { $form.Location = New-Object System.Drawing.Point ($wa.Right - $form.Width - 12), ($wa.Bottom - $form.Height - 12) }
    $form.Show(); $form.WindowState = 'Normal'; $form.Activate(); $form.BringToFront()
    Update-View
}

# ------------------------------------------------------------- tray and menu

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $icons.busy
$tray.Text = 'Argus - starting'

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = $menu.Items.Add('Open Argus'); $miOpen.Font = $fontBold; $miOpen.Add_Click({ Open-Url $base })
$miPages = New-Object System.Windows.Forms.ToolStripMenuItem 'Open page'
foreach ($page in 'Dashboard', 'Terminals', 'Ports', 'Explorer', 'Settings') {
    $mi = $miPages.DropDownItems.Add($page)
    $mi.Tag = "$base/$($page.ToLower())"
    $mi.Add_Click({ param($s) Open-Url $s.Tag })
}
[void]$menu.Items.Add($miPages)
$miCopy = $menu.Items.Add('Copy Tailscale address'); $miCopy.Add_Click({ param($s) if ($s.Tag) { [void](Copy-Text $s.Tag) } })
$menu.Items.Add('Show addresses and status').Add_Click({ Show-Window })
[void]$menu.Items.Add('-')
$miRestart = $menu.Items.Add('Restart'); $miRestart.Add_Click({ Restart-Argus })
$miStartStop = $menu.Items.Add('Stop'); $miStartStop.Add_Click({ Switch-Argus })
$menu.Items.Add('Open log').Add_Click({ if (Test-Path -LiteralPath $logFile) { Start-Process notepad.exe -ArgumentList (Quote $logFile) } })
[void]$menu.Items.Add('-')
$menu.Items.Add('Quit').Add_Click({ Exit-Tray })
$menu.Add_Opening({
        $tail = @((Get-Addresses).Tailnet)
        $miCopy.Tag = $(if ($tail.Count) { "http://$($tail[0]):$Port" } else { $null })
        $miCopy.Enabled = [bool]$miCopy.Tag
    })
$tray.ContextMenuStrip = $menu
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { if ($form.Visible) { $form.Hide() } else { Show-Window } } })
$tray.Add_BalloonTipClicked({ Show-Window })

function Notify([string]$title, [string]$text, [string]$kind = 'Info') {
    if ($Snapshot) { return }
    $tray.BalloonTipTitle = $title; $tray.BalloonTipText = $text; $tray.BalloonTipIcon = $kind
    $tray.ShowBalloonTip(5000)
}

function Exit-Tray {
    $st.Quitting = $true
    $timer.Stop()
    # An Argus this tray did not start is not this tray's to stop.
    if (Test-Own) { Stop-Argus }
    $tray.Visible = $false
    $form.Close()
    [System.Windows.Forms.Application]::ExitThread()
}

# ------------------------------------------------------------------ the view

function Update-Addresses {
    $a = Get-Addresses
    $listening = @(Get-Listeners)
    $up = [bool]$st.Session
    $rows = @(@{ Label = 'This computer'; Ip = '127.0.0.1' })
    foreach ($ip in $a.Tailnet) { $rows += @{ Label = 'Tailscale'; Ip = $ip } }
    foreach ($ip in $a.Lan) { $rows += @{ Label = 'LAN'; Ip = $ip } }
    $missed = @()
    foreach ($r in $rows) {
        $r.On = -not $up -or $listening -contains $r.Ip -or $listening -contains '0.0.0.0' -or $listening -contains '::'
        if (-not $r.On) { $missed += $r.Label }
    }

    # Rebuilding the rows resets "copied" and flickers, so only when something changed.
    $key = ($rows | ForEach-Object { "$($_.Label)=$($_.Ip)=$($_.On)" }) -join ';'
    if ($key -ne $st.AddressKey) {
        $st.AddressKey = $key
        $urlGrid.SuspendLayout()
        $urlGrid.Controls.Clear(); $urlGrid.RowCount = 0
        foreach ($r in $rows) {
            $url = "http://$($r.Ip):$Port"
            if ($r.On) { Add-Row $urlGrid $r.Label (New-Link $url $url) (New-CopyLink $url) }
            else { Add-Row $urlGrid $r.Label (New-Label $url $col.muted) (New-Label 'not listening' $col.warn) }
        }
        if (-not $a.Tailnet.Count) { Add-Row $urlGrid 'Tailscale' (New-Label 'no address' $col.muted) }
        $urlGrid.ResumeLayout()
    }

    $lines = @()
    if ($missed.Count) { $lines += "! Argus is not listening on every address above. If one came up after it started, Restart adds it." }
    if ($up -and -not $st.Session.required) { $lines += '! No password set: anyone who can reach these addresses can control this computer.' }
    $notes.Text = $lines -join "`n"
    $notes.Visible = [bool]$notes.Text
}

function Update-View {
    $own = Test-Own
    $external = Test-External
    $alive = $own -or $external
    $up = [bool]$st.Session -and $alive
    $state = if ($up) { 'running' } elseif ($st.WaitUntil) { 'waiting' } elseif ($alive) { 'starting' } else { 'stopped' }
    $st.Status = $state

    $tray.Icon = $(switch ($state) { 'running' { $icons.running } 'stopped' { $icons.stopped } default { $icons.busy } })
    $tray.Text = "Argus - $state"
    $btnStartStop.Text = $(if ($alive) { 'Stop' } else { 'Start' }); $miStartStop.Text = $btnStartStop.Text
    $btnRestart.Enabled = $alive; $miRestart.Enabled = $alive
    foreach ($c in $btnOpen, $miOpen, $miPages) { $c.Enabled = $up }

    $dot = [char]0x25CF
    switch ($state) {
        'running' {
            $t = if ($st.UpSince) { (Get-Date) - $st.UpSince } else { [TimeSpan]::Zero }
            $for = if ($t.TotalHours -ge 1) { '{0}h {1}m' -f [int][Math]::Floor($t.TotalHours), $t.Minutes } else { '{0} min' -f [int][Math]::Floor($t.TotalMinutes) }
            $statusLabel.Text = "$dot Running for $for"; $statusLabel.ForeColor = $col.ok
            $valServer.Text = $(if ($external) { "Started outside the tray (pid $($st.External))" } else { "Up on port $Port" }); $valServer.ForeColor = $col.text
        }
        'waiting' {
            $statusLabel.Text = "$dot Waiting for the network"; $statusLabel.ForeColor = $col.warn
            $valServer.Text = 'Starts when the network and Tailscale are up'; $valServer.ForeColor = $col.muted
        }
        'starting' {
            $statusLabel.Text = "$dot Starting"; $statusLabel.ForeColor = $col.warn
            $valServer.Text = $(if ($SkipBuild) { 'Starting the server...' } else { 'Building, then starting the server...' }); $valServer.ForeColor = $col.muted
        }
        default {
            $statusLabel.Text = "$dot Stopped"; $statusLabel.ForeColor = $col.bad
            $valServer.Text = $(if ($st.Reason) { $st.Reason } else { 'Not running.' }); $valServer.ForeColor = $col.bad
        }
    }
    $valLock.Text = $(if (-not $up) { '-' } elseif ($st.Session.required) { 'set' } else { 'none' })
    $valLock.ForeColor = $(if ($up -and -not $st.Session.required) { $col.warn } else { $col.text })
    $valAttached.Text = $(if ($null -ne $st.Attached) { "$($st.Attached)" } elseif ($up -and $st.Session.required) { 'locked' } else { '-' })

    if (-not $form.Visible -and -not $Snapshot) { return }
    $valCommit.Text = $(if ($st.Commit) { $st.Commit } else { '-' })
    Update-Addresses
    # An outside Argus writes to its own console, so this log is not its output.
    $text = $(if ($external) { '(in the console it was started from)' } else { (Read-LogTail 12) -join "`r`n" })
    if ($out.Text -ne $text) {
        $out.Text = $text; $out.SelectionStart = $out.Text.LastIndexOf("`n") + 1; $out.SelectionLength = 0; $out.ScrollToCaret()
    }
}

function Invoke-Tick {
    $st.Tick++
    if ($showSignal -and $showSignal.WaitOne(0)) { Show-Window }

    if ($st.WaitUntil -and ((Get-Date) -ge $st.WaitUntil -or (Test-NetworkReady))) { Start-Argus }

    $alive = (Test-Own) -or (Test-External)
    if (-not $alive -and -not $Snapshot -and $st.Status -in 'running', 'starting') {
        $why = Read-LogTail 30 | Where-Object { $_ -match 'failed\.|not found on PATH|error|exception' } | Select-Object -Last 1
        $st.Reason = $(if ($st.External) { 'The Argus started outside the tray has stopped.' } elseif ($why) { "Stopped: $($why.Trim())" } else { 'Stopped: run.ps1 exited.' })
        $st.External = 0
        Reset-Server
        $st.Status = 'stopped'
        Notify 'Argus stopped' $st.Reason 'Warning'
    }
    # Stopped here, but somebody may have started it in a console meanwhile.
    if (-not $alive -and -not $st.WaitUntil -and $st.Tick % 5 -eq 0) {
        $owner = Find-PortOwner
        if ($owner -and $owner.ProcessName -eq 'Argus.Server') { $st.External = $owner.Id; $alive = $true }
    }

    if ($alive) {
        # /api/session answers even when the viewer is locked; /api/health does not.
        $s = Poll-Json '/api/session'
        if ($s.done -and $s.ok) {
            $st.Misses = 0
            $st.Session = $s.body
            if (-not $st.UpSince) {
                $st.UpSince = Get-Date
                $st.Commit = "$(& git -C $root log -1 --format='%h  %s  (%cr)' 2>$null)"
                if (-not $form.Visible) { Notify 'Argus is running' 'Click the icon for its addresses.' }
            }
        }
        elseif ($s.done) {
            # One slow answer on a busy machine is not an outage.
            $st.Misses++
            if ($st.Misses -ge 3) { $st.Session = $null; $st.Attached = $null }
        }
        if ($st.Session -and -not $st.Session.required -and ($st.Tick % 3 -eq 0 -or $pending.ContainsKey('/api/health'))) {
            $h = Poll-Json '/api/health'
            if ($h.done) { $st.Attached = $(if ($h.ok) { $h.body.attached } else { $null }) }
        }
    }
    Update-View
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ try { Invoke-Tick } catch { $st.Reason = "Tray error: $($_.Exception.Message)" } })

# ---------------------------------------------------------- -Snapshot, or go

if ($Snapshot) {
    $form.ShowInTaskbar = $false
    $form.Location = New-Object System.Drawing.Point -3000, -3000
    $form.Show()
    $st.Tick = 4   # so the first tick looks for a running server
    $deadline = (Get-Date).AddSeconds(8)
    while ((Get-Date) -lt $deadline -and $null -eq $st.Attached) {
        Invoke-Tick
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
    }
    Update-View
    [System.Windows.Forms.Application]::DoEvents()
    $bmp = New-Object System.Drawing.Bitmap $form.Width, $form.Height
    $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle 0, 0, $form.Width, $form.Height))
    $bmp.Save($Snapshot, [System.Drawing.Imaging.ImageFormat]::Png)
    $st.Quitting = $true
    $form.Close(); $tray.Dispose()
    Write-Host "Saved $Snapshot"
    exit 0
}

$tray.Visible = $true
if ($AtSignIn -and -not (Test-NetworkReady)) { $st.WaitUntil = (Get-Date).AddSeconds(90); Update-View }
else { Start-Argus }
$timer.Start()
if ($Show) { Show-Window }
try { [System.Windows.Forms.Application]::Run((New-Object System.Windows.Forms.ApplicationContext)) }
finally {
    if (Test-Own) { Stop-Tree $st.Proc.Id }
    $tray.Dispose()
    $mutex.ReleaseMutex()
}
