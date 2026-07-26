function Start-CodexRemotePairing {
    <#
    .SYNOPSIS
        Creates a pairing request for an enrolled Codex remote-control server.

    .DESCRIPTION
        Uses the server's remote-control token to obtain a short-lived pairing code. Pass the
        returned ManualPairingCode to Complete-CodexRemotePairing on the controller machine.

    .PARAMETER ServerEnrollment
        Object returned by Register-CodexRemoteServer.

    .OUTPUTS
        PairingCode, ManualPairingCode, ServerId, EnvironmentId, ExpiresAt, and ClaimUrl.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [object]
        $ServerEnrollment,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $PairUrl = 'https://chatgpt.com/backend-api/wham/remote/control/server/pair'
    )

    process {
        if (-not $ServerEnrollment.RemoteControlToken -or
            -not $ServerEnrollment.ServerId -or
            -not $ServerEnrollment.EnvironmentId) {
            Write-Error 'ServerEnrollment must contain RemoteControlToken, ServerId, and EnvironmentId.'
            return
        }

        $headers = @{ Authorization = "Bearer $($ServerEnrollment.RemoteControlToken)" }
        $body = @{ manual_code = $true } | ConvertTo-Json -Compress

        try {
            $response = Invoke-RestMethod -Method Post -Uri $PairUrl -Headers $headers `
                -ContentType 'application/json' -Body $body -ErrorAction Stop

            if (-not $response.pairing_code -or -not $response.manual_pairing_code -or
                -not $response.server_id -or -not $response.environment_id) {
                throw 'Pairing response is missing a pairing code or server identity.'
            }
            if ($response.server_id -ne $ServerEnrollment.ServerId -or
                $response.environment_id -ne $ServerEnrollment.EnvironmentId) {
                throw 'Pairing response does not match the supplied server enrollment.'
            }

            [PSCustomObject]@{
                PairingCode       = $response.pairing_code
                ManualPairingCode = $response.manual_pairing_code
                ServerId          = $response.server_id
                EnvironmentId     = $response.environment_id
                ExpiresAt         = $response.expires_at
                ClaimUrl          = 'https://chatgpt.com/codex/pair?pairing_code={0}' -f `
                    [Uri]::EscapeDataString([string]$response.pairing_code)
            }
        }
        catch {
            $detail = $null
            try { $detail = $_.ErrorDetails.Message } catch { }
            $message = $_.Exception.Message
            if ($detail) { $message = "$message - $detail" }
            Write-Error "Starting remote-control pairing failed: $message"
        }
    }
}

function Complete-CodexRemotePairing {
    <#
    .SYNOPSIS
        Grants an enrolled controller client access to a remote environment.

    .DESCRIPTION
        Claims a server-generated manual pairing code for the ClientId in ClientEnrollment. This
        is the missing authorization step between controller enrollment and opening its WebSocket.

    .PARAMETER AccessToken
        Normal ChatGPT access token for the same account used for both enrollments.

    .PARAMETER AccountId
        ChatGPT workspace/account id.

    .PARAMETER ClientEnrollment
        Object returned by Register-CodexRemoteClient or Update-CodexRemoteClient.

    .PARAMETER ManualPairingCode
        ManualPairingCode returned by Start-CodexRemotePairing on the server machine.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccessToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccountId,

        [Parameter(Mandatory)]
        [object]
        $ClientEnrollment,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ManualPairingCode,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $PairUrl = 'https://chatgpt.com/backend-api/wham/remote/control/client/pair'
    )

    if (-not $ClientEnrollment.ClientId) {
        Write-Error 'ClientEnrollment must contain ClientId.'
        return
    }

    $headers = @{
        Authorization        = "Bearer $AccessToken"
        'chatgpt-account-id' = $AccountId
    }
    $body = [ordered]@{
        client_id           = $ClientEnrollment.ClientId
        manual_pairing_code = $ManualPairingCode
    } | ConvertTo-Json -Compress

    try {
        $response = Invoke-RestMethod -Method Post -Uri $PairUrl -Headers $headers `
            -ContentType 'application/json' -Body $body -ErrorAction Stop

        [PSCustomObject]@{
            Paired            = $true
            ClientId          = $ClientEnrollment.ClientId
            ManualPairingCode = $ManualPairingCode
            Response          = $response
        }
    }
    catch {
        $detail = $null
        try { $detail = $_.ErrorDetails.Message } catch { }
        $message = $_.Exception.Message
        if ($detail) { $message = "$message - $detail" }
        Write-Error "Completing remote-control pairing failed: $message"
    }
}

function Get-CodexRemotePairingStatus {
    <#
    .SYNOPSIS
        Checks whether a server pairing request has been claimed.
    #>
    [CmdletBinding(DefaultParameterSetName = 'ManualCode')]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [object]
        $ServerEnrollment,

        [Parameter(Mandatory, ParameterSetName = 'ManualCode')]
        [ValidateNotNullOrEmpty()]
        [string]
        $ManualPairingCode,

        [Parameter(Mandatory, ParameterSetName = 'PairingCode')]
        [ValidateNotNullOrEmpty()]
        [string]
        $PairingCode,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $StatusUrl = 'https://chatgpt.com/backend-api/wham/remote/control/server/pair/status'
    )

    process {
        if (-not $ServerEnrollment.RemoteControlToken) {
            Write-Error 'ServerEnrollment must contain RemoteControlToken.'
            return
        }

        $bodyObject = [ordered]@{}
        if ($PSCmdlet.ParameterSetName -eq 'PairingCode') {
            $bodyObject.pairing_code = $PairingCode
        }
        else {
            $bodyObject.manual_pairing_code = $ManualPairingCode
        }

        try {
            $response = Invoke-RestMethod -Method Post -Uri $StatusUrl `
                -Headers @{ Authorization = "Bearer $($ServerEnrollment.RemoteControlToken)" } `
                -ContentType 'application/json' -Body ($bodyObject | ConvertTo-Json -Compress) `
                -ErrorAction Stop

            [PSCustomObject]@{
                Claimed           = [bool]$response.claimed
                PairingCode       = $PairingCode
                ManualPairingCode = $ManualPairingCode
            }
        }
        catch {
            $detail = $null
            try { $detail = $_.ErrorDetails.Message } catch { }
            $message = $_.Exception.Message
            if ($detail) { $message = "$message - $detail" }
            Write-Error "Reading remote-control pairing status failed: $message"
        }
    }
}
