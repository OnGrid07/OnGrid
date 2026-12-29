# Local Watch: reads the Local member list off the screen and pings your phone when someone new appears.
# It never sends clicks or keys to the game.
# OnGrid runs it with -Hosted (dark look, commands on standard input) and -DataDir (where its settings are kept).
param([switch]$SmokeTest, [string]$DataDir, [switch]$Hosted)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\LocalWatchCore.ps1"
. "$PSScriptRoot\QrCode.ps1"
. "$PSScriptRoot\Telegram.ps1"
. "$PSScriptRoot\Discord.ps1"
[LocalWatch.Native]::UseRealPixels()
[System.Windows.Forms.Application]::EnableVisualStyles()
if ($Hosted) { try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { } } # pilot names reach OnGrid intact
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

if (-not $DataDir) { $DataDir = $PSScriptRoot }
$null = [IO.Directory]::CreateDirectory($DataDir)
$script:SettingsPath = Join-Path $DataDir 'settings.json'
$script:Settings = [pscustomobject]@{ Topic = ''; Region = $null; Ignore = @(); SendNames = $true; BlindAlert = $true; SiteRegion = $null; SiteAlerts = $true; StallMinutes = 3; TelegramToken = ''; TelegramChat = ''; UseNtfy = $true; UseTelegram = $true; DiscordHook = ''; UseDiscord = $true; Width = 0; Height = 0 }
if (Test-Path $script:SettingsPath) {
    $saved = Get-Content $script:SettingsPath -Raw | ConvertFrom-Json
    foreach ($p in 'Topic', 'Region', 'Ignore', 'SendNames', 'BlindAlert', 'SiteRegion', 'SiteAlerts', 'StallMinutes', 'TelegramToken', 'TelegramChat', 'UseNtfy', 'UseTelegram', 'DiscordHook', 'UseDiscord', 'Width', 'Height') { if ($null -ne $saved.$p) { $script:Settings.$p = $saved.$p } }
}
function Save-Settings { if (-not $SmokeTest) { $script:Settings | ConvertTo-Json | Set-Content $script:SettingsPath -Encoding UTF8 } }
if (-not $script:Settings.Topic) {
    # Anyone who knows the topic can read the alerts, so it is long and random.
    $script:Settings.Topic = 'lw-' + [guid]::NewGuid().ToString('N').Substring(0, 24)
    Save-Settings
}

$script:Detector = New-Object LocalWatch.Detector
$script:Watching = $false
$script:BlindSent = $false
$script:Site = New-Object LocalWatch.SiteTracker
$script:Http = New-Object System.Net.Http.HttpClient
$script:Http.Timeout = [TimeSpan]::FromSeconds(8)
$script:TgToken = Unprotect-Token $script:Settings.TelegramToken
$script:DcHook = Unprotect-Token $script:Settings.DiscordHook
# Each service has its own queue, so one that fails cannot hold up the other.
$script:Channels = @(foreach ($n in 'ntfy', 'Telegram', 'Discord') { [pscustomobject]@{ Name = $n; Outbox = New-Object System.Collections.ArrayList; Sending = $null; Problem = '' } })

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Local Watch'
$form.ClientSize = '560,620'
$form.FormBorderStyle = 'Sizable' # resizable like OnGrid's other windows; the lists grow with it
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

function Add-Control($Type, $Text, $X, $Y, $W, $H) {
    $c = New-Object "System.Windows.Forms.$Type"
    $c.Text = $Text; $c.SetBounds($X, $Y, $W, $H)
    $form.Controls.Add($c)
    $c
}
# which messaging services the alerts go to: any of ntfy, Telegram and Discord
$null = Add-Control Label 'Send alerts to:' 12 12 92 18
$ntfyCheck = Add-Control CheckBox 'ntfy' 106 9 58 22
$ntfyCheck.Checked = [bool]$script:Settings.UseNtfy
$tgCheck = Add-Control CheckBox 'Telegram' 166 9 86 22
$tgCheck.Checked = [bool]$script:Settings.UseTelegram
$dcCheck = Add-Control CheckBox 'Discord' 254 9 80 22
$dcCheck.Checked = [bool]$script:Settings.UseDiscord
$topicBox = Add-Control TextBox $script:Settings.Topic 12 32 150 24 # the ntfy topic to subscribe to in the ntfy app
$topicBox.ReadOnly = $true
$linkBtn = Add-Control Button 'Link ntfy (QR)' 168 30 100 28
$tgBtn = Add-Control Button 'Link Telegram' 272 30 100 28
$dcBtn = Add-Control Button 'Link Discord' 376 30 90 28
$testBtn = Add-Control Button 'Test phone' 470 30 78 28
$pickBtn = Add-Control Button 'Pick Local list area' 12 68 170 32
$startBtn = Add-Control Button 'Start watching' 192 68 170 32
$resetBtn = Add-Control Button 'Everyone here is OK' 372 68 176 32
$sitePickBtn = Add-Control Button 'Pick wave panel area' 12 106 170 32
$siteCheck = Add-Control CheckBox 'Wave alerts' 194 111 110 22
$siteCheck.Checked = [bool]$script:Settings.SiteAlerts
$null = Add-Control Label 'Stalled after (minutes):' 330 114 150 18
$stallBox = Add-Control NumericUpDown '' 484 111 64 24
$stallBox.Minimum = 1; $stallBox.Maximum = 60; $stallBox.Value = [Math]::Max(1, [Math]::Min(60, [int]$script:Settings.StallMinutes))
$siteLabel = Add-Control Label '' 12 188 536 20
$status = Add-Control Label 'Stopped.' 12 146 536 40
$status.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
$seesLbl = Add-Control Label 'What it sees:' 12 214 260 18
$preview = Add-Control PictureBox '' 12 234 262 200
$preview.SizeMode = 'Zoom'; $preview.BackColor = 'Black'
$readsLbl = Add-Control Label 'Names it reads:' 286 214 260 18
$namesBox = Add-Control ListBox '' 286 234 262 200
$ignoreLbl = Add-Control Label 'Never alert for (one name per line):' 12 442 262 18
$ignoreBox = Add-Control TextBox (@($script:Settings.Ignore) -join "`r`n") 12 462 262 118
$ignoreBox.Multiline = $true; $ignoreBox.AcceptsReturn = $true; $ignoreBox.ScrollBars = 'Vertical'
$logLbl = Add-Control Label 'Log:' 286 442 262 18
$logBox = Add-Control ListBox '' 286 462 262 118
$logBox.HorizontalScrollbar = $true
$blindCheck = Add-Control CheckBox 'Also alert if it loses sight of these' 286 588 262 22
$blindCheck.Checked = [bool]$script:Settings.BlindAlert
$namesCheck = Add-Control CheckBox 'Include pilot names in the alert' 12 588 262 22
$namesCheck.Checked = [bool]$script:Settings.SendNames

# Resizing: the buttons stay put; the two columns share the extra width, and the extra height goes half to the
# picture and names, half to the ignore list and the log. The size is remembered.
$form.MinimumSize = $form.Size; $form.MaximizeBox = $true
function Set-Layout {
    $ew = [Math]::Max(0, $form.ClientSize.Width - 560); $eh = [Math]::Max(0, $form.ClientSize.Height - 620)
    $hw = [Math]::Floor($ew / 2); $hh = [Math]::Floor($eh / 2)
    $colW = 262 + $hw; $col2 = 286 + $hw
    $status.Width = 536 + $ew; $siteLabel.Width = 536 + $ew
    $seesLbl.SetBounds(12, 214, $colW, 18); $preview.SetBounds(12, 234, $colW, 200 + $hh)
    $readsLbl.SetBounds($col2, 214, $colW, 18); $namesBox.SetBounds($col2, 234, $colW, 200 + $hh)
    $ignoreLbl.SetBounds(12, 442 + $hh, $colW, 18); $ignoreBox.SetBounds(12, 462 + $hh, $colW, 118 + $eh - $hh)
    $logLbl.SetBounds($col2, 442 + $hh, $colW, 18); $logBox.SetBounds($col2, 462 + $hh, $colW, 118 + $eh - $hh)
    $namesCheck.SetBounds(12, 588 + $eh, $colW, 22); $blindCheck.SetBounds($col2, 588 + $eh, $colW, 22)
}
if ([int]$script:Settings.Width -ge 560 -and [int]$script:Settings.Height -ge 620) { $form.ClientSize = New-Object System.Drawing.Size([int]$script:Settings.Width, [int]$script:Settings.Height) }
$form.Add_Resize({ Set-Layout })
$form.Add_ResizeEnd({ $script:Settings.Width = $form.ClientSize.Width; $script:Settings.Height = $form.ClientSize.Height; Save-Settings })
Set-Layout

function Write-Log($Text) {
    $logBox.Items.Insert(0, "$(Get-Date -Format HH:mm:ss)  $Text")
    while ($logBox.Items.Count -gt 200) { $logBox.Items.RemoveAt(200) }
}
$OnDark = @{ Black = '#d6e1ea'; Red = '#ff6b6b'; DarkOrange = '#f0a040'; Green = '#5fd38a'; Gray = '#7d8fa0' }
function Get-Ink($Color) { [System.Drawing.ColorTranslator]::FromHtml($(if ($Hosted) { $OnDark[$Color] } else { $Color })) }
# OnGrid's colors, for this window and the ones it opens.
function Set-DarkLook($Window) {
    if (-not $Hosted) { return }
    $back, $field, $line, $ink = '#0b0f14', '#111a24', '#2d3a4a', '#d6e1ea' | ForEach-Object { [System.Drawing.ColorTranslator]::FromHtml($_) }
    $Window.BackColor = $back; $Window.ForeColor = $ink
    foreach ($c in $Window.Controls) {
        if ($c -is [System.Windows.Forms.Button]) { $c.FlatStyle = 'Flat'; $c.FlatAppearance.BorderColor = $line; $c.BackColor = $field }
        elseif ($c -is [System.Windows.Forms.TextBox] -or $c -is [System.Windows.Forms.ListBox] -or $c -is [System.Windows.Forms.NumericUpDown]) { $c.BackColor = $field; $c.ForeColor = $ink; $c.BorderStyle = 'FixedSingle' }
    }
    [LocalWatch.Native]::DarkTitle($Window.Handle)
}
function Set-Status($Text, $Color) { $status.Text = $Text; $status.ForeColor = Get-Ink $Color }

function Test-TelegramLinked { [bool]($script:TgToken -and $script:Settings.TelegramChat) }
# a service gets alerts when it's ticked under Send alerts to (and, for Telegram and Discord, once it's linked)
function Get-ActiveChannels { @($script:Channels | Where-Object { switch ($_.Name) { 'ntfy' { [bool]$script:Settings.UseNtfy } 'Telegram' { [bool]$script:Settings.UseTelegram -and (Test-TelegramLinked) } default { [bool]$script:Settings.UseDiscord -and (Test-DiscordLinked) } } }) }
function Reset-DiscordChannel {
    $ch = $script:Channels[2]
    $ch.Outbox.Clear(); $ch.Sending = $null; $ch.Problem = ''
    Update-Channels
}
function Reset-TelegramChannel {
    $ch = $script:Channels[1]
    $ch.Outbox.Clear(); $ch.Sending = $null; $ch.Problem = ''
    Update-Channels
}
# The title bar shows a phone problem until the next alert gets through.
function Update-Channels {
    $tgBtn.Text = if (Test-TelegramLinked) { 'Telegram: linked' } else { 'Link Telegram' }
    $dcBtn.Text = if (Test-DiscordLinked) { 'Discord: linked' } else { 'Link Discord' }
    $active = @(Get-ActiveChannels)
    $bad = @($active | Where-Object { $_.Problem })
    $why = @($bad | ForEach-Object { "$($_.Name) $($_.Problem)" }) -join '; '
    $form.Text = if (-not $active.Count) { $(if ($script:Settings.UseTelegram -or $script:Settings.UseDiscord) { 'Local Watch - NO PHONE ALERTS: link the services you ticked, or tick ntfy' } else { 'Local Watch - NO PHONE ALERTS: tick ntfy, Telegram or Discord under Send alerts to' }) }
        elseif (-not $bad.Count) { 'Local Watch' } elseif ($bad.Count -eq $active.Count) { "Local Watch - PHONE ALERTS NOT WORKING: $why" } else { "Local Watch - $why" }
    $linkBtn.Enabled = [bool]$script:Settings.UseNtfy; $topicBox.Enabled = [bool]$script:Settings.UseNtfy
}

function Add-Alert($Title, $Body, $Priority = 5, $Tag = 'rotating_light', $Only = '') {
    foreach ($ch in Get-ActiveChannels) {
        if ($Only -and $ch.Name -ne $Only) { continue }
        $item = [pscustomobject]@{ Title = $Title; Body = $Body; Priority = $Priority; Tag = $Tag; Tries = 0; NotBefore = [DateTime]::Now }
        # Pilot alerts jump ahead of waiting wave alerts.
        if ($Priority -eq 5) { $ch.Outbox.Insert(0, $item) } else { $null = $ch.Outbox.Add($item) }
    }
    Step-Outbox
}
function Start-NtfyAlert($Item) {
    $req = New-Object System.Net.Http.HttpRequestMessage('POST', "https://ntfy.sh/$($script:Settings.Topic)")
    $req.Content = New-Object System.Net.Http.StringContent($Item.Body)
    $req.Headers.Add('Title', $Item.Title)
    $req.Headers.Add('Priority', [string]$Item.Priority)
    $req.Headers.Add('Tags', $Item.Tag)
    $script:Http.SendAsync($req)
}
# Final means that trying again cannot help. Wait is the pause before the next try, in seconds.
function Get-SendProblem($Name, $Task) {
    $p = [pscustomobject]@{ Text = ''; Final = $false; Wait = 2 }
    if ($Task.Status -ne 'RanToCompletion') { $p.Text = 'cannot be reached, check internet'; return $p }
    $code = [int]$Task.Result.StatusCode
    # The short reply is already downloaded, so reading it does not wait.
    $reply = $Task.Result.Content.ReadAsStringAsync().Result
    $p.Text = "answered with error $code"
    if ($Name -eq 'ntfy') {
        # ntfy allows 250 free messages a day per internet connection.
        if ($code -eq 429 -and $reply -match '"code":42908\b') { $p.Text = 'daily limit used up'; $p.Final = $true }
        elseif ($code -eq 429) { $p.Text = 'says too many messages at once' }
    } elseif ($Name -eq 'Discord') {
        if ($code -in 401, 403, 404) { $p.Text = 'webhook no longer works (deleted?), link it again'; $p.Final = $true }
        elseif ($code -eq 400) { $p.Text = 'refused the message' ; $p.Final = $true }
        elseif ($code -eq 429) {
            $p.Text = 'says too many messages at once'
            if ($reply -match '"retry_after":\s*([\d.]+)') { $p.Wait = [Math]::Min(60, [int][Math]::Ceiling([double]$Matches[1]) + 1) }
        }
    } else {
        if ($code -in 401, 404) { $p.Text = 'token no longer works, link it again'; $p.Final = $true }
        elseif ($code -eq 403) { $p.Text = 'bot is blocked, unblock it in Telegram'; $p.Final = $true }
        elseif ($code -eq 400) { $p.Text = 'chat was not found, link it again'; $p.Final = $true }
        elseif ($code -eq 429) {
            $p.Text = 'says too many messages at once'
            if ($reply -match '"retry_after":(\d+)') { $p.Wait = [Math]::Min(60, [int]$Matches[1] + 1) }
        }
    }
    $p
}
# Sends in the background so a slow connection never pauses the watching.
function Step-Outbox { foreach ($ch in Get-ActiveChannels) { Step-Channel $ch } }
function Step-Channel($ch) {
    if ($ch.Sending) {
        $task = $ch.Sending.Task
        if (-not $task.IsCompleted) { return }
        $item = $ch.Sending.Item
        $ch.Sending = $null
        if (($task.Status -eq 'RanToCompletion') -and $task.Result.IsSuccessStatusCode) {
            Write-Log "$($ch.Name) alert sent"
            $ch.Problem = ''
        } else {
            $p = Get-SendProblem $ch.Name $task
            if (-not $p.Final -and $item.Tries -lt 5) {
                Write-Log "$($ch.Name) $($p.Text), retrying"
                $item.NotBefore = [DateTime]::Now.AddSeconds($p.Wait)
                $ch.Outbox.Insert(0, $item)
            } else {
                Write-Log "ALERT FAILED - $($ch.Name) $($p.Text)"
                $ch.Problem = $p.Text
                # Sound the PC only when no service is getting through.
                if (-not @(Get-ActiveChannels | Where-Object { -not $_.Problem }).Count) { [System.Media.SystemSounds]::Hand.Play() }
            }
        }
        Update-Channels
    }
    if ($ch.Outbox.Count -eq 0 -or $ch.Outbox[0].NotBefore -gt [DateTime]::Now) { return }
    $next = $ch.Outbox[0]; $ch.Outbox.RemoveAt(0)
    $next.Tries++
    $task = switch ($ch.Name) { 'ntfy' { Start-NtfyAlert $next } 'Telegram' { Start-TelegramAlert $next } default { Start-DiscordAlert $next } }
    $ch.Sending = [pscustomobject]@{ Task = $task; Item = $next }
}
function Get-Region($r = $script:Settings.Region) {
    if ($r) { New-Object System.Drawing.Rectangle([int]$r.X, [int]$r.Y, [int]$r.W, [int]$r.H) }
}
function Read-Now {
    $img = [LocalWatch.Imaging]::Capture((Get-Region))
    $old = $preview.Image; $preview.Image = $img
    if ($old) { $old.Dispose() }
    $read = Read-PilotList $img
    $lines = @(for ($i = 0; $i -lt $read.Names.Count; $i++) { "[$($read.Colors[$i])] $($read.Names[$i])" })
    if ((@($namesBox.Items) -join '|') -ne ($lines -join '|')) {
        $namesBox.Items.Clear()
        foreach ($n in $lines) { $null = $namesBox.Items.Add($n) }
    }
    $read
}
function Read-SiteNow {
    $img = [LocalWatch.Imaging]::Capture((Get-Region $script:Settings.SiteRegion))
    try { Read-SitePanel $img } finally { $img.Dispose() }
}
function Set-SiteLabel($Text, $Color) { $siteLabel.Text = $Text; $siteLabel.ForeColor = Get-Ink $Color }
function Format-Left($s) { if ($s.Left -lt 0) { 'hostile count not readable' } else { "$($s.Left) of $($s.Total) hostiles left" } }
function Format-Site($s) { "Wave $($s.Wave) of $($s.Waves), $(Format-Left $s)" }
function Step-Site {
    if (-not $script:Settings.SiteRegion -or -not $siteCheck.Checked) { return }
    try { $s = Read-SiteNow } catch { $s = $null }
    # When Local is hidden too, the screen is covered, so a missing panel says nothing about the site.
    if (-not $s -and $script:Detector.ReadFailing) { Set-SiteLabel 'Waves: cannot see the screen' 'Red'; $script:Site.Pause([DateTime]::Now); return }
    if ($s -and $s.Wave -lt 1) { Set-SiteLabel 'Waves: panel is visible but the wave number is not readable' 'DarkOrange'; $script:Site.Pause([DateTime]::Now); return }
    $script:Site.StallSeconds = 60 * [int]$stallBox.Value
    $reading = if ($s) { [int[]]@($s.Wave, $s.Waves, $s.Left, $s.Total) } else { $null }
    foreach ($e in $script:Site.Update($reading, [DateTime]::Now)) {
        $t = $script:Site
        switch ($e) {
            'wave' { $title = "Wave $($t.Wave) of $($t.Waves)"; $body = Format-Left $t; $tag = 'bell' }
            'finished' { $title = 'Site finished'; $body = "All $($t.Waves) waves done"; $tag = 'white_check_mark' }
            'stalled' { $title = 'Site stalled'; $body = "No change for $([int]$stallBox.Value) min. $(Format-Site $t)"; $tag = 'warning' }
            'gone' { $title = 'Wave panel gone'; $body = "Last seen: $(Format-Site $t)"; $tag = 'warning' }
        }
        Write-Log "$title - $body"
        [System.Media.SystemSounds]::Asterisk.Play()
        if ($e -ne 'gone' -or $blindCheck.Checked) { Add-Alert $title $body 4 $tag }
    }
    if ($s) { Set-SiteLabel (Format-Site $s) $(if ($script:Site.Stalled) { 'DarkOrange' } else { 'Green' }) }
    else { Set-SiteLabel 'Waves: no wave panel readable right now' 'DarkOrange' }
}
# Tells OnGrid whether Local Watch is guarding, so it does not restart itself for an update meanwhile.
# OnGrid speaks a warning and rings your system on its map; it hears this as one line: hostile {json}
function Send-HostHostile($Arrived) {
    if (-not $Hosted) { return }
    $msg = @{ names = @($Arrived | ForEach-Object { [string]$_.Name }); colors = @($Arrived | ForEach-Object { [string]$_.Color }) } | ConvertTo-Json -Compress
    try { [Console]::Out.WriteLine("hostile $msg"); [Console]::Out.Flush() } catch { }
}
function Send-HostClear { if ($Hosted) { try { [Console]::Out.WriteLine('clear'); [Console]::Out.Flush() } catch { } } }
function Send-HostState {
    if (-not $Hosted) { return }
    try { [Console]::Out.WriteLine($(if ($script:Watching) { 'watching' } else { 'stopped' })); [Console]::Out.Flush() } catch { }
}
function Stop-Watching($Why) {
    $script:Watching = $false
    [LocalWatch.Native]::KeepAwake($false)
    $startBtn.Text = 'Start watching'
    Send-HostState
    Set-Status $Why 'Black'
}
function Step-Watch {
    try { $read = Read-Now } catch {
        # The lock screen, for one, blocks screen reading. Treat it as seeing nothing.
        $read = [pscustomobject]@{ Names = [string[]]@(); Colors = [string[]]@(); BoxRoom = $true; Full = $false }
    }
    $script:Detector.ReadFailing = $read.Names.Count -eq 0
    $arrived = $script:Detector.Update($read.Names, $read.Colors, [DateTime]::Now)
    foreach ($m in $script:Detector.Misreads) { Write-Log "Not new, a misread name: $m" }
    if ($arrived.Count -gt 0) {
        $who = @($arrived | ForEach-Object { "$($_.Color.ToUpper()): $($_.Name)" }) -join ', '
        Write-Log "NEW: $who"
        [System.Media.SystemSounds]::Exclamation.Play()
        $body = if ($namesCheck.Checked) { $who } else { @($arrived | Group-Object Color | ForEach-Object { "$($_.Count) $($_.Name)" }) -join ', ' }
        Add-Alert 'New in Local' $body
        Send-HostHostile $arrived
    }
    if ($script:Detector.Blind) {
        Set-Status 'CANNOT SEE LOCAL. Uncover the list or pick the area again.' 'Red'
        if (-not $script:BlindSent) {
            $script:BlindSent = $true
            Write-Log 'Lost sight of Local'
            [System.Media.SystemSounds]::Hand.Play()
            if ($blindCheck.Checked) { Add-Alert 'Local Watch cannot see Local' 'You are not covered until the list is visible again.' }
        }
    } else {
        if ($script:BlindSent -and $read.Names.Count -gt 0) { $script:BlindSent = $false; Write-Log 'Can see Local again' }
        if (-not $script:Detector.Ready) { Set-Status 'Learning who is here...' 'DarkOrange' }
        elseif (-not $read.BoxRoom) { Set-Status 'CANNOT SEE THE COLORED BOXES, so nothing will alert. Pick the area again and include them.' 'Red' }
        # You have no standing box next to your own name, so one row without a clear box (read as no box or as unclear) is you.
        elseif (@($read.Colors | Where-Object { $_ -eq 'none' -or $_ -eq 'unclear' }).Count -gt 1) {
            $odd = @($read.Colors | Where-Object { $_ -eq 'none' -or $_ -eq 'unclear' }).Count - 1
            Set-Status "Watching, but $odd pilot$(if ($odd -gt 1) { 's have' } else { ' has' }) no clear box besides you. $(if ($odd -gt 1) { 'Those' } else { 'That one' }) will not alert." 'DarkOrange' }
        elseif ($read.Full) { Set-Status 'Watching, but the list reaches the bottom of the area. Names below it are missed.' 'DarkOrange' }
        else {
            $bad = @($read.Colors | Where-Object { [LocalWatch.Boxes]::IsThreat($_) }).Count
            Set-Status "Watching. $($read.Names.Count) in Local, $bad grey, orange, yellow or red." 'Green'
        }
    }
}

function Get-PhoneLink([bool]$Android) {
    if ($Android) { "ntfy://ntfy.sh/$($script:Settings.Topic)?display=Local+Watch" } else { "https://ntfy.sh/$($script:Settings.Topic)" }
}
function New-LinkWindow {
    $w = New-Object System.Windows.Forms.Form
    $w.Text = 'Link your phone'; $w.ClientSize = '380,520'; $w.Font = $form.Font
    $w.FormBorderStyle = 'FixedDialog'; $w.MaximizeBox = $false; $w.MinimizeBox = $false; $w.StartPosition = 'CenterParent'
    $android = New-Object System.Windows.Forms.RadioButton
    $android.Text = 'Android'; $android.SetBounds(100, 12, 90, 24)
    $iphone = New-Object System.Windows.Forms.RadioButton
    $iphone.Text = 'iPhone'; $iphone.SetBounds(200, 12, 90, 24)
    $script:LinkPic = New-Object System.Windows.Forms.PictureBox
    $script:LinkPic.SetBounds(20, 44, 340, 340); $script:LinkPic.SizeMode = 'CenterImage'; $script:LinkPic.BackColor = 'White'
    $script:LinkHelp = New-Object System.Windows.Forms.Label
    $script:LinkHelp.SetBounds(20, 396, 340, 112)
    $w.Controls.AddRange(@($android, $iphone, $script:LinkPic, $script:LinkHelp))
    $android.Add_CheckedChanged({
        $isAndroid = $this.Checked
        $old = $script:LinkPic.Image
        $script:LinkPic.Image = [LocalWatch.Qr]::Draw((Get-PhoneLink $isAndroid), 7)
        if ($old) { $old.Dispose() }
        $script:LinkHelp.Text = if ($isAndroid) {
            "1. Install the ntfy app first.`r`n2. Scan this with your camera and tap the link. ntfy opens and subscribes.`r`n3. Close this window and press Test phone.`r`n`r`nKeep this code private: it gives access to your alerts."
        } else {
            "1. Install the ntfy app first.`r`n2. Scan this and open the page. Copy the part of its address starting with lw-.`r`n3. In the ntfy app, tap + and paste it as the topic.`r`n4. Close this window and press Test phone.`r`n`r`nKeep this code private: it gives access to your alerts."
        }
    })
    $android.Checked = $true
    $w
}
$linkBtn.Add_Click({ $w = New-LinkWindow; Set-DarkLook $w; $null = $w.ShowDialog($form); $script:LinkPic.Image.Dispose(); $w.Dispose() })

$tgBtn.Add_Click({ $w = New-TelegramWindow; Set-DarkLook $w; $null = $w.ShowDialog($form); Close-TelegramWindow $w
    if ((Test-TelegramLinked) -and -not $tgCheck.Checked) { $tgCheck.Checked = $true } # just linked: send to it
    Update-Channels })
Update-Channels

function Select-Area {
    if ($script:Watching) { Stop-Watching 'Stopped.' }
    $form.Hide(); Start-Sleep -Milliseconds 200
    $picker = New-Object LocalWatch.RegionPicker
    $ok = $picker.ShowDialog() -eq 'OK'; $r = $picker.Picked; $picker.Dispose()
    Start-Sleep -Milliseconds 200
    if ($ok) { [pscustomobject]@{ X = $r.X; Y = $r.Y; W = $r.Width; H = $r.Height } }
}
$sitePickBtn.Add_Click({
    $area = Select-Area
    if ($area) {
        $script:Settings.SiteRegion = $area; $siteCheck.Checked = $true; Save-Settings
        try { $s = Read-SiteNow } catch { $s = $null }
        if ($s -and $s.Wave -ge 1 -and $s.Left -ge 0) { Set-SiteLabel "Reads: $(Format-Site $s)" 'Green' }
        else { Set-SiteLabel 'Could not read the waves. Include the labels and the numbers, such as 1/6.' 'Red' }
    }
    $form.Show(); $form.Activate()
})
$pickBtn.Add_Click({
    $area = Select-Area
    if ($area) {
        $script:Settings.Region = $area
        Save-Settings
        try { 
            if ((Read-Now).BoxRoom) { Set-Status 'Check that the names and colors below are right, then press Start.' 'Black' }
            else { Set-Status 'The colored boxes are cut off. Pick again and include them.' 'Red' }
        }
        catch { Set-Status $_.Exception.Message 'Red' }
    }
    $form.Show(); $form.Activate()
})
$startBtn.Add_Click({
    if ($script:Watching) { Stop-Watching 'Stopped.'; return }
    if (-not $script:Settings.Region) { Set-Status 'Pick the Local list area first.' 'Red'; return }
    $script:Detector.Reset(); $script:BlindSent = $false; $script:Site.Reset()
    $script:Watching = $true
    [LocalWatch.Native]::KeepAwake($true)
    $startBtn.Text = 'Stop watching'
    Send-HostState
    Write-Log 'Started'
})
$resetBtn.Add_Click({ $script:Detector.Reset(); Write-Log 'Accepted everyone in Local'; Send-HostClear })
# ticking or unticking a service: save it, and drop anything still waiting to go to a service that's now off
function Set-Service($Name, [bool]$On) {
    switch ($Name) { 'ntfy' { $script:Settings.UseNtfy = $On } 'Telegram' { $script:Settings.UseTelegram = $On } default { $script:Settings.UseDiscord = $On } }
    Save-Settings
    $ch = @($script:Channels | Where-Object { $_.Name -eq $Name })[0]
    if (-not $On) { $ch.Outbox.Clear(); $ch.Sending = $null; $ch.Problem = '' }
    Write-Log "$Name alerts $(if ($On) { 'on' } else { 'off' })"
    Update-Channels
}
$ntfyCheck.Add_CheckedChanged({ Set-Service 'ntfy' $ntfyCheck.Checked })
$tgCheck.Add_CheckedChanged({ Set-Service 'Telegram' $tgCheck.Checked })
$dcCheck.Add_CheckedChanged({ Set-Service 'Discord' $dcCheck.Checked })
$dcBtn.Add_Click({ $w = New-DiscordWindow; Set-DarkLook $w; $null = $w.ShowDialog($form); $w.Dispose()
    if ((Test-DiscordLinked) -and -not $dcCheck.Checked) { $dcCheck.Checked = $true } # just linked: send to it
    Update-Channels })
$testBtn.Add_Click({ Write-Log 'Sending test'; Add-Alert 'Local Watch test' 'If this made a sound, alerts work.' })
$applyIgnore = {
    $list = @($ignoreBox.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $script:Settings.Ignore = $list
    $script:Detector.Ignore.Clear()
    foreach ($n in $list) { $script:Detector.Ignore.Add($n) }
}
$ignoreBox.Add_TextChanged($applyIgnore)
& $applyIgnore
$siteCheck.Add_CheckedChanged({ $script:Settings.SiteAlerts = $siteCheck.Checked; $script:Site.Reset(); if (-not $siteCheck.Checked) { Set-SiteLabel 'Waves: off' 'Gray' } })
$stallBox.Add_ValueChanged({ $script:Settings.StallMinutes = [int]$stallBox.Value })
Set-SiteLabel $(if ($script:Settings.SiteRegion) { 'Waves: ready' } else { 'Waves: not set up. Pick the wave panel area to turn this on.' }) 'Gray'
$blindCheck.Add_CheckedChanged({ $script:Settings.BlindAlert = $blindCheck.Checked })
$namesCheck.Add_CheckedChanged({ $script:Settings.SendNames = $namesCheck.Checked })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({
    # One bad scan must not silently end the watching.
    try { if ($script:Watching) { Step-Watch; Step-Site }; Step-Outbox } catch { Write-Log "Error: $($_.Exception.Message)" }
})
$timer.Start()
$form.Add_FormClosing({ $timer.Stop(); [LocalWatch.Native]::KeepAwake($false); Save-Settings })

Set-DarkLook $form
if ($Hosted) {
    $icon = Join-Path $PSScriptRoot 'icon.png'
    if (Test-Path $icon) { $form.Icon = [System.Drawing.Icon]::FromHandle((New-Object System.Drawing.Bitmap $icon).GetHicon()) }
    # OnGrid starts this program hidden to avoid a console flash, and Windows then hides the first window as well.
    $form.Add_Shown({ [LocalWatch.Native]::Reveal($form.Handle); $form.Activate() })
    # OnGrid writes "show" or "close". When OnGrid is gone the input ends, and Local Watch closes too.
    $script:HostIn = [Console]::OpenStandardInput(); $script:HostBuf = New-Object byte[] 256
    $script:HostRead = if (-not $SmokeTest) { $script:HostIn.ReadAsync($script:HostBuf, 0, 256) }
    $hostTimer = New-Object System.Windows.Forms.Timer
    $hostTimer.Interval = 200
    $hostTimer.Add_Tick({
        if (-not $script:HostRead -or -not $script:HostRead.IsCompleted) { return }
        $n = if ($script:HostRead.Status -eq 'RanToCompletion') { $script:HostRead.Result } else { 0 }
        $said = [Text.Encoding]::ASCII.GetString($script:HostBuf, 0, $n)
        if ($n -eq 0 -or $said -match 'close') { $hostTimer.Stop(); $form.Close(); return }
        $script:HostRead = $script:HostIn.ReadAsync($script:HostBuf, 0, 256)
        if ($said -match 'show') { if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }; $form.Show(); $form.Activate() }
    })
    if (-not $SmokeTest) { $hostTimer.Start() }
}

if ($SmokeTest) { return }
[System.Windows.Forms.Application]::Run($form)
