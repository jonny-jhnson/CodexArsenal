function Register-CodexRemoteClient {
    <#
    .SYNOPSIS
        Enrolls this application as an authorized Codex remote-control controller.

    .DESCRIPTION
        Performs controller enrollment using an exportable file-backed ECDSA P-256 key. The
        enrollment proof is domain-separated and bound to the backend challenge, account user,
        client id, target endpoint, and device identity.

        Use a normal Invoke-CodexLogin token for -AccessToken and a separate
        Invoke-CodexLogin -RemoteControlEnrollment token for -StepUpToken.

        The returned enrollment can be passed directly to Connect-CodexRemoteController. The key
        file contains raw private-key material and must be protected like a password or token.

    .PARAMETER AccessToken
        Normal ChatGPT access token used to call the backend enrollment endpoints.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent as chatgpt-account-id.

    .PARAMETER StepUpToken
        Fresh OAuth access token returned by Invoke-CodexLogin -RemoteControlEnrollment. OpenAI
        requires this value as step_up_token when the controller completes its initial enrollment.
        It must belong to the same ChatGPT account user as AccessToken, contain only the
        codex.remote_control.enroll scope, and include recent issuance and password-authentication
        times. It is not the controller RemoteControlToken used for the WebSocket.

    .PARAMETER KeyPath
        Destination for the exportable private-key JSON file. Defaults to a generated file under
        $HOME\.codex-arsenal\keys.

    .PARAMETER EnrollStartUrl
        Controller enrollment start endpoint.

    .OUTPUTS
        Enrollment object containing ClientId, RemoteControlToken, expiry/scopes, and the persisted
        device-key metadata required by Connect-CodexRemoteController.

    .EXAMPLE
        $login = Invoke-CodexLogin
        $stepUp = Invoke-CodexLogin -RemoteControlEnrollment -AccountId $login.AccountId
        $client = Register-CodexRemoteClient -AccessToken $login.AccessToken `
            -AccountId $login.AccountId -StepUpToken $stepUp.AccessToken `
            -KeyPath C:\keys\rogue-controller.json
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
        [ValidateNotNullOrEmpty()]
        [string]
        $StepUpToken,

        [Parameter()]
        [string]
        $KeyPath,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $EnrollStartUrl = 'https://chatgpt.com/backend-api/codex/remote/control/client/enroll/start',

        [Parameter()]
        [string]
        $EnrollFinishUrl
    )

    $headers = @{
        'Authorization'      = "Bearer $AccessToken"
        'chatgpt-account-id' = $AccountId
    }

    try {
        $start = Invoke-RestMethod -Method Post -Uri $EnrollStartUrl -Headers $headers `
            -ContentType 'application/json' -Body '{}' -ErrorAction Stop
    }
    catch {
        $body = $null
        try { $body = $_.ErrorDetails.Message } catch { }
        $message = $_.Exception.Message
        if ($body) { $message = "$message - $body" }
        Write-Error "Client enrollment start failed: $message"
        return
    }

    if (-not $start.client_id -or -not $start.account_user_id -or -not $start.device_key_challenge) {
        Write-Error 'Client enrollment start response is missing client_id, account_user_id, or device_key_challenge.'
        return
    }

    try {
        $accessIdentity = Get-CodexTokenAccountIdentity -Token $AccessToken
        if ($accessIdentity.AccountId -and $accessIdentity.AccountId -ne $AccountId) {
            throw 'The ChatGPT access token belongs to a different workspace/account.'
        }
        $selectedAccountUserId = $accessIdentity.AccountUserId
        if (-not $selectedAccountUserId) { $selectedAccountUserId = $accessIdentity.AuthUserId }
        if (-not $selectedAccountUserId) {
            throw 'The ChatGPT access token is missing its account user id.'
        }

        # The backend may return a bare user id while the tokens use user_id__account_id.
        $startIdentityMatches = ($start.account_user_id -eq $selectedAccountUserId)
        if (-not $startIdentityMatches -and
            $accessIdentity.AccountId -eq $AccountId -and
            $accessIdentity.AuthUserId -eq $start.account_user_id) {
            $startIdentityMatches = $true
        }
        if (-not $startIdentityMatches) {
            throw 'Client enrollment start does not match the selected ChatGPT account.'
        }

        $null = Assert-CodexRemoteStepUpToken -Token $StepUpToken `
            -ExpectedAccountUserId $selectedAccountUserId
    }
    catch {
        Write-Error "Remote-control authorization token is invalid: $($_.Exception.Message)"
        return
    }

    $challenge = $start.device_key_challenge
    if ($challenge.purpose -ne 'remote_control_client_enrollment' -or
        $challenge.audience -ne 'remote_control_client_enrollment' -or
        $challenge.client_id -ne $start.client_id -or
        $challenge.account_user_id -ne $start.account_user_id) {
        Write-Error 'Client enrollment returned a mismatched device-key challenge.'
        return
    }

    if (-not $EnrollFinishUrl) {
        if (-not $challenge.target_origin -or -not $challenge.target_path) {
            Write-Error 'Client enrollment challenge is missing target_origin or target_path.'
            return
        }
        $EnrollFinishUrl = "$($challenge.target_origin)$($challenge.target_path)"
    }
    $finishUri = [Uri]$EnrollFinishUrl
    if ($challenge.target_origin -ne $finishUri.GetLeftPart([UriPartial]::Authority) -or
        $challenge.target_path -ne $finishUri.AbsolutePath) {
        Write-Error 'Client enrollment challenge target does not match the finish endpoint.'
        return
    }

    $deviceKey = $null
    try {
        $deviceKey = New-CodexRemoteDeviceKey -KeyPath $KeyPath
        $proof = New-CodexRemoteEnrollmentProof -Challenge $challenge -DeviceKey $deviceKey
        $finishBody = [ordered]@{
            client_id        = $start.client_id
            step_up_token    = $StepUpToken
            device_identity  = [ordered]@{
                key_id                     = $deviceKey.KeyId
                public_key_spki_der_base64 = $deviceKey.PublicKeySpkiDerBase64
                algorithm                  = $deviceKey.Algorithm
                protection_class           = $deviceKey.ProtectionClass
            }
            device_key_proof = $proof
        } | ConvertTo-Json -Depth 10 -Compress

        $finish = Invoke-RestMethod -Method Post -Uri $EnrollFinishUrl -Headers $headers `
            -ContentType 'application/json' -Body $finishBody -ErrorAction Stop

        if ($finish.client_id -ne $start.client_id -or
            $finish.account_user_id -ne $start.account_user_id -or
            -not $finish.remote_control_token) {
            throw 'Client enrollment finish response does not match the local enrollment.'
        }
        $scopes = @($finish.scopes)
        if ($scopes.Count -ne 1 -or $scopes[0] -ne 'remote_control_controller_websocket') {
            throw 'Client enrollment returned unexpected controller scopes.'
        }

        [PSCustomObject]@{
            ClientId           = $finish.client_id
            AccountUserId      = $finish.account_user_id
            RemoteControlToken = $finish.remote_control_token
            SessionToken       = $finish.remote_control_token
            ExpiresAt          = $finish.expires_at
            Scopes             = $scopes
            KeyId              = $deviceKey.KeyId
            KeyName            = $deviceKey.KeyName
            KeyPath            = $deviceKey.KeyPath
            Provider           = $deviceKey.Provider
            Storage            = $deviceKey.Storage
            Algorithm          = $deviceKey.Algorithm
            ProtectionClass    = $deviceKey.ProtectionClass
            PublicKeySpkiDerBase64 = $deviceKey.PublicKeySpkiDerBase64
            DeviceKey          = $deviceKey
        }
    }
    catch {
        if ($deviceKey) {
            try { Remove-CodexRemoteDeviceKey -DeviceKey $deviceKey } catch { }
        }
        $body = $null
        try { $body = $_.ErrorDetails.Message } catch { }
        $message = $_.Exception.Message
        if ($body) { $message = "$message - $body" }
        Write-Error "Client enrollment finish failed: $message"
    }
}

function Update-CodexRemoteClient {
    <#
    .SYNOPSIS
        Refreshes an existing remote-control controller token using its persisted device key.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [object]
        $ClientEnrollment,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccessToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccountId,

        [Parameter()]
        [string]
        $KeyPath,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $RefreshStartUrl = 'https://chatgpt.com/backend-api/codex/remote/control/client/refresh/start',

        [Parameter()]
        [string]
        $RefreshFinishUrl
    )

    $headers = @{
        'Authorization'      = "Bearer $AccessToken"
        'chatgpt-account-id' = $AccountId
    }
    $startBody = @{ client_id = $ClientEnrollment.ClientId } | ConvertTo-Json -Compress
    try {
        $start = Invoke-RestMethod -Method Post -Uri $RefreshStartUrl -Headers $headers `
            -ContentType 'application/json' -Body $startBody -ErrorAction Stop
        if ($start.client_id -ne $ClientEnrollment.ClientId -or
            $start.account_user_id -ne $ClientEnrollment.AccountUserId) {
            throw 'Client refresh challenge does not match the local enrollment.'
        }

        $challenge = $start.device_key_challenge
        if ($challenge.purpose -ne 'remote_control_client_enrollment' -or
            $challenge.audience -ne 'remote_control_client_enrollment' -or
            $challenge.client_id -ne $ClientEnrollment.ClientId -or
            $challenge.account_user_id -ne $ClientEnrollment.AccountUserId) {
            throw 'Client refresh returned a mismatched device-key challenge.'
        }
        if (-not $RefreshFinishUrl) {
            $RefreshFinishUrl = "$($challenge.target_origin)$($challenge.target_path)"
        }
        $finishUri = [Uri]$RefreshFinishUrl
        if ($challenge.target_origin -ne $finishUri.GetLeftPart([UriPartial]::Authority) -or
            $challenge.target_path -ne $finishUri.AbsolutePath) {
            throw 'Client refresh challenge target does not match the finish endpoint.'
        }
        $deviceKey = if ($ClientEnrollment.DeviceKey) {
            $ClientEnrollment.DeviceKey
        }
        else {
            [PSCustomObject]@{
                KeyId                   = $ClientEnrollment.KeyId
                KeyName                 = $ClientEnrollment.KeyName
                KeyPath                 = $ClientEnrollment.KeyPath
                Provider                = $ClientEnrollment.Provider
                Algorithm               = $ClientEnrollment.Algorithm
                Storage                 = $ClientEnrollment.Storage
                ProtectionClass         = $ClientEnrollment.ProtectionClass
                PublicKeySpkiDerBase64 = $ClientEnrollment.PublicKeySpkiDerBase64
            }
        }
        if ($KeyPath) {
            $resolvedKeyPath = [IO.Path]::GetFullPath($KeyPath)
            if ($deviceKey.PSObject.Properties.Name -contains 'KeyPath') {
                $deviceKey.KeyPath = $resolvedKeyPath
            }
            else {
                Add-Member -InputObject $deviceKey -NotePropertyName KeyPath `
                    -NotePropertyValue $resolvedKeyPath
            }
        }
        $proof = New-CodexRemoteEnrollmentProof -Challenge $challenge -DeviceKey $deviceKey
        $finishBody = [ordered]@{
            client_id        = $ClientEnrollment.ClientId
            device_key_proof = $proof
        } | ConvertTo-Json -Depth 10 -Compress
        $finish = Invoke-RestMethod -Method Post -Uri $RefreshFinishUrl -Headers $headers `
            -ContentType 'application/json' -Body $finishBody -ErrorAction Stop

        if ($finish.client_id -ne $ClientEnrollment.ClientId -or
            $finish.account_user_id -ne $ClientEnrollment.AccountUserId -or
            -not $finish.remote_control_token) {
            throw 'Client refresh response does not match the local enrollment.'
        }

        [PSCustomObject]@{
            ClientId           = $finish.client_id
            AccountUserId      = $finish.account_user_id
            RemoteControlToken = $finish.remote_control_token
            SessionToken       = $finish.remote_control_token
            ExpiresAt          = $finish.expires_at
            Scopes             = @($finish.scopes)
            KeyId              = $deviceKey.KeyId
            KeyName            = $deviceKey.KeyName
            KeyPath            = $deviceKey.KeyPath
            Provider           = $deviceKey.Provider
            Storage            = $deviceKey.Storage
            Algorithm          = $deviceKey.Algorithm
            ProtectionClass    = $deviceKey.ProtectionClass
            PublicKeySpkiDerBase64 = $deviceKey.PublicKeySpkiDerBase64
            DeviceKey          = $deviceKey
        }
    }
    catch {
        $body = $null
        try { $body = $_.ErrorDetails.Message } catch { }
        $message = $_.Exception.Message
        if ($body) { $message = "$message - $body" }
        Write-Error "Client enrollment refresh failed: $message"
    }
}
