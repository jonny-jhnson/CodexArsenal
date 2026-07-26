function Send-CodexRemoteStreamPing {
    param (
        [Parameter(Mandatory)]
        [object]
        $Connection,

        [Parameter()]
        [string]
        $StreamId
    )

    $ws = $Connection.WebSocket
    if ($null -eq $ws -or $ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) {
        return $false
    }
    if (-not $StreamId) { $StreamId = $Connection.StreamId }
    if (-not $StreamId) { return $false }

    if (-not ($Connection.PSObject.Properties.Name -contains 'SeqByStream')) {
        Add-Member -InputObject $Connection -NotePropertyName 'SeqByStream' -NotePropertyValue @{}
    }
    $currentSeq = 0
    if ($Connection.SeqByStream.ContainsKey($StreamId)) {
        $currentSeq = [int]$Connection.SeqByStream[$StreamId]
    }
    $seqId = $currentSeq + 1
    $Connection.SeqByStream[$StreamId] = $seqId

    $envelope = [ordered]@{
        type         = 'ping'
        client_id    = $Connection.ClientId
        stream_id    = $StreamId
        seq_id       = $seqId
        env_id       = $Connection.EnvironmentId
        state        = 'foreground'
        skip_history = $true
    }
    $json = $envelope | ConvertTo-Json -Depth 10 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $segment = New-Object System.ArraySegment[byte] (, $bytes)
    $null = $ws.SendAsync(
        $segment,
        [System.Net.WebSockets.WebSocketMessageType]::Text,
        $true,
        [System.Threading.CancellationToken]::None
    ).GetAwaiter().GetResult()
    $Connection.LastStreamPing = Get-Date
    $true
}
