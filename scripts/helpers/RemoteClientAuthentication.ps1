function ConvertTo-CodexBase64Url {
    param (
        [Parameter(Mandatory)]
        [byte[]]
        $Bytes
    )

    [Convert]::ToBase64String($Bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=')
}

function Get-CodexSha256Base64Url {
    param (
        [Parameter(Mandatory)]
        [byte[]]
        $Bytes
    )

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        ConvertTo-CodexBase64Url -Bytes $sha256.ComputeHash($Bytes)
    }
    finally {
        $sha256.Dispose()
    }
}

function ConvertFrom-CodexJwtPayload {
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Token
    )

    $parts = $Token.Split('.')
    if ($parts.Count -lt 2 -or [string]::IsNullOrWhiteSpace($parts[1])) {
        throw 'The supplied token is not a JWT.'
    }
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) {
        2 { $payload += '==' }
        3 { $payload += '=' }
    }
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload))
    $json | ConvertFrom-Json
}

function Get-CodexTokenAccountIdentity {
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $Token
    )

    $claims = ConvertFrom-CodexJwtPayload -Token $Token
    $auth = $claims.'https://api.openai.com/auth'
    $accountId = $auth.chatgpt_account_id
    if (-not $accountId) { $accountId = $auth.account_id }
    $accountUserId = $auth.chatgpt_account_user_id
    if (-not $accountUserId) { $accountUserId = $auth.account_user_id }

    [PSCustomObject]@{
        Claims        = $claims
        AccountId     = $accountId
        AccountUserId = $accountUserId
        AuthUserId    = $auth.user_id
        Subject       = $claims.sub
    }
}

function Assert-CodexRemoteStepUpToken {
    param (
        [Parameter(Mandatory)]
        [string]
        $Token,

        [Parameter()]
        [string]
        $ExpectedAccountUserId
    )

    $identity = Get-CodexTokenAccountIdentity -Token $Token
    $claims = $identity.Claims
    $accountUserId = $identity.AccountUserId
    if (-not $accountUserId) {
        throw 'The remote-control authorization token is missing its account user id.'
    }
    if ($ExpectedAccountUserId -and $accountUserId -ne $ExpectedAccountUserId) {
        throw 'The remote-control authorization token belongs to a different account user.'
    }

    $scopes = @()
    if ($claims.scope) { $scopes += @(([string]$claims.scope) -split '\s+' | Where-Object { $_ }) }
    if ($claims.scp) { $scopes += @($claims.scp) }
    if ($scopes -notcontains 'codex.remote_control.enroll') {
        throw 'The step-up token is missing the codex.remote_control.enroll scope.'
    }

    $nowSeconds = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if (-not $claims.iat -or ($nowSeconds - [int64]$claims.iat) -gt 300) {
        throw 'The remote-control authorization token is older than five minutes.'
    }
    if (-not $claims.pwd_auth_time) {
        throw 'The remote-control authorization token is missing password authentication time.'
    }
    $passwordAuthSeconds = [int64]$claims.pwd_auth_time
    if ($passwordAuthSeconds -gt 9999999999) {
        $passwordAuthSeconds = [Math]::Floor($passwordAuthSeconds / 1000)
    }
    if (($nowSeconds - $passwordAuthSeconds) -gt 300) {
        throw 'The remote-control authorization token does not contain a recent password authentication.'
    }

    [PSCustomObject]@{
        Claims        = $claims
        AccountUserId = $accountUserId
        Scopes        = $scopes
    }
}

function ConvertTo-CodexDerEcdsaSignature {
    param (
        [Parameter(Mandatory)]
        [byte[]]
        $Signature
    )

    # ECDsaCng returns IEEE P1363 (r || s) on Windows PowerShell 5.1. Accept an
    # already-DER signature as well so the helper remains compatible with newer runtimes.
    if ($Signature.Length -gt 8 -and $Signature[0] -eq 0x30) {
        return [byte[]]$Signature
    }
    if ($Signature.Length -ne 64) {
        throw "Expected a 64-byte P-256 signature or DER sequence; received $($Signature.Length) bytes."
    }

    $encodeInteger = {
        param([byte[]]$Value)

        $first = 0
        while ($first -lt ($Value.Length - 1) -and $Value[$first] -eq 0) { $first++ }
        $length = $Value.Length - $first
        $needsLeadingZero = (($Value[$first] -band 0x80) -ne 0)
        $encoded = New-Object byte[] (2 + $length + $(if ($needsLeadingZero) { 1 } else { 0 }))
        $encoded[0] = 0x02
        $encoded[1] = [byte]($length + $(if ($needsLeadingZero) { 1 } else { 0 }))
        $offset = 2
        if ($needsLeadingZero) {
            $encoded[$offset] = 0
            $offset++
        }
        [Array]::Copy($Value, $first, $encoded, $offset, $length)
        return [byte[]]$encoded
    }

    $r = New-Object byte[] 32
    $s = New-Object byte[] 32
    [Array]::Copy($Signature, 0, $r, 0, 32)
    [Array]::Copy($Signature, 32, $s, 0, 32)
    $rDer = [byte[]](& $encodeInteger $r)
    $sDer = [byte[]](& $encodeInteger $s)
    $bodyLength = $rDer.Length + $sDer.Length
    if ($bodyLength -gt 127) { throw 'Unexpected P-256 DER signature length.' }

    $der = New-Object byte[] (2 + $bodyLength)
    $der[0] = 0x30
    $der[1] = [byte]$bodyLength
    [Array]::Copy($rDer, 0, $der, 2, $rDer.Length)
    [Array]::Copy($sDer, 0, $der, 2 + $rDer.Length, $sDer.Length)
    return [byte[]]$der
}

function Get-CodexRemotePublicKeySpki {
    param (
        [Parameter(Mandatory)]
        [System.Security.Cryptography.CngKey]
        $Key
    )

    $blob = $Key.Export([System.Security.Cryptography.CngKeyBlobFormat]::EccPublicBlob)
    if ($blob.Length -lt 72) { throw 'The CNG ECDSA public-key blob is incomplete.' }
    $coordinateLength = [BitConverter]::ToInt32($blob, 4)
    if ($coordinateLength -ne 32 -or $blob.Length -ne (8 + (2 * $coordinateLength))) {
        throw "Expected a P-256 CNG public key; received coordinate length $coordinateLength."
    }

    # SubjectPublicKeyInfo prefix for id-ecPublicKey + prime256v1 followed by the
    # uncompressed SEC1 point marker and the CNG X/Y coordinates.
    $prefix = [byte[]]@(
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D,
        0x02, 0x01, 0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01,
        0x07, 0x03, 0x42, 0x00, 0x04
    )
    $spki = New-Object byte[] ($prefix.Length + (2 * $coordinateLength))
    [Array]::Copy($prefix, 0, $spki, 0, $prefix.Length)
    [Array]::Copy($blob, 8, $spki, $prefix.Length, 2 * $coordinateLength)
    return [byte[]]$spki
}

function New-CodexRemoteDeviceKey {
    param (
        [Parameter()]
        [string]
        $KeyPath
    )

    if (-not $KeyPath) {
        $keyDirectory = Join-Path $env:USERPROFILE '.codex-arsenal\keys'
        $KeyPath = Join-Path $keyDirectory ("remote-control-{0}.json" -f [guid]::NewGuid().ToString('N'))
    }
    $KeyPath = [IO.Path]::GetFullPath($KeyPath)
    if ([IO.File]::Exists($KeyPath)) {
        throw "Device key file already exists: $KeyPath"
    }
    $directory = [IO.Path]::GetDirectoryName($KeyPath)
    if ($directory -and -not [IO.Directory]::Exists($directory)) {
        [IO.Directory]::CreateDirectory($directory) | Out-Null
    }

    $keyId = "CodexArsenal.RemoteControl.$([guid]::NewGuid().ToString('N'))"
    $temporaryKeyName = "CodexArsenal.Export.$([guid]::NewGuid().ToString('N'))"
    $provider = [System.Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider
    $parameters = New-Object System.Security.Cryptography.CngKeyCreationParameters
    $parameters.Provider = $provider
    $parameters.KeyUsage = [System.Security.Cryptography.CngKeyUsages]::Signing
    $parameters.ExportPolicy = [System.Security.Cryptography.CngExportPolicies]::AllowPlaintextExport

    $key = [System.Security.Cryptography.CngKey]::Create(
        [System.Security.Cryptography.CngAlgorithm]::ECDsaP256,
        $temporaryKeyName,
        $parameters
    )
    try {
        $spki = Get-CodexRemotePublicKeySpki -Key $key
        $publicKey = [Convert]::ToBase64String($spki)
        $privateBlob = $key.Export([System.Security.Cryptography.CngKeyBlobFormat]::EccPrivateBlob)
        $keyFile = [ordered]@{
            format                                  = 'codex-arsenal-device-key-v1'
            key_id                                  = $keyId
            algorithm                               = 'ecdsa_p256_sha256'
            protection_class                        = 'os_protected_nonextractable'
            public_key_spki_der_base64              = $publicKey
            private_key_cng_eccprivateblob_base64   = [Convert]::ToBase64String($privateBlob)
            created_at                              = [DateTimeOffset]::UtcNow.ToString('o')
        }
        [IO.File]::WriteAllText(
            $KeyPath,
            ($keyFile | ConvertTo-Json -Depth 5),
            (New-Object System.Text.UTF8Encoding($false))
        )

        # The key is intentionally exportable, but restrict the original copy to the current user.
        # A copied file may inherit different ACLs and must be protected by the operator.
        try {
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            $security = New-Object System.Security.AccessControl.FileSecurity
            $security.SetOwner($identity.User)
            $security.SetAccessRuleProtection($true, $false)
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $identity.User,
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $security.AddAccessRule($rule)
            [IO.File]::SetAccessControl($KeyPath, $security)
        }
        catch { }

        [PSCustomObject]@{
            KeyId                     = $keyId
            KeyName                   = $null
            KeyPath                   = $KeyPath
            Provider                  = $provider.Provider
            Storage                   = 'exportable_file'
            Algorithm                 = 'ecdsa_p256_sha256'
            ProtectionClass           = 'os_protected_nonextractable'
            PublicKeySpkiDerBase64    = $publicKey
        }
    }
    catch {
        try { if ([IO.File]::Exists($KeyPath)) { [IO.File]::Delete($KeyPath) } } catch { }
        throw
    }
    finally {
        try { $key.Delete() } catch { }
        $key.Dispose()
    }
}

function Remove-CodexRemoteDeviceKey {
    param (
        [Parameter()]
        [string]
        $KeyName,

        [Parameter()]
        [string]
        $KeyPath,

        [Parameter()]
        [object]
        $DeviceKey
    )

    if ($DeviceKey) {
        if (-not $KeyName) { $KeyName = $DeviceKey.KeyName }
        if (-not $KeyPath) { $KeyPath = $DeviceKey.KeyPath }
    }
    if ($KeyPath -and [IO.File]::Exists($KeyPath)) {
        [IO.File]::Delete($KeyPath)
    }
    if (-not $KeyName) { return }
    $provider = [System.Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider
    if ([System.Security.Cryptography.CngKey]::Exists($KeyName, $provider)) {
        $key = [System.Security.Cryptography.CngKey]::Open($KeyName, $provider)
        try { $key.Delete() }
        finally { $key.Dispose() }
    }
}

function Invoke-CodexRemoteDeviceKeySign {
    param (
        [Parameter(Mandatory)]
        [object]
        $DeviceKey,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]
        $Payload
    )

    $signedObject = [ordered]@{
        domain  = 'codex-device-key-sign-payload/v1'
        payload = $Payload
    }
    $signedJson = $signedObject | ConvertTo-Json -Depth 20 -Compress
    $signedBytes = [System.Text.Encoding]::UTF8.GetBytes($signedJson)

    $key = $null
    if ($DeviceKey.KeyPath) {
        if (-not [IO.File]::Exists([string]$DeviceKey.KeyPath)) {
            throw "Device key file not found: $($DeviceKey.KeyPath)"
        }
        $stored = [IO.File]::ReadAllText([string]$DeviceKey.KeyPath) | ConvertFrom-Json
        if ($stored.format -ne 'codex-arsenal-device-key-v1' -or
            $stored.key_id -ne $DeviceKey.KeyId -or
            $stored.algorithm -ne $DeviceKey.Algorithm -or
            $stored.public_key_spki_der_base64 -ne $DeviceKey.PublicKeySpkiDerBase64 -or
            -not $stored.private_key_cng_eccprivateblob_base64) {
            throw 'Device key file does not match the enrolled client identity.'
        }
        $privateBlob = [Convert]::FromBase64String(
            [string]$stored.private_key_cng_eccprivateblob_base64
        )
        $key = [System.Security.Cryptography.CngKey]::Import(
            $privateBlob,
            [System.Security.Cryptography.CngKeyBlobFormat]::EccPrivateBlob
        )
    }
    elseif ($DeviceKey.KeyName) {
        # Backward compatibility for controllers enrolled before file-backed keys became default.
        $provider = [System.Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider
        $key = [System.Security.Cryptography.CngKey]::Open($DeviceKey.KeyName, $provider)
    }
    else {
        throw 'Device key metadata contains neither KeyPath nor KeyName.'
    }
    $ecdsa = New-Object System.Security.Cryptography.ECDsaCng($key)
    try {
        $signature = $ecdsa.SignData(
            $signedBytes,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256
        )
        $derSignature = [byte[]](ConvertTo-CodexDerEcdsaSignature -Signature $signature)
        [PSCustomObject]@{
            Algorithm             = 'ecdsa_p256_sha256'
            SignatureDerBase64    = [Convert]::ToBase64String($derSignature)
            SignedPayloadBase64   = [Convert]::ToBase64String($signedBytes)
            SignedPayloadJson     = $signedJson
        }
    }
    finally {
        $ecdsa.Dispose()
        $key.Dispose()
    }
}

function Get-CodexRemoteDeviceIdentityHash {
    param (
        [Parameter(Mandatory)]
        [object]
        $DeviceKey
    )

    $identity = [ordered]@{
        algorithm                  = $DeviceKey.Algorithm
        keyId                     = $DeviceKey.KeyId
        protectionClass           = $DeviceKey.ProtectionClass
        publicKeySpkiDerBase64     = $DeviceKey.PublicKeySpkiDerBase64
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(
        ($identity | ConvertTo-Json -Depth 5 -Compress)
    )
    Get-CodexSha256Base64Url -Bytes $bytes
}

function New-CodexRemoteEnrollmentProof {
    param (
        [Parameter(Mandatory)]
        [object]
        $Challenge,

        [Parameter(Mandatory)]
        [object]
        $DeviceKey
    )

    $identityHash = Get-CodexRemoteDeviceIdentityHash -DeviceKey $DeviceKey
    if ($Challenge.device_identity_hash -and $Challenge.device_identity_hash -ne $identityHash) {
        throw 'Remote-control enrollment challenge does not match the local device identity.'
    }

    $payload = [ordered]@{
        accountUserId                  = $Challenge.account_user_id
        audience                       = 'remote_control_client_enrollment'
        challengeExpiresAt             = $Challenge.challenge_expires_at
        challengeId                    = $Challenge.challenge_id
        clientId                       = $Challenge.client_id
        deviceIdentitySha256Base64url  = $identityHash
        nonce                           = $Challenge.nonce
        targetOrigin                    = $Challenge.target_origin
        targetPath                      = $Challenge.target_path
        type                            = 'remoteControlClientEnrollment'
    }
    $signed = Invoke-CodexRemoteDeviceKeySign -DeviceKey $DeviceKey -Payload $payload

    [ordered]@{
        challenge_token       = $Challenge.challenge_token
        key_id                = $DeviceKey.KeyId
        signature_der_base64  = $signed.SignatureDerBase64
        signed_payload_base64 = $signed.SignedPayloadBase64
        algorithm             = $signed.Algorithm
    }
}

function New-CodexRemoteConnectionProof {
    param (
        [Parameter(Mandatory)]
        [object]
        $Challenge,

        [Parameter(Mandatory)]
        [object]
        $DeviceKey
    )

    $payload = [ordered]@{
        accountUserId          = $Challenge.accountUserId
        audience               = $Challenge.audience
        clientId               = $Challenge.clientId
        nonce                  = $Challenge.nonce
        scopes                 = @($Challenge.scopes)
        sessionId              = $Challenge.sessionId
        targetOrigin           = $Challenge.targetOrigin
        targetPath             = $Challenge.targetPath
        tokenExpiresAt         = $Challenge.tokenExpiresAt
        tokenSha256Base64url   = $Challenge.tokenSha256Base64url
        type                   = 'remoteControlClientConnection'
    }
    $signed = Invoke-CodexRemoteDeviceKeySign -DeviceKey $DeviceKey -Payload $payload

    [ordered]@{
        type                  = 'device_key_proof'
        keyId                 = $DeviceKey.KeyId
        signatureDerBase64    = $signed.SignatureDerBase64
        signedPayloadBase64   = $signed.SignedPayloadBase64
        algorithm             = $signed.Algorithm
    }
}
