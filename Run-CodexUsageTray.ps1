$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $ScriptDir "config.json"
$PythonPath = Join-Path $ScriptDir "codex_usage.py"

function Read-Config {
    Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
}

function Convert-ToShortTokenText([double]$Value) {
    if ($Value -ge 1000000000) { return ("{0:N1}B" -f ($Value / 1000000000)) }
    if ($Value -ge 1000000) { return ("{0:N1}M" -f ($Value / 1000000)) }
    if ($Value -ge 1000) { return ("{0:N0}K" -f ($Value / 1000)) }
    return ("{0:N0}" -f $Value)
}

function Get-YenText {
    return [string]([char]0x00A5)
}

function New-UsageIcon([string]$Text) {
    $bitmap = New-Object System.Drawing.Bitmap 64, 64
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.Clear([System.Drawing.Color]::Transparent)

    $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(36, 41, 47))
    $graphics.FillEllipse($brush, 2, 2, 60, 60)
    $brush.Dispose()

    $fontSize = if ($Text.Length -le 2) { 24 } elseif ($Text.Length -le 3) { 18 } else { 14 }
    $font = New-Object System.Drawing.Font "Segoe UI", $fontSize, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
    $textBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $graphics.DrawString($Text, $font, $textBrush, ([System.Drawing.RectangleF]::new(2, 0, 60, 64)), $format)

    $handle = $bitmap.GetHicon()
    $icon = [System.Drawing.Icon]::FromHandle($handle)

    $graphics.Dispose()
    $font.Dispose()
    $textBrush.Dispose()
    $format.Dispose()
    $bitmap.Dispose()
    return $icon
}

function Get-Usage {
    $output = & python $PythonPath --config $ConfigPath
    if ($LASTEXITCODE -ne 0) {
        throw "Python usage reader failed."
    }
    return $output | ConvertFrom-Json
}

function Format-Details($usage) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Codex Usage Tray")
    $lines.Add(("Display source: {0}" -f $usage.displayTokenSource))
    $lines.Add(("Display tokens: {0:N0}" -f [double]$usage.displayTokens))
    $lines.Add(("Completion events: {0:N0}" -f [double]$usage.events))
    $lines.Add(("Completion tokens: {0:N0}" -f [double]$usage.totalTokens))
    $lines.Add(("Input: {0:N0}, cached: {1:N0}, output: {2:N0}, reasoning: {3:N0}" -f [double]$usage.input, [double]$usage.cached, [double]$usage.output, [double]$usage.reasoning))
    $lines.Add(("Non-cached input + output: {0:N0}" -f [double]$usage.nonCachedInputPlusOutput))
    $lines.Add(("Estimated: ${0:N4} / RMB {1:N2}" -f [double]$usage.usd, [double]$usage.cny))

    if ($usage.stateTokens.latestThreadTitle) {
        $lines.Add("")
        $lines.Add(("Latest thread: {0}" -f $usage.stateTokens.latestThreadTitle))
        $lines.Add(("Latest thread tokens: {0:N0}" -f [double]$usage.stateTokens.latestThreadTokens))
        $lines.Add(("All thread tokens: {0:N0}" -f [double]$usage.stateTokens.allThreadTokens))
    }

    if ($usage.models.PSObject.Properties.Count -gt 0) {
        $lines.Add("")
        foreach ($model in $usage.models.PSObject.Properties) {
            $m = $model.Value
            $lines.Add(("{0}: {1:N0} completion tokens, RMB {2:N2}" -f $model.Name, ([double]$m.input + [double]$m.output + [double]$m.reasoning), [double]$m.cny))
        }
    }

    if ($usage.warnings.Count -gt 0) {
        $lines.Add("")
        foreach ($warning in $usage.warnings) {
            $lines.Add("Warning: $warning")
        }
    }
    return ($lines -join [Environment]::NewLine)
}

function Update-UsageDisplay {
    try {
        $usage = Get-Usage
        $state.LastUsage = $usage
        $state.LastDetails = Format-Details $usage

        $yen = Get-YenText
        $tokensForDisplay = if ($usage.displayTokens -ne $null -and [double]$usage.displayTokens -gt 0) { [double]$usage.displayTokens } else { [double]$usage.totalTokens }
        $tokenText = Convert-ToShortTokenText $tokensForDisplay
        $costNumber = "{0:N2}" -f [double]$usage.cny
        $costText = "$yen$costNumber"
        $tray.Text = ("Codex: {0} tokens, {1}" -f $tokenText, $costText)

        $oldIcon = $tray.Icon
        $tray.Icon = New-UsageIcon $costNumber
        if ($oldIcon) { $oldIcon.Dispose() }
    }
    catch {
        $tray.Text = "Codex usage error"
        $state.LastDetails = $_.Exception.Message
    }
}

$config = Read-Config
$refreshMs = [Math]::Max(5, [int]$config.refreshSeconds) * 1000

$form = New-Object System.Windows.Forms.Form
$form.ShowInTaskbar = $false
$form.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedToolWindow
$form.Opacity = 0

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Visible = $true
$tray.Text = "Codex token usage"
$tray.Icon = New-UsageIcon "..."

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$refreshItem = $menu.Items.Add("Refresh")
$detailsItem = $menu.Items.Add("Show details")
$configItem = $menu.Items.Add("Open config")
$menu.Items.Add("-") | Out-Null
$exitItem = $menu.Items.Add("Exit")
$tray.ContextMenuStrip = $menu

$state = [pscustomobject]@{
    LastUsage = $null
    LastDetails = ""
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $refreshMs
$timer.Add_Tick({ Update-UsageDisplay })

$refreshItem.Add_Click({ Update-UsageDisplay })
$detailsItem.Add_Click({
    [System.Windows.Forms.MessageBox]::Show($state.LastDetails, "Codex Usage", "OK", "Information") | Out-Null
})
$configItem.Add_Click({
    Start-Process notepad.exe -ArgumentList "`"$ConfigPath`""
})
$exitItem.Add_Click({
    $timer.Stop()
    $tray.Visible = $false
    if ($tray.Icon) { $tray.Icon.Dispose() }
    $tray.Dispose()
    $form.Close()
})
$tray.Add_DoubleClick({
    [System.Windows.Forms.MessageBox]::Show($state.LastDetails, "Codex Usage", "OK", "Information") | Out-Null
})

Update-UsageDisplay
$timer.Start()
[System.Windows.Forms.Application]::Run($form)
