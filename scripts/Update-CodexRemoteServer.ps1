function Update-CodexRemoteServer {
    <#
    .SYNOPSIS
        Refreshes the remote-control token for an existing server enrollment.

    .DESCRIPTION
        Calls the Codex remote-control server refresh endpoint using a fresh normal ChatGPT access
        token. The existing remote-control token is not used. The server id and installation id
        identify the enrollment whose token should be refreshed.

        The returned object replaces the previous ServerEnrollment object while preserving its
        server, environment, installation, and display-name values.

    .PARAMETER ServerEnrollment
        Existing enrollment returned by Register-CodexRemoteServer. It must contain ServerId and
        InstallationId. EnvironmentId is checked when present.

    .PARAMETER AccessToken
        Fresh normal ChatGPT access token.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent as chatgpt-account-id.

    .PARAMETER RefreshUrl
        Server-token refresh endpoint. Defaults to
        https://chatgpt.com/backend-api/wham/remote/control/server/refresh.

    .OUTPUTS
        PSCustomObject containing the refreshed RemoteControlToken and enrollment identity.

    .EXAMPLE
        $login = Invoke-CodexLogin
        $reg = Update-CodexRemoteServer -ServerEnrollment $reg `
            -AccessToken $login.AccessToken -AccountId $login.AccountId

        Refreshes an expired server token while retaining the existing enrollment.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateNotNull()]
        [object]
        $ServerEnrollment,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccessToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccountId,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $RefreshUrl = 'https://chatgpt.com/backend-api/wham/remote/control/server/refresh'
    )

    process {
        if (-not $ServerEnrollment.ServerId -or -not $ServerEnrollment.InstallationId) {
            Write-Error 'ServerEnrollment must contain ServerId and InstallationId.'
            return
        }

        $headers = @{
            'Authorization'           = "Bearer $AccessToken"
            'chatgpt-account-id'      = $AccountId
            'x-codex-installation-id' = $ServerEnrollment.InstallationId
        }
        $body = [ordered]@{
            server_id       = $ServerEnrollment.ServerId
            installation_id = $ServerEnrollment.InstallationId
        } | ConvertTo-Json -Compress

        try {
            $response = Invoke-RestMethod `
                -Method Post `
                -Uri $RefreshUrl `
                -Headers $headers `
                -ContentType 'application/json' `
                -Body $body `
                -ErrorAction Stop

            if (-not $response.server_id -or -not $response.environment_id -or
                -not $response.remote_control_token -or -not $response.expires_at) {
                throw 'Server refresh response is missing enrollment credentials.'
            }
            if ($response.server_id -ne $ServerEnrollment.ServerId) {
                throw 'Server refresh returned a different server id.'
            }
            if ($ServerEnrollment.EnvironmentId -and
                $response.environment_id -ne $ServerEnrollment.EnvironmentId) {
                throw 'Server refresh returned a different environment id.'
            }

            [PSCustomObject]@{
                ServerId           = $response.server_id
                EnvironmentId      = $response.environment_id
                RemoteControlToken = $response.remote_control_token
                ExpiresAt          = $response.expires_at
                InstallationId     = $ServerEnrollment.InstallationId
                Name               = $ServerEnrollment.Name
            }
        }
        catch {
            $errorBody = $null
            try { $errorBody = $_.ErrorDetails.Message } catch { }
            $message = $_.Exception.Message
            if ($errorBody) { $message = "$message - $errorBody" }
            Write-Error "Codex remote-control server refresh failed: $message"
        }
    }
}
