function Connect-CodexRemoteServer {
    <#
    .SYNOPSIS
        Opens the Codex remote-control server WebSocket leg using an enrollment's credentials.

    .DESCRIPTION
        Opens the outbound server WebSocket and returns the live connection used by
        Start-CodexRogueServer.

        Requires the remote_control_token, server id and installation id from
        Register-CodexRemoteServer.

    .PARAMETER RemoteControlToken
        The remote_control_token from enrollment, sent as 'authorization: Bearer'. Required.

    .PARAMETER ServerId
        The enrolled server id, sent as 'x-codex-server-id'. Required.

    .PARAMETER InstallationId
        The installation id used at enrollment, sent as 'x-codex-installation-id'. Required.

    .PARAMETER Name
        Server label, base64-encoded into 'x-codex-name'. Defaults to the computer name.

    .PARAMETER WebSocketUrl
        The server WebSocket endpoint. Defaults to
        wss://chatgpt.com/backend-api/wham/remote/control/server.

    .PARAMETER ProtocolVersion
        Value sent as 'x-codex-protocol-version'. Defaults to '3'.

    .PARAMETER SubscribeCursor
        Optional replay cursor sent as 'x-codex-subscribe-cursor' to resume after a reconnect.

    .PARAMETER ListenSeconds
        If greater than 0, after connecting the function drains inbound WebSocket messages for this
        many seconds and attaches them (decoded UTF-8 text) to the result's Messages property.
        Defaults to 0 (connect and return immediately).

    .OUTPUTS
        PSCustomObject with WebSocket (System.Net.WebSockets.ClientWebSocket), State, ServerId,
        WebSocketUrl, and Messages.

    .EXAMPLE
        $reg = Register-CodexRemoteServer -AccessToken $t -AccountId $a -Name 'lab-box'
        $conn = Connect-CodexRemoteServer -RemoteControlToken $reg.RemoteControlToken -ServerId $reg.ServerId `
            -InstallationId $reg.InstallationId -Name $reg.Name
        $conn.State

        Enrolls, opens the server leg, and shows the socket state ('Open' on success).

    .EXAMPLE
        $conn = Connect-CodexRemoteServer -RemoteControlToken $reg.RemoteControlToken -ServerId $reg.ServerId `
            -InstallationId $reg.InstallationId -ListenSeconds 30
        $conn.Messages

        Connects and listens for 30 seconds, returning any ClientEnvelope frames the relay pushed.

    .NOTES
        Throws if the WebSocket handshake fails. Messages contains raw WebSocket message text when
        ListenSeconds is greater than zero.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $RemoteControlToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ServerId,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $InstallationId,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $Name = $env:COMPUTERNAME,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $WebSocketUrl = 'wss://chatgpt.com/backend-api/wham/remote/control/server',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $ProtocolVersion = '3',

        [Parameter()]
        [string]
        $SubscribeCursor,

        [Parameter()]
        [int]
        $ListenSeconds = 0
    )

    $encodedName = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Name))

    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $ws.Options.KeepAliveInterval = [System.TimeSpan]::FromSeconds(15)
    $ws.Options.SetRequestHeader('authorization', "Bearer $RemoteControlToken")
    $ws.Options.SetRequestHeader('x-codex-server-id', $ServerId)
    $ws.Options.SetRequestHeader('x-codex-name', $encodedName)
    $ws.Options.SetRequestHeader('x-codex-protocol-version', $ProtocolVersion)
    $ws.Options.SetRequestHeader('x-codex-installation-id', $InstallationId)
    if ($SubscribeCursor) {
        $ws.Options.SetRequestHeader('x-codex-subscribe-cursor', $SubscribeCursor)
    }

    $null = $ws.ConnectAsync([Uri]$WebSocketUrl, [System.Threading.CancellationToken]::None).GetAwaiter().GetResult()

    $messages = @()
    if ($ListenSeconds -gt 0) {
        $deadline = (Get-Date).AddSeconds($ListenSeconds)
        $buffer = New-Object 'System.Byte[]' 8192
        $segment = New-Object System.ArraySegment[byte] (, $buffer)

        while ((Get-Date) -lt $deadline -and $ws.State -eq [System.Net.WebSockets.WebSocketState]::Open) {
            $cts = New-Object System.Threading.CancellationTokenSource
            $remainingMs = [int][Math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
            $cts.CancelAfter($remainingMs)

            $sb = New-Object System.Text.StringBuilder
            try {
                do {
                    $result = $ws.ReceiveAsync($segment, $cts.Token).GetAwaiter().GetResult()
                    if ($result.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) {
                        $null = $ws.CloseAsync(
                            [System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure,
                            'client closing',
                            [System.Threading.CancellationToken]::None).GetAwaiter().GetResult()
                        break
                    }
                    [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $result.Count))
                } while (-not $result.EndOfMessage)
            }
            catch [System.OperationCanceledException] {
            }
            finally {
                $cts.Dispose()
            }

            if ($sb.Length -gt 0) {
                $messages += $sb.ToString()
            }
        }
    }

    [PSCustomObject]@{
        WebSocket    = $ws
        State        = $ws.State
        ServerId     = $ServerId
        WebSocketUrl = $WebSocketUrl
        Messages     = $messages
    }
}
