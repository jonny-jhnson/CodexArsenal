function Invoke-CodexLogin {
    <#
    .SYNOPSIS
        Performs an interactive OAuth PKCE login against OpenAI's auth server and returns fresh tokens.

    .DESCRIPTION
        Opens the user's default browser to auth.openai.com for interactive login, captures the
        authorization code via a local HTTP listener on localhost:1455 (fallback 1457), and exchanges
        it for access, refresh, and id tokens using the PKCE code verifier.

        A normal login requests identity, refresh, and connector scopes. Use
        -RemoteControlEnrollment for the separate recent-password authorization that requests only
        the remote-control enrollment scope.

    .PARAMETER ClientId
        OAuth client identifier. Defaults to the Codex CLI public client id.

    .PARAMETER TimeoutSeconds
        How long to wait for the user to complete the browser login. Defaults to 120.

    .PARAMETER AccountId
        ChatGPT workspace/account id to constrain the remote-control reauthorization flow.

    .PARAMETER RemoteControlEnrollment
        Requests a fresh step-up token containing only the codex.remote_control.enroll scope.

    .OUTPUTS
        PSCustomObject with AccessToken, RefreshToken, IdToken, AccountId, and RawResponse.

    .EXAMPLE
        $login = Invoke-CodexLogin
        $login.AccessToken

        Opens browser for login, returns fresh tokens.

    .EXAMPLE
        $login = Invoke-CodexLogin
        $stepUp = Invoke-CodexLogin -RemoteControlEnrollment -AccountId $login.AccountId
        $client = Register-CodexRemoteClient -AccessToken $login.AccessToken `
            -AccountId $login.AccountId -StepUpToken $stepUp.AccessToken

        Uses separate normal and remote-control enrollment authorizations.
    #>
    [CmdletBinding()]
    param (
        [Parameter()]
        [string]
        $ClientId = 'app_EMoamEEZ73f0CkXaXp7hrann',

        [Parameter()]
        [int]
        $TimeoutSeconds = 120,

        [Parameter()]
        [string]
        $AccountId,

        [Parameter()]
        [switch]
        $RemoteControlEnrollment
    )

    $rng = [System.Security.Cryptography.RNGCryptoServiceProvider]::new()
    $verifierBytes = New-Object byte[] 32
    $rng.GetBytes($verifierBytes)
    $rng.Dispose()

    $toBase64Url = {
        param([byte[]]$bytes)
        [Convert]::ToBase64String($bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=')
    }

    $codeVerifier = & $toBase64Url $verifierBytes

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $challengeBytes = $sha256.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($codeVerifier))
    $sha256.Dispose()
    $codeChallenge = & $toBase64Url $challengeBytes

    $stateBytes = New-Object byte[] 32
    $rng2 = [System.Security.Cryptography.RNGCryptoServiceProvider]::new()
    $rng2.GetBytes($stateBytes)
    $rng2.Dispose()
    $state = & $toBase64Url $stateBytes

    $port = 1455
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://localhost:$port/")
    try {
        $listener.Start()
    }
    catch {
        $port = 1457
        $listener = New-Object System.Net.HttpListener
        $listener.Prefixes.Add("http://localhost:$port/")
        try {
            $listener.Start()
        }
        catch {
            Write-Error "Cannot start HTTP listener on port 1455 or 1457: $($_.Exception.Message)"
            return
        }
    }

    $redirectUri = "http://localhost:$port/auth/callback"
    Write-Verbose "HTTP listener started on port $port"

    $scope = if ($RemoteControlEnrollment) {
        'codex.remote_control.enroll'
    }
    else {
        'openid profile email offline_access api.connectors.read api.connectors.invoke'
    }
    $authorizeParameters = [ordered]@{
        response_type               = 'code'
        client_id                   = $ClientId
        redirect_uri                = $redirectUri
        scope                       = $scope
        code_challenge              = $codeChallenge
        code_challenge_method       = 'S256'
        state                       = $state
        codex_cli_simplified_flow   = 'true'
        originator                  = 'CodexArsenal'
    }
    if ($RemoteControlEnrollment) {
        $authorizeParameters['reauth'] = 'remote_control'
        $authorizeParameters['max_age'] = '0'
    }
    else {
        $authorizeParameters['id_token_add_organizations'] = 'true'
    }
    if ($AccountId) {
        $authorizeParameters['allowed_workspace_id'] = $AccountId
        if ($RemoteControlEnrollment) {
            $authorizeParameters['current_workspace_id'] = $AccountId
        }
    }
    $authorizeUrl = 'https://auth.openai.com/oauth/authorize?' + (($authorizeParameters.GetEnumerator() | ForEach-Object {
        "$([Uri]::EscapeDataString([string]$_.Key))=$([Uri]::EscapeDataString([string]$_.Value))"
    }) -join '&')

    Write-Host "Opening browser for login..." -ForegroundColor Cyan
    Write-Host "If the browser does not open, navigate to:" -ForegroundColor Yellow
    Write-Host $authorizeUrl -ForegroundColor Gray
    Start-Process $authorizeUrl

    Write-Verbose "Waiting for OAuth callback (timeout: ${TimeoutSeconds}s)..."
    $authCode = $null
    $callbackError = $null

    $asyncResult = $listener.BeginGetContext($null, $null)
    $waited = $asyncResult.AsyncWaitHandle.WaitOne($TimeoutSeconds * 1000)

    if (-not $waited) {
        $listener.Stop()
        $listener.Close()
        Write-Error "Login timed out after ${TimeoutSeconds} seconds."
        return
    }

    try {
        $context = $listener.EndGetContext($asyncResult)
        $request = $context.Request
        $query = $request.QueryString

        $returnedState = $query['state']
        if ($returnedState -ne $state) {
            $callbackError = "State mismatch (CSRF check failed)"
        }
        elseif ($query['error']) {
            $callbackError = "OAuth error: $($query['error']) - $($query['error_description'])"
        }
        else {
            $authCode = $query['code']
        }

        $responseHtml = if ($authCode) {
            '<html><body><h2>Login successful!</h2><p>You can close this tab and return to PowerShell.</p></body></html>'
        }
        else {
            "<html><body><h2>Login failed</h2><p>$callbackError</p></body></html>"
        }
        $responseBytes = [System.Text.Encoding]::UTF8.GetBytes($responseHtml)
        $context.Response.ContentType = 'text/html'
        $context.Response.ContentLength64 = $responseBytes.Length
        $context.Response.OutputStream.Write($responseBytes, 0, $responseBytes.Length)
        $context.Response.Close()
    }
    catch {
        $callbackError = $_.Exception.Message
    }
    finally {
        $listener.Stop()
        $listener.Close()
    }

    if ($callbackError) {
        Write-Error "Login callback failed: $callbackError"
        return
    }
    if (-not $authCode) {
        Write-Error "No authorization code received."
        return
    }

    Write-Verbose "Authorization code received, exchanging for tokens..."

    $tokenBody = @{
        grant_type    = 'authorization_code'
        code          = $authCode
        redirect_uri  = $redirectUri
        client_id     = $ClientId
        code_verifier = $codeVerifier
    }
    $formBody = ($tokenBody.GetEnumerator() | ForEach-Object {
        "$([Uri]::EscapeDataString($_.Key))=$([Uri]::EscapeDataString($_.Value))"
    }) -join '&'

    try {
        $tokenResponse = Invoke-RestMethod -Method Post `
            -Uri 'https://auth.openai.com/oauth/token' `
            -ContentType 'application/x-www-form-urlencoded' `
            -Body $formBody -ErrorAction Stop
    }
    catch {
        $errBody = $null
        try { $errBody = $_.ErrorDetails.Message } catch {}
        $msg = $_.Exception.Message
        if ($errBody) { $msg = "$msg - $errBody" }
        Write-Error "Token exchange failed: $msg"
        return
    }

    $resolvedAccountId = $AccountId
    if ($tokenResponse.id_token) {
        try {
            $parts = $tokenResponse.id_token.Split('.')
            if ($parts.Count -ge 2) {
                $payloadB64 = $parts[1]
                switch ($payloadB64.Length % 4) {
                    2 { $payloadB64 += '==' }
                    3 { $payloadB64 += '=' }
                }
                $payloadB64 = $payloadB64.Replace('-', '+').Replace('_', '/')
                $payloadJson = [System.Text.Encoding]::UTF8.GetString(
                    [Convert]::FromBase64String($payloadB64))
                $claims = $payloadJson | ConvertFrom-Json
                $resolvedAccountId = $claims.'https://api.openai.com/auth'.chatgpt_account_id
                if (-not $resolvedAccountId) { $resolvedAccountId = $claims.chatgpt_account_id }
            }
        }
        catch {
            Write-Verbose "Could not parse id_token for account_id: $($_.Exception.Message)"
        }
    }

    Write-Verbose "Token exchange complete. AccountId=$resolvedAccountId"

    [PSCustomObject]@{
        AccessToken  = $tokenResponse.access_token
        RefreshToken = $tokenResponse.refresh_token
        IdToken      = $tokenResponse.id_token
        AccountId    = $resolvedAccountId
        Purpose      = if ($RemoteControlEnrollment) { 'RemoteControlEnrollment' } else { 'NormalLogin' }
        RawResponse  = $tokenResponse
    }
}
