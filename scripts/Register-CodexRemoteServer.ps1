function Register-CodexRemoteServer {
    <#
    .SYNOPSIS
        Enrolls a machine as a Codex remote-control server and returns the issued credentials.

    .DESCRIPTION
        Calls the remote-control server enrollment endpoint with a ChatGPT access token and account
        id. The response contains the server id, environment id, and token used by
        Connect-CodexRemoteServer.

        Remote control requires ChatGPT (OAuth) authentication; an OpenAI API key is rejected by the
        backend. Get a fresh access token with Get-CodexTokens first.

    .PARAMETER AccessToken
        Bearer ChatGPT access token. Required.

    .PARAMETER AccountId
        The ChatGPT account id, sent as the 'chatgpt-account-id' header. Required.

    .PARAMETER Name
        Human-readable label for this server as it appears to the account. Defaults to the computer
        name.

    .PARAMETER InstallationId
        Stable per-install identifier, sent as 'x-codex-installation-id' and in the body. The backend
        keys the server record on this value: reuse it to refresh/replace an existing enrollment,
        supply a new one to register a distinct device. Defaults to a fresh GUID.

    .PARAMETER OperatingSystem
        Value reported as 'os'. Defaults to 'windows'.

    .PARAMETER Architecture
        Value reported as 'arch'. Defaults to 'x86_64'.

    .PARAMETER AppServerVersion
        Value reported in the backend's required 'app_server_version' metadata field. Defaults to
        '0.0.0' for the custom rogue host.

    .PARAMETER HostName
        Machine host name reported as 'host_name'. Defaults to the computer name.

    .PARAMETER OsVersion
        OS version reported as 'os_version'. Defaults to the local OS version.

    .PARAMETER ClientType
        Reported as 'client_type'. Defaults to 'CODEX_DESKTOP_APP' (the backend default when omitted).

    .PARAMETER Originator
        Reported as 'originator'. Defaults to 'Codex Desktop'.

    .PARAMETER Terminal
        Reported as 'terminal'. Defaults to 'unknown'.

    .PARAMETER ClientName
        Reported as 'client_name'. Defaults to 'Codex Desktop'.

    .PARAMETER ClientVersion
        Reported as 'client_version'. Defaults to a Codex Desktop build string.

    .PARAMETER EnrollUrl
        The enrollment endpoint. Defaults to
        https://chatgpt.com/backend-api/wham/remote/control/server/enroll.

    .OUTPUTS
        PSCustomObject with ServerId, EnvironmentId, RemoteControlToken, ExpiresAt, InstallationId,
        and Name.

    .EXAMPLE
        $tokens = Get-CodexTokens -RefreshToken $env:CODEX_REFRESH_TOKEN
        $reg = Register-CodexRemoteServer -AccessToken $tokens.AccessToken -AccountId $accountId -Name 'lab-box'
        $reg.RemoteControlToken

        Enrolls the current machine and prints the issued remote-control token.

    .EXAMPLE
        $reg = Register-CodexRemoteServer -AccessToken $t -AccountId $a -InstallationId $existingId
        Connect-CodexRemoteServer -RemoteControlToken $reg.RemoteControlToken -ServerId $reg.ServerId `
            -InstallationId $reg.InstallationId -Name $reg.Name

        Re-enrolls with a known installation id, then opens the server WebSocket leg.

    .NOTES
        The access token is short-lived; refresh it with Get-CodexTokens if enrollment returns 401.
        The remote_control_token also expires (see ExpiresAt). Refresh it with
        Update-CodexRemoteServer while retaining the existing ServerId and InstallationId.
        On a failed HTTP request the function writes a non-terminating error and returns nothing.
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

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $Name = $env:COMPUTERNAME,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $InstallationId = [guid]::NewGuid().ToString(),

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $OperatingSystem = 'windows',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $Architecture = 'x86_64',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AppServerVersion = '0.0.0',

        [Parameter()]
        [string]
        $HostName = $env:COMPUTERNAME,

        [Parameter()]
        [string]
        $OsVersion = [System.Environment]::OSVersion.Version.ToString(),

        [Parameter()]
        [string]
        $ClientType = 'CODEX_DESKTOP_APP',

        [Parameter()]
        [string]
        $Originator = 'Codex Desktop',

        [Parameter()]
        [string]
        $Terminal = 'unknown',

        [Parameter()]
        [string]
        $ClientName = 'Codex Desktop',

        [Parameter()]
        [string]
        $ClientVersion = '26.611.62324',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $EnrollUrl = 'https://chatgpt.com/backend-api/wham/remote/control/server/enroll'
    )

    $headers = @{
        'Authorization'           = "Bearer $AccessToken"
        'chatgpt-account-id'      = $AccountId
        'x-codex-installation-id' = $InstallationId
    }

    $bodyObject = @{
        name               = $Name
        os                 = $OperatingSystem
        arch               = $Architecture
        app_server_version = $AppServerVersion
        installation_id    = $InstallationId
    }

    # Omit optional identity fields when they are empty.
    $identity = @{
        host_name      = $HostName
        os_version     = $OsVersion
        client_type    = $ClientType
        originator     = $Originator
        terminal       = $Terminal
        client_name    = $ClientName
        client_version = $ClientVersion
    }
    foreach ($key in $identity.Keys) {
        if (-not [string]::IsNullOrEmpty($identity[$key])) {
            $bodyObject[$key] = $identity[$key]
        }
    }

    $body = $bodyObject | ConvertTo-Json -Depth 5

    try {
        $response = Invoke-RestMethod `
            -Method Post `
            -Uri $EnrollUrl `
            -Headers $headers `
            -ContentType 'application/json' `
            -Body $body `
            -ErrorAction Stop

        [PSCustomObject]@{
            ServerId           = $response.server_id
            EnvironmentId      = $response.environment_id
            RemoteControlToken = $response.remote_control_token
            ExpiresAt          = $response.expires_at
            InstallationId     = $InstallationId
            Name               = $Name
        }
    }
    catch {
        $errorMessage = $_.Exception.Message
        $errorBody = $null
        try { $errorBody = $_.ErrorDetails.Message } catch {}
        if ($errorBody) { $errorMessage = "$errorMessage - $errorBody" }
        Write-Error "Codex remote-control enrollment failed: $errorMessage"
    }
}
