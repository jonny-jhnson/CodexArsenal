function Get-CodexTokens {
    <#
    .SYNOPSIS
        Exchanges a Codex (ChatGPT) OAuth refresh token for a fresh set of tokens (access, refresh, id).

    .DESCRIPTION
        Calls the OpenAI OAuth token endpoint using the refresh_token grant.

    .PARAMETER RefreshToken
        The OAuth refresh token obtained from a prior Codex/ChatGPT login. Required.

    .PARAMETER ClientId
        The OAuth client identifier. Defaults to the Codex CLI public client id and rarely
        needs to be overridden.

    .PARAMETER Uri
        The OAuth token endpoint. Defaults to https://auth.openai.com/oauth/token.

    .OUTPUTS
        PSCustomObject with AccessToken, RefreshToken, IdToken, and Scope properties.

    .EXAMPLE
        $tokens = Get-CodexTokens -RefreshToken $env:CODEX_REFRESH_TOKEN
        $tokens.AccessToken

        Refreshes tokens using a refresh token stored in an environment variable and prints
        the new access token.

    .EXAMPLE
        $tokens = Get-CodexTokens -RefreshToken $rt
        $reg = Register-CodexRemoteServer -AccessToken $tokens.AccessToken `
            -AccountId $accountId -Name 'RogueVM'

        Refreshes tokens and uses the access token to enroll a rogue server.

    .NOTES
        The OAuth response rotates the refresh token; persist $tokens.RefreshToken for the
        next refresh rather than reusing the original.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $RefreshToken,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $ClientId = 'app_EMoamEEZ73f0CkXaXp7hrann',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $Uri = 'https://auth.openai.com/oauth/token'
    )

    $body = @{
        client_id     = $ClientId
        grant_type    = 'refresh_token'
        refresh_token = $RefreshToken
    } | ConvertTo-Json -Compress

    try {
        $response = Invoke-RestMethod -Method Post -Uri $Uri `
            -ContentType 'application/json' -Body $body -ErrorAction Stop
    }
    catch {
        $detail = $null
        try { $detail = $_.ErrorDetails.Message } catch { }
        $message = $_.Exception.Message
        if ($detail) { $message = "$message - $detail" }
        Write-Error "Token refresh failed: $message"
        return
    }

    [PSCustomObject]@{
        AccessToken  = $response.access_token
        RefreshToken = $response.refresh_token
        IdToken      = $response.id_token
        Scope        = $response.scope
    }
}
