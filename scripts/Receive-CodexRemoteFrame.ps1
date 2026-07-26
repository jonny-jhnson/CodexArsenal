function Receive-CodexRemoteFrame {
    <#
    .SYNOPSIS
        Reads inbound frames from a controller connection for a window, without sending anything.

    .DESCRIPTION
        Reads and parses inbound frames from Connect-CodexRemoteController for up to Seconds.

    .PARAMETER Connection
        The connection object from Connect-CodexRemoteController. Required.

    .PARAMETER Seconds
        How long to listen. Defaults to 10.

    .OUTPUTS
        PSCustomObject with Frames (parsed objects, or raw text if a frame is not JSON), State,
        CloseStatus, CloseStatusDescription, and Error.

    .EXAMPLE
        $ctl = Connect-CodexRemoteController -AccessToken $t -AccountId $a `
            -EnvironmentId $env -ClientEnrollment $client
        $opening = Receive-CodexRemoteFrame -Connection $ctl -Seconds 10
        $opening.Frames | ConvertTo-Json -Depth 8

        Connects and watches what the relay sends before sending any command.

    .NOTES
        PowerShell 5.1 / .NET Framework: async run synchronously via GetAwaiter().GetResult().
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]
        $Connection,

        [Parameter()]
        [int]
        $Seconds = 10
    )

    if ($Connection -is [System.Array]) {
        $Connection = $Connection |
            Where-Object { $_.PSObject.Properties.Name -contains 'WebSocket' } |
            Select-Object -First 1
    }

    $ws = $Connection.WebSocket
    if ($null -eq $ws) {
        Write-Error "Connection has no WebSocket."
        return
    }

    $frames = @()
    $err = $null
    $deadline = (Get-Date).AddSeconds($Seconds)
    $nextPing = (Get-Date).AddSeconds(30)

    while ((Get-Date) -lt $deadline -and $ws.State -eq [System.Net.WebSockets.WebSocketState]::Open) {
        $msg = $null
        $readDeadline = $deadline
        if ($nextPing -lt $readDeadline) { $readDeadline = $nextPing }
        try { $msg = Read-CodexRemoteMessage -Connection $Connection -Deadline $readDeadline }
        catch { $err = $_.Exception.Message; break }
        if ($null -eq $msg -or $msg.Closed) { break }
        if ($msg.TimedOut) {
            if ((Get-Date) -ge $nextPing -and (Get-Date) -lt $deadline) {
                try { $null = Send-CodexRemoteStreamPing -Connection $Connection }
                catch { $err = $_.Exception.Message; break }
                $nextPing = (Get-Date).AddSeconds(30)
                continue
            }
            break
        }

        $obj = $null
        try { $obj = $msg.Text | ConvertFrom-Json } catch { $obj = $msg.Text }

        $resolved = Merge-CodexRemoteChunk -Connection $Connection -Frame $obj
        if ($null -ne $resolved) { $frames += $resolved }
    }

    [PSCustomObject]@{
        Frames                 = $frames
        State                  = $ws.State
        CloseStatus            = $ws.CloseStatus
        CloseStatusDescription = $ws.CloseStatusDescription
        Error                  = $err
    }
}
