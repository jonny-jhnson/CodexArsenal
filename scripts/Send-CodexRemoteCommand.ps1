function Send-CodexRemoteCommand {
    <#
    .SYNOPSIS
        Sends a custom JSON-RPC command to the paired rogue server and returns its reply.

    .DESCRIPTION
        Wraps a JSON-RPC 2.0 request in a remote-control ClientEnvelope and sends it over the
        controller WebSocket opened by Connect-CodexRemoteController. It reads ServerEnvelope frames
        until the matching rogue-server reply arrives or the timeout elapses, including chunk
        reassembly and relay error normalization.

        Per-stream sequence counters and the connection RequestId counter are advanced on each call;
        the connection's StreamId is reused unless -StreamId is given. Calling initialize without an
        explicit -StreamId starts a fresh stream, matching the protocol-v3 controller behavior.

    .PARAMETER Connection
        The connection object returned by Connect-CodexRemoteController (must have State 'Open').
        Required.

    .PARAMETER Method
        Rogue method to invoke: GetInfo, WhoAmI, Exec, DownloadFile, or UploadFile. Required.

    .PARAMETER Params
        Hashtable of params for the method. Defaults to an empty set.

    .PARAMETER StreamId
        The ClientEnvelope stream_id. Defaults to the rogue controller connection's StreamId. Reuse
        it for successive calls on one connection.

    .PARAMETER TimeoutSeconds
        How long to wait for the reply (requests only). Defaults to 30.

    .PARAMETER Notification
        Send as a JSON-RPC notification with no id and do not wait for a reply.

    .OUTPUTS
        PSCustomObject with Method, RequestId, SeqId, Sent (the envelope JSON), Frames (every parsed
        inbound frame seen during the wait), and Reply (the matching JSON-RPC response, or null).

    .EXAMPLE
        $reply = Send-CodexRemoteCommand -Connection $ctl -Method 'WhoAmI'
        $reply.Reply.result.output

        Runs whoami on the rogue server.

    .EXAMPLE
        (Send-CodexRemoteCommand -Connection $ctl -Method 'Exec' `
            -Params @{ command = 'hostname' }).Reply.result

        Runs a command through the rogue server's custom Exec method.

    .NOTES
        Requires the rogue server leg to be online and the environment to be paired to this exact
        ClientId. Relay routing failures are returned through Reply.error. PowerShell 5.1 / .NET
        Framework runs asynchronous WebSocket calls synchronously via GetAwaiter().GetResult().
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]
        $Connection,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Method,

        [Parameter()]
        [hashtable]
        $Params = @{},

        [Parameter()]
        [string]
        $StreamId,

        [Parameter()]
        [int]
        $TimeoutSeconds = 30,

        [Parameter()]
        [switch]
        $Notification
    )

    # Accept connection objects returned by older module versions.
    if ($Connection -is [System.Array]) {
        $Connection = $Connection |
            Where-Object { $_.PSObject.Properties.Name -contains 'WebSocket' } |
            Select-Object -First 1
    }

    $ws = $Connection.WebSocket
    if ($null -eq $ws -or $ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) {
        Write-Error "Connection WebSocket is not open (state: $($ws.State))."
        return
    }
    if (-not $StreamId) {
        if ($Method -eq 'initialize') {
            $Connection.StreamId = [guid]::NewGuid().ToString()
        }
        $StreamId = $Connection.StreamId
    }

    if (-not ($Connection.PSObject.Properties.Name -contains 'SeqByStream')) {
        Add-Member -InputObject $Connection -NotePropertyName 'SeqByStream' -NotePropertyValue @{}
    }
    $currentSeq = 0
    if ($Connection.SeqByStream.ContainsKey($StreamId)) {
        $currentSeq = [int]$Connection.SeqByStream[$StreamId]
    }
    $seqId = $currentSeq + 1
    $Connection.SeqByStream[$StreamId] = $seqId
    $reqId = $null
    if (-not $Notification) {
        $Connection.RequestId = [int]$Connection.RequestId + 1
        $reqId = $Connection.RequestId
    }

    $message = [ordered]@{ jsonrpc = '2.0' }
    if ($null -ne $reqId) { $message['id'] = $reqId }
    $message['method'] = $Method
    if ($Params.Count -gt 0 -or -not $Notification) { $message['params'] = $Params }

    $envelope = [ordered]@{
        type      = 'client_message'
        message   = $message
        client_id = $Connection.ClientId
        stream_id = $StreamId
        seq_id    = $seqId
        env_id    = $Connection.EnvironmentId
        skip_history = $false
    }
    $json = $envelope | ConvertTo-Json -Depth 25 -Compress

    $sendBytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $sendSeg = New-Object System.ArraySegment[byte] (, $sendBytes)
    $ws.SendAsync($sendSeg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true,
        [System.Threading.CancellationToken]::None).GetAwaiter().GetResult() | Out-Null

    $frames = @()
    $reply = $null
    $recvError = $null

    if (-not $Notification) {
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)

        while ((Get-Date) -lt $deadline -and
               $ws.State -eq [System.Net.WebSockets.WebSocketState]::Open -and
               $null -eq $reply) {

            $msg = $null
            try { $msg = Read-CodexRemoteMessage -Connection $Connection -Deadline $deadline }
            catch { $recvError = $_.Exception.Message; break }
            if ($null -eq $msg -or $msg.TimedOut -or $msg.Closed) { break }

            $obj = $null
            try { $obj = $msg.Text | ConvertFrom-Json } catch { continue }

            $resolved = Merge-CodexRemoteChunk -Connection $Connection -Frame $obj
            if ($null -eq $resolved) { continue }
            $frames += $resolved

            if ($resolved.type -eq 'server_message') {
                $inner = $resolved.message
                $innerProperties = if ($inner) { @($inner.PSObject.Properties.Name) } else { @() }
                # Transport errors do not include the JSON-RPC request id.
                if ($inner -and $inner.method -eq 'error' -and $inner.params.error) {
                    $reply = [PSCustomObject]@{
                        jsonrpc              = '2.0'
                        id                   = $reqId
                        error                = $inner.params.error
                        TransportNotification = $inner
                    }
                }
                elseif ($inner -and $inner.type -eq 'error') {
                    $errorPayload = [ordered]@{}
                    foreach ($property in $inner.PSObject.Properties) {
                        if ($property.Name -ne 'type') {
                            $errorPayload[$property.Name] = $property.Value
                        }
                    }
                    $reply = [PSCustomObject]@{
                        id    = $reqId
                        error = [PSCustomObject]$errorPayload
                    }
                }
                elseif ($inner -and ($innerProperties -contains 'error') -and
                    (-not ($innerProperties -contains 'id') -or $null -eq $inner.id -or $inner.id -eq $reqId)) {
                    $reply = [PSCustomObject]@{
                        jsonrpc = if ($innerProperties -contains 'jsonrpc') { $inner.jsonrpc } else { '2.0' }
                        id      = $reqId
                        error   = $inner.error
                    }
                }
                elseif ($inner -and ($innerProperties -contains 'id') -and $inner.id -eq $reqId) {
                    $reply = $inner
                }
            }
        }
    }

    [PSCustomObject]@{
        Method                 = $Method
        RequestId              = $reqId
        SeqId                  = $seqId
        Sent                   = $json
        Frames                 = $frames
        Reply                  = $reply
        ReceiveError           = $recvError
        FinalState             = $ws.State
        CloseStatus            = $ws.CloseStatus
        CloseStatusDescription = $ws.CloseStatusDescription
    }
}
