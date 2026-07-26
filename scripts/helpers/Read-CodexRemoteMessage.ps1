# Cancelling ClientWebSocket.ReceiveAsync aborts the socket, so timed-out reads remain pending.
function Read-CodexRemoteMessage {
    param (
        [Parameter(Mandatory)]
        [object]
        $Connection,

        [Parameter(Mandatory)]
        [datetime]
        $Deadline
    )

    $ws = $Connection.WebSocket

    if (-not ($Connection.PSObject.Properties.Name -contains '_RecvBuffer')) {
        $buf = New-Object 'System.Byte[]' 16384
        Add-Member -InputObject $Connection -NotePropertyName '_RecvBuffer'     -NotePropertyValue $buf
        Add-Member -InputObject $Connection -NotePropertyName '_RecvSeg'        -NotePropertyValue (New-Object System.ArraySegment[byte] (, $buf))
        Add-Member -InputObject $Connection -NotePropertyName '_PartialBytes'   -NotePropertyValue (New-Object 'System.Collections.Generic.List[byte]')
        Add-Member -InputObject $Connection -NotePropertyName '_PendingReceive' -NotePropertyValue $null
    }

    while ($true) {
        if ((Get-Date) -ge $Deadline) {
            return [PSCustomObject]@{ TimedOut = $true; Closed = $false; Text = $null }
        }

        if ($null -eq $Connection._PendingReceive) {
            if ($ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) {
                return [PSCustomObject]@{ TimedOut = $false; Closed = $true; Text = $null }
            }
            $Connection._PendingReceive = $ws.ReceiveAsync($Connection._RecvSeg, [System.Threading.CancellationToken]::None)
        }

        $remMs = [int][Math]::Max(1, ($Deadline - (Get-Date)).TotalMilliseconds)
        $completed = $false
        try {
            $completed = $Connection._PendingReceive.Wait($remMs)
        }
        catch {
            $Connection._PendingReceive = $null
            $ex = $_.Exception
            while ($ex.InnerException) { $ex = $ex.InnerException }
            throw $ex
        }
        if (-not $completed) {
            return [PSCustomObject]@{ TimedOut = $true; Closed = $false; Text = $null }
        }

        $res = $Connection._PendingReceive.Result
        $Connection._PendingReceive = $null

        if ($res.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) {
            return [PSCustomObject]@{ TimedOut = $false; Closed = $true; Text = $null }
        }

        if ($res.Count -gt 0) {
            $sub = New-Object 'System.Byte[]' $res.Count
            [System.Array]::Copy($Connection._RecvBuffer, $sub, $res.Count)
            $Connection._PartialBytes.AddRange($sub)
        }

        if ($res.EndOfMessage) {
            $bytes = $Connection._PartialBytes.ToArray()
            $Connection._PartialBytes.Clear()
            return [PSCustomObject]@{ TimedOut = $false; Closed = $false; Text = [System.Text.Encoding]::UTF8.GetString($bytes) }
        }
    }
}
