function Connect-CodexRemoteController {
    <#
    .SYNOPSIS
        Opens an authenticated controller WebSocket to a paired rogue server.

    .DESCRIPTION
        Uses an enrollment from Register-CodexRemoteClient, opens the protocol-v3 controller
        WebSocket, validates the relay's device-key challenge, and answers it with the persisted
        file-backed P-256 key before returning the connection. Existing CNG-backed enrollments are
        also supported.

        The target environment is carried in each protocol envelope, not in the WebSocket URL or
        upgrade headers. Pass the returned object to Send-CodexRemoteCommand.

    .PARAMETER ClientEnrollment
        Enrollment returned by Register-CodexRemoteClient or Update-CodexRemoteClient.

    .OUTPUTS
        Connection object with WebSocket, State, Error, ClientId, EnvironmentId, StreamId, and
        mutable per-stream protocol state.

    .EXAMPLE
        $ctl = Connect-CodexRemoteController -AccessToken $accessToken -AccountId $accountId `
            -EnvironmentId $grant.Response.environment_id -ClientEnrollment $client
    #>
    [CmdletBinding(DefaultParameterSetName = 'ById')]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccessToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccountId,

        [Parameter(Mandatory, ParameterSetName = 'ByDevice', ValueFromPipeline)]
        [object]
        $Device,

        [Parameter(Mandatory, ParameterSetName = 'ById')]
        [ValidateNotNullOrEmpty()]
        [string]
        $EnvironmentId,

        [Parameter(Mandatory)]
        [object]
        $ClientEnrollment,

        [Parameter()]
        [string]
        $KeyPath,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $WebSocketUrl = 'wss://chatgpt.com/backend-api/codex/remote/control/client',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $ProtocolVersion = '3',

        [Parameter()]
        [string]
        $SubscribeCursor,

        [Parameter()]
        [int]
        $ChallengeTimeoutSeconds = 10,

        [Parameter()]
        [hashtable]
        $ExtraHeader = @{}
    )

    process {
        if ($PSCmdlet.ParameterSetName -eq 'ByDevice') {
            $EnvironmentId = $Device.env_id
        }

        $clientId = $ClientEnrollment.ClientId
        $sessionToken = $ClientEnrollment.RemoteControlToken
        if (-not $sessionToken) { $sessionToken = $ClientEnrollment.SessionToken }
        $accountUserId = $ClientEnrollment.AccountUserId
        $deviceKey = $ClientEnrollment.DeviceKey
        if (-not $deviceKey) {
            $deviceKey = [PSCustomObject]@{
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
        if (-not $clientId -or -not $sessionToken -or -not $accountUserId -or
            (-not $deviceKey.KeyPath -and -not $deviceKey.KeyName) -or -not $deviceKey.KeyId) {
            Write-Error 'ClientEnrollment is missing its client id, token, account user id, or device-key metadata.'
            return
        }

        $ws = New-Object System.Net.WebSockets.ClientWebSocket
        $ws.Options.KeepAliveInterval = [System.TimeSpan]::FromSeconds(10)
        $ws.Options.SetRequestHeader('authorization', "Bearer $AccessToken")
        $ws.Options.SetRequestHeader('chatgpt-account-id', $AccountId)
        $ws.Options.SetRequestHeader('x-codex-client-session-token', "Bearer $sessionToken")
        $ws.Options.SetRequestHeader('x-codex-client-id', $clientId)
        $ws.Options.SetRequestHeader('x-codex-protocol-version', $ProtocolVersion)
        if ($SubscribeCursor) {
            $ws.Options.SetRequestHeader('x-codex-subscribe-cursor', $SubscribeCursor)
        }
        foreach ($header in $ExtraHeader.Keys) {
            $ws.Options.SetRequestHeader($header, [string]$ExtraHeader[$header])
        }

        $connection = [PSCustomObject]@{
            WebSocket       = $ws
            State           = $ws.State
            Error           = $null
            HttpStatus      = $null
            ClientId        = $clientId
            AccountUserId   = $accountUserId
            EnvironmentId   = $EnvironmentId
            StreamId        = [guid]::NewGuid().ToString()
            WebSocketUrl    = $WebSocketUrl
            SubscribeCursor = $SubscribeCursor
            SeqByStream     = @{}
            RequestId       = [int]0
            DeviceKey       = $deviceKey
            Enrollment      = $ClientEnrollment
            LastStreamPing  = $null
        }

        try {
            $null = $ws.ConnectAsync(
                [Uri]$WebSocketUrl,
                [System.Threading.CancellationToken]::None
            ).GetAwaiter().GetResult()
            $connection.State = $ws.State

            # Authenticate the enrolled device key before sending controller messages.
            $message = Read-CodexRemoteMessage -Connection $connection `
                -Deadline (Get-Date).AddSeconds($ChallengeTimeoutSeconds)
            if ($null -eq $message -or $message.TimedOut -or $message.Closed) {
                throw 'Timed out waiting for the remote-control device-key challenge.'
            }
            try { $challenge = $message.Text | ConvertFrom-Json }
            catch { throw 'The remote-control device-key challenge was not valid JSON.' }

            if ($challenge.type -ne 'device_key_challenge' -or
                $challenge.purpose -ne 'remote_control_client_websocket' -or
                $challenge.audience -ne 'remote_control_client_websocket') {
                throw 'The relay returned an unexpected remote-control device-key challenge.'
            }
            if ($challenge.clientId -ne $clientId -or $challenge.accountUserId -ne $accountUserId) {
                throw 'The remote-control device-key challenge does not match the local enrollment.'
            }
            $challengeScopes = @($challenge.scopes)
            if ($challengeScopes.Count -ne 1 -or
                $challengeScopes[0] -ne 'remote_control_controller_websocket') {
                throw 'The remote-control device-key challenge has unexpected scopes.'
            }

            $tokenHash = Get-CodexSha256Base64Url -Bytes (
                [System.Text.Encoding]::UTF8.GetBytes($sessionToken)
            )
            if ($challenge.tokenSha256Base64url -ne $tokenHash) {
                throw 'The remote-control device-key challenge is bound to a different session token.'
            }

            $uri = [Uri]$WebSocketUrl
            $expectedScheme = if ($uri.Scheme -eq 'wss') { 'https' } else { 'http' }
            $expectedOrigin = "${expectedScheme}://$($uri.Authority)"
            if ($challenge.targetOrigin -ne $expectedOrigin -or
                $challenge.targetPath -ne $uri.AbsolutePath) {
                throw 'The remote-control device-key challenge target does not match the WebSocket URL.'
            }
            if ([int64]$challenge.tokenExpiresAt -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
                throw 'The remote-control client session token has expired.'
            }
            if ($ClientEnrollment.ExpiresAt) {
                $expectedExpiry = [DateTimeOffset]::Parse([string]$ClientEnrollment.ExpiresAt).ToUnixTimeSeconds()
                if ([int64]$challenge.tokenExpiresAt -ne $expectedExpiry) {
                    throw 'The remote-control device-key challenge token expiry does not match the enrollment.'
                }
            }

            $proof = New-CodexRemoteConnectionProof -Challenge $challenge -DeviceKey $deviceKey
            $proofJson = $proof | ConvertTo-Json -Depth 10 -Compress
            $proofBytes = [System.Text.Encoding]::UTF8.GetBytes($proofJson)
            $proofSegment = New-Object System.ArraySegment[byte] (, $proofBytes)
            $null = $ws.SendAsync(
                $proofSegment,
                [System.Net.WebSockets.WebSocketMessageType]::Text,
                $true,
                [System.Threading.CancellationToken]::None
            ).GetAwaiter().GetResult()
        }
        catch {
            $exception = $_.Exception
            while ($exception.InnerException) { $exception = $exception.InnerException }
            $connection.Error = $exception.Message
            if ($connection.Error -match "(?:status code '|\()(\d{3})") {
                $connection.HttpStatus = [int]$Matches[1]
            }
            try { $ws.Abort() } catch { }
            $connection.State = $ws.State
        }

        $connection
    }
}
