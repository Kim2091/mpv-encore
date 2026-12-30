# Encore setup window for Windows. Start it with "Install Encore.cmd".
# The work is done by encore-setup.lua, inside mpv; nothing needs admin rights.
# ASCII only: Windows PowerShell misreads other characters without a BOM.
param(
    [string]$MpvPath,      # use this mpv.exe instead of looking for one
    [string]$TestAction    # for tests: click "main" or "remove", print the texts, exit
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$root = Split-Path -Parent $PSScriptRoot
$script:mpv = $null
$script:info = @{}
$script:mode = 'install'     # what the main button does: install | getmpv | startmpv

function Find-Mpv {
    if ($MpvPath) { if (Test-Path -LiteralPath $MpvPath) { return $MpvPath } else { return $null } }
    $cmd = Get-Command mpv.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $places = @()
    foreach ($hive in 'HKCU:', 'HKLM:') {
        $key = Get-Item -LiteralPath "$hive\Software\Microsoft\Windows\CurrentVersion\App Paths\mpv.exe" -ErrorAction SilentlyContinue
        if ($key) { $places += "$($key.GetValue(''))".Trim('"') }
    }
    $places += "$root\mpv.exe", "$(Split-Path -Parent $root)\mpv.exe",
        "$env:LOCALAPPDATA\Programs\mpv\mpv.exe", "$env:ProgramFiles\mpv\mpv.exe",
        "$env:ProgramFiles\MPV Player\mpv.exe", "${env:ProgramFiles(x86)}\mpv\mpv.exe",
        "$env:USERPROFILE\scoop\apps\mpv\current\mpv.exe", "$env:SystemDrive\mpv\mpv.exe"
    foreach ($p in $places) { if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p } }
    return $null
}

# Runs one setup action inside mpv and returns its answer as a hashtable.
function Invoke-Setup([string]$action) {
    $out = [IO.Path]::GetTempFileName()
    try {
        $env:ENCORE_SETUP_ACTION = $action
        $env:ENCORE_SETUP_OUT = $out
        $list = '--idle=yes --vo=null --ao=null --force-window=no --load-scripts=no "--script=' + "$PSScriptRoot\encore-setup.lua" + '"'
        $p = Start-Process -FilePath $script:mpv -ArgumentList $list -WindowStyle Hidden -PassThru
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (-not $p.HasExited -and $clock.Elapsed.TotalSeconds -lt 60) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 50
        }
        if (-not $p.HasExited) { $p.Kill() }
        $r = @{}
        foreach ($line in [IO.File]::ReadAllLines($out, [Text.Encoding]::UTF8)) {
            $i = $line.IndexOf('=')
            if ($i -gt 0) { $r[$line.Substring(0, $i)] = $line.Substring($i + 1) }
        }
        if (-not $r.ok) { $r = @{ ok = 'no'; error = 'mpv started, but could not run the setup. Your mpv may be too old: Encore needs version 0.41 or newer.' } }
        return $r
    } catch {
        return @{ ok = 'no'; error = "mpv could not be started: $($_.Exception.Message)" }
    } finally {
        Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
    }
}

# --- the window -------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Encore setup'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$form.AutoScaleMode = 'Font'
$form.ClientSize = New-Object System.Drawing.Size(500, 300)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::White

$title = New-Object System.Windows.Forms.Label
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 16)
$title.SetBounds(22, 16, 456, 38)
$text = New-Object System.Windows.Forms.Label
$text.SetBounds(24, 60, 452, 120)
$assoc = New-Object System.Windows.Forms.CheckBox
$assoc.Text = 'Add mpv to the apps that can open my videos and music'
$assoc.SetBounds(26, 186, 450, 28)
$main = New-Object System.Windows.Forms.Button
$main.SetBounds(24, 236, 170, 40)
$second = New-Object System.Windows.Forms.Button
$second.SetBounds(204, 236, 150, 40)
$close = New-Object System.Windows.Forms.Button
$close.Text = 'Close'
$close.SetBounds(364, 236, 112, 40)
$form.Controls.AddRange(@($title, $text, $assoc, $main, $second, $close))
$form.AcceptButton = $main
$form.CancelButton = $close

function Show-Page($heading, $body, $mainText, $secondText, $withAssoc) {
    $title.Text = $heading
    $text.Text = $body
    $main.Text = $mainText; $main.Visible = [bool]$mainText
    $second.Text = $secondText; $second.Visible = [bool]$secondText
    $assoc.Visible = [bool]$withAssoc
    foreach ($b in $main, $second, $close) { $b.Enabled = $true }
    if ($mainText) { [void]$main.Focus() } else { [void]$close.Focus() }
}

function Show-Busy($heading) {
    $title.Text = $heading
    $text.Text = 'This only takes a moment.'
    $assoc.Visible = $false
    foreach ($b in $main, $second, $close) { $b.Enabled = $false }
    $form.Refresh()
}

function Show-Start {
    if (-not $script:mpv) {
        $script:mode = 'getmpv'
        Show-Page 'First, get mpv' ("Encore is an add-on for the mpv video player, and mpv wasn't found on this computer.`n`n" +
            "Get mpv from its website and unpack it, or choose mpv.exe if you already have it.") 'Open mpv website' 'Choose mpv.exe...' $false
        return
    }
    Show-Busy 'Looking at your mpv...'
    $script:info = $i = Invoke-Setup 'status'
    $script:mode = 'install'
    if ($i.ok -ne 'yes') {
        $script:mode = 'getmpv'
        Show-Page "That didn't work" $i.error 'Open mpv website' 'Choose mpv.exe...' $false
    } elseif ($i.state -eq 'none') {
        Show-Page 'Install Encore' ("Encore $($i.version) adds a settings window and an easy right-click menu to mpv.`n`n" +
            "Your own mpv settings are kept.") 'Install' '' $true
    } elseif ($i.installed -eq $i.version) {
        Show-Page 'Encore is installed' "You have version $($i.installed), the same as this download." 'Reinstall' 'Remove Encore' $false
    } else {
        Show-Page 'Change your Encore version' "Version $($i.installed) is installed. This download is version $($i.version)." "Change to $($i.version)" 'Remove Encore' $false
    }
}

function Get-Note($r) { if ($r.note) { return "`n`n" + $r.note } else { return '' } }

function Install-Encore {
    $wantAssoc = $assoc.Visible -and $assoc.Checked
    Show-Busy 'Installing...'
    $r = Invoke-Setup 'install'
    if ($r.ok -ne 'yes') {
        Show-Page "Encore couldn't be installed" $r.error 'Try again' '' $false
        return
    }
    $extra = ''
    if ($wantAssoc) {
        try {
            & "$root\tools\file-associations\Register-FileAssociations.ps1" -MpvPath $script:mpv 6>$null | Out-Null
            $extra = "`n`nWindows now shows its Default apps page: pick `"mpv (Encore)`" there."
        } catch { $extra = "`n`nThe file types couldn't be changed: $($_.Exception.Message)" }
    }
    $script:mode = 'startmpv'
    Show-Page 'Encore is installed' ("Open mpv and right-click anywhere in its window to see the menu. " +
        "If mpv is open now, close it first." + $extra + (Get-Note $r)) 'Start mpv' '' $false
}

function Remove-Encore {
    Show-Busy 'Removing...'
    $r = Invoke-Setup 'remove'
    if ($r.ok -ne 'yes') { Show-Page "Encore couldn't be removed" $r.error '' 'Try again' $false; return }
    Show-Page 'Encore has been removed' ('Your mpv settings and bookmarks are still there.' + (Get-Note $r)) '' '' $false
}

$main.Add_Click({
    switch ($script:mode) {
        'install'  { Install-Encore }
        'getmpv'   { Start-Process 'https://mpv.io/installation/' }
        'startmpv' { Start-Process -FilePath $script:mpv -ArgumentList '--player-operation-mode=pseudo-gui'; $form.Close() }
    }
})
$second.Add_Click({
    if ($script:mode -eq 'getmpv') {
        $d = New-Object System.Windows.Forms.OpenFileDialog
        $d.Title = 'Choose mpv.exe'
        $d.Filter = 'mpv.exe|mpv.exe'
        if ($d.ShowDialog($form) -eq 'OK') { $script:mpv = $d.FileName; Show-Start }
    } else { Remove-Encore }
})
$close.Add_Click({ $form.Close() })

$form.Add_Shown({
    $form.Activate()
    $script:mpv = Find-Mpv
    Show-Start
    if ($TestAction) {
        "PAGE $($title.Text) | $($text.Text) | $($main.Text) | $($second.Text)" -replace "`n", ' ' | Out-Host
        if ($TestAction -eq 'main') { $main.PerformClick() } elseif ($TestAction -eq 'remove') { $second.PerformClick() }
        if ($TestAction -ne 'look') { "PAGE $($title.Text) | $($text.Text) | $($main.Text) | $($second.Text)" -replace "`n", ' ' | Out-Host }
        $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bmp.Save("$root\setup-window-$TestAction.png")
        $form.Close()
    }
})
[System.Windows.Forms.Application]::Run($form)
