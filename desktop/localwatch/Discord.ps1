# Discord alerts: posting to a channel through a webhook the user makes in Discord, and the window that links it.
# Anyone who has the webhook address can post to that channel, so it is saved protected (like the Telegram token) and
# never logged or shown in an error.

function Test-DiscordHook([string]$Url) { $Url -match '^https://(?:(?:ptb|canary)\.)?discord(?:app)?\.com/api/webhooks/\d+/[\w-]+/?$' }
function Test-DiscordLinked { [bool]$script:DcHook }
function Start-DiscordAlert($Item) {
    $icon = [char]::ConvertFromUtf32($(if ($script:TgIcons[$Item.Tag]) { $script:TgIcons[$Item.Tag] } else { 0x1F514 }))
    $text = "$icon **$($Item.Title)**`n$($Item.Body)"
    if ($text.Length -gt 1900) { $text = $text.Substring(0, 1900) + '...' }
    # mentions in the text (an @everyone in a pilot's name, say) never ping anyone
    $json = @{ username = 'Local Watch'; content = $text; allowed_mentions = @{ parse = @() } } | ConvertTo-Json -Compress -Depth 4
    $req = New-Object System.Net.Http.HttpRequestMessage('POST', $script:DcHook)
    $req.Content = New-Object System.Net.Http.StringContent($json, [Text.Encoding]::UTF8, 'application/json')
    $script:Http.SendAsync($req)
}

# The window: paste the webhook address, then a test message goes to the channel.
function New-DiscordWindow {
    $w = New-Object System.Windows.Forms.Form
    $w.Text = 'Link Discord'; $w.ClientSize = '460,250'; $w.FormBorderStyle = 'FixedDialog'; $w.MaximizeBox = $false; $w.MinimizeBox = $false
    $w.StartPosition = 'CenterParent'; $w.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $t = New-Object System.Windows.Forms.Label; $t.SetBounds(12, 10, 436, 112)
    $t.Text = "1. In Discord, open the settings of the channel (or a private server just for you) where alerts should go.`r`n2. Integrations, Webhooks, New Webhook, then Copy Webhook URL.`r`n3. Paste it below and press Link. A test message goes to that channel.`r`n4. Turn on notifications for that channel in the Discord app on your phone.`r`n`r`nKeep the address private: anyone who has it can post in that channel."
    # kept in the script's scope (like the Telegram window), so the button handlers can reach them
    $script:DcBox = New-Object System.Windows.Forms.TextBox; $script:DcBox.SetBounds(12, 128, 436, 24); $script:DcBox.UseSystemPasswordChar = $true
    $script:DcNote = New-Object System.Windows.Forms.Label; $script:DcNote.SetBounds(12, 158, 436, 36)
    $script:DcNote.Text = if (Test-DiscordLinked) { 'Discord is linked. Paste an address only to use a different channel.' } else { 'Not linked yet.' }
    $link = New-Object System.Windows.Forms.Button; $link.Text = 'Link'; $link.SetBounds(12, 206, 100, 30)
    $script:DcOff = New-Object System.Windows.Forms.Button; $script:DcOff.Text = 'Turn off Discord'; $script:DcOff.SetBounds(118, 206, 140, 30); $script:DcOff.Enabled = Test-DiscordLinked
    $close = New-Object System.Windows.Forms.Button; $close.Text = 'Close'; $close.SetBounds(348, 206, 100, 30); $close.DialogResult = 'Cancel'
    $w.Controls.AddRange(@($t, $script:DcBox, $script:DcNote, $link, $script:DcOff, $close)); $w.CancelButton = $close
    $link.Add_Click({
        $url = $script:DcBox.Text.Trim()
        if (-not (Test-DiscordHook $url)) { $script:DcNote.Text = 'That is not a Discord webhook address. It starts with https://discord.com/api/webhooks/'; return }
        $script:DcHook = $url; $script:Settings.DiscordHook = Protect-Token $url; $script:Settings.UseDiscord = $true; Save-Settings
        $script:DcBox.Text = ''; $script:DcOff.Enabled = $true
        $script:DcNote.Text = 'Linked. A test message is on its way to that channel.'
        Reset-DiscordChannel
        Add-Alert 'Local Watch is linked' 'Alerts will come to this channel.' 3 'white_check_mark' 'Discord'
    })
    $script:DcOff.Add_Click({
        $script:DcHook = ''; $script:Settings.DiscordHook = ''; Save-Settings
        $script:DcOff.Enabled = $false; $script:DcNote.Text = 'Discord is turned off.'
        Reset-DiscordChannel
    })
    $w
}
