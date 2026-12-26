# Telegram alerts: sending through the user's own bot, and the window that links it.
# The bot token is part of every web address used here, so never log an address or a raw error.
Add-Type -AssemblyName System.Security

$script:TgApi = 'https://api.telegram.org'
$script:TgIcons = @{ rotating_light = 0x1F6A8; bell = 0x1F514; white_check_mark = 0x2705; warning = 0x26A0 }

# The saved token can only be read by the same Windows account on the same PC.
function Protect-Token([string]$Token) {
    [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Token), $null, 'CurrentUser'))
}
function Unprotect-Token([string]$Saved) {
    if (-not $Saved) { return '' }
    try { [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Saved), $null, 'CurrentUser')) } catch { '' }
}

function Start-TelegramCall($Token, $Method, $Fields) {
    $pairs = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    foreach ($k in $Fields.Keys) { $pairs[$k] = [string]$Fields[$k] }
    $script:Http.PostAsync("$script:TgApi/bot$Token/$Method", (New-Object System.Net.Http.FormUrlEncodedContent($pairs)))
}
function Start-TelegramAlert($Item) {
    $icon = [char]::ConvertFromUtf32($(if ($script:TgIcons[$Item.Tag]) { $script:TgIcons[$Item.Tag] } else { 0x1F514 }))
    Start-TelegramCall $script:TgToken 'sendMessage' @{
        chat_id = $script:Settings.TelegramChat; text = "$icon $($Item.Title)`n$($Item.Body)"; disable_web_page_preview = 'true'
    }
}
# Reads a finished call. Code 0 means Telegram could not be reached.
function Read-TelegramReply($Task) {
    if ($Task.Status -ne 'RanToCompletion') { return [pscustomobject]@{ Code = 0; Data = $null } }
    $data = try { $Task.Result.Content.ReadAsStringAsync().Result | ConvertFrom-Json } catch { $null }
    [pscustomobject]@{ Code = [int]$Task.Result.StatusCode; Data = $data }
}

# Linking: check the token, then wait for the user to press Start with this window's one-time code.
# The code stops a stranger who finds the bot from receiving the alerts.
function Start-TelegramLink([string]$Token) {
    $script:TgLink = [pscustomobject]@{
        Token = $Token.Trim(); User = ''; Code = [guid]::NewGuid().ToString('N').Substring(0, 16); Offset = [long]0
        Phase = 'check'; Task = $null; NextTry = [DateTime]::Now; Message = 'Checking the token...'
    }
    if ($script:TgLink.Token -notmatch '^\d{5,}:[A-Za-z0-9_-]{30,}$') {
        $script:TgLink.Phase = 'failed'
        $script:TgLink.Message = 'That does not look like a bot token. Copy the whole line of numbers and letters that BotFather sent, including the colon.'
    }
}
function Get-TelegramLinkUrl { "https://t.me/$($script:TgLink.User)?start=$($script:TgLink.Code)" }
function Step-TelegramLink {
    $l = $script:TgLink
    if (-not $l -or $l.Phase -notin 'check', 'wait') { return }
    if (-not $l.Task) {
        if ([DateTime]::Now -lt $l.NextTry) { return }
        $l.Task = if ($l.Phase -eq 'check') { Start-TelegramCall $l.Token 'getMe' @{} } else { Start-TelegramCall $l.Token 'getUpdates' @{ offset = $l.Offset; timeout = 0 } }
        return
    }
    if (-not $l.Task.IsCompleted) { return }
    $r = Read-TelegramReply $l.Task
    $l.Task = $null; $l.NextTry = [DateTime]::Now.AddSeconds(2)
    if ($r.Code -in 401, 404) { $l.Phase = 'failed'; $l.Message = 'Telegram does not accept that token. Copy it from BotFather again.'; return }
    if ($r.Code -eq 409) { $l.Phase = 'failed'; $l.Message = 'Another program is using this bot. Make a new bot just for Local Watch.'; return }
    if ($r.Code -ne 200 -or -not $r.Data) { $l.Message = 'Cannot reach Telegram right now. Still trying...'; return }
    if ($l.Phase -eq 'check') {
        $l.User = $r.Data.result.username; $l.Phase = 'wait'
    } else {
        foreach ($u in @($r.Data.result)) {
            if (-not $u) { continue }
            $l.Offset = [long]$u.update_id + 1
            if ($u.message.chat.type -eq 'private' -and $u.message.text -ceq "/start $($l.Code)") {
                $script:Settings.TelegramToken = Protect-Token $l.Token
                $script:Settings.TelegramChat = [string]$u.message.chat.id
                $script:TgToken = $l.Token
                $l.Phase = 'done'; $l.Message = 'Linked. A test message is on its way to your Telegram.'
                return
            }
        }
    }
    $l.Message = "Token works. Now scan the code with your phone, or press Open Telegram, then press START in the chat with @$($l.User). Waiting for you..."
}

function New-TelegramWindow {
    $w = New-Object System.Windows.Forms.Form
    $w.Text = 'Link Telegram'; $w.ClientSize = '420,610'; $w.Font = $form.Font
    $w.FormBorderStyle = 'FixedDialog'; $w.MaximizeBox = $false; $w.MinimizeBox = $false; $w.StartPosition = 'CenterParent'
    $help = New-Object System.Windows.Forms.Label
    $help.SetBounds(20, 12, 380, 78)
    $help.Text = "1. In Telegram, message @BotFather and send /newbot. Follow its steps.`r`n2. Paste the token it gives you here and press Connect.`r`nKeep the token private: anyone who has it controls the bot."
    $script:TgBox = New-Object System.Windows.Forms.TextBox
    $script:TgBox.SetBounds(20, 94, 280, 24); $script:TgBox.UseSystemPasswordChar = $true
    $connect = New-Object System.Windows.Forms.Button
    $connect.Text = 'Connect'; $connect.SetBounds(310, 92, 90, 28)
    $script:TgText = New-Object System.Windows.Forms.Label
    $script:TgText.SetBounds(20, 128, 380, 72)
    $script:TgText.Text = if (Test-TelegramLinked) { 'Telegram is linked. Paste a token only if you want to link a different bot.' } else { 'Not linked yet.' }
    $script:TgPic = New-Object System.Windows.Forms.PictureBox
    $script:TgPic.SetBounds(40, 206, 340, 340); $script:TgPic.SizeMode = 'CenterImage'; $script:TgPic.BackColor = 'White'
    $script:TgOpen = New-Object System.Windows.Forms.Button
    $script:TgOpen.Text = 'Open Telegram on this PC'; $script:TgOpen.SetBounds(20, 562, 190, 30); $script:TgOpen.Enabled = $false
    $script:TgOff = New-Object System.Windows.Forms.Button
    $script:TgOff.Text = 'Turn off Telegram'; $script:TgOff.SetBounds(220, 562, 180, 30); $script:TgOff.Enabled = Test-TelegramLinked
    $w.Controls.AddRange(@($help, $script:TgBox, $connect, $script:TgText, $script:TgPic, $script:TgOpen, $script:TgOff))
    $w.AcceptButton = $connect
    $script:TgLink = $null
    $connect.Add_Click({ Start-TelegramLink $script:TgBox.Text; Update-TelegramWindow })
    $script:TgOpen.Add_Click({ Start-Process (Get-TelegramLinkUrl) })
    $script:TgOff.Add_Click({
        $script:Settings.TelegramToken = ''; $script:Settings.TelegramChat = ''; $script:TgToken = ''; $script:TgLink = $null
        Save-Settings; Reset-TelegramChannel; Write-Log 'Telegram turned off'
        $script:TgText.Text = 'Telegram is off.'; $script:TgOff.Enabled = $false; Clear-TelegramCode
    })
    $script:TgTimer = New-Object System.Windows.Forms.Timer
    $script:TgTimer.Interval = 300
    $script:TgTimer.Add_Tick({
        try {
            $before = if ($script:TgLink) { $script:TgLink.Phase }
            Step-TelegramLink
            Update-TelegramWindow
            if ($before -eq 'wait' -and $script:TgLink.Phase -eq 'done') {
                Save-Settings; Reset-TelegramChannel; Write-Log 'Telegram linked'
                Add-Alert 'Local Watch is linked' 'Alerts will also arrive here.' 5 'white_check_mark' 'Telegram'
            }
        } catch { $script:TgText.Text = 'Something went wrong. Press Connect to try again.' }
    })
    $script:TgTimer.Start()
    $w
}
function Clear-TelegramCode {
    $script:TgOpen.Enabled = $false
    if ($script:TgPic.Image) { $script:TgPic.Image.Dispose(); $script:TgPic.Image = $null }
}
function Update-TelegramWindow {
    $l = $script:TgLink
    if (-not $l) { return }
    if ($script:TgText.Text -ne $l.Message) { $script:TgText.Text = $l.Message }
    if ($l.Phase -eq 'wait') {
        if (-not $script:TgPic.Image) { $script:TgPic.Image = [LocalWatch.Qr]::Draw((Get-TelegramLinkUrl), 7); $script:TgOpen.Enabled = $true }
    } else { Clear-TelegramCode }
    if ($l.Phase -eq 'done') { $script:TgBox.Text = ''; $script:TgOff.Enabled = $true }
}
function Close-TelegramWindow($Window) {
    $script:TgTimer.Stop(); $script:TgTimer.Dispose()
    Clear-TelegramCode; $script:TgLink = $null; $Window.Dispose()
}
