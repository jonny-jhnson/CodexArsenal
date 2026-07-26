function Get-CodexRemoteDevice {
    <#
    .SYNOPSIS
        Enumerates the remote-control devices (environments) enrolled under a ChatGPT account.

    .DESCRIPTION
        Performs a GET against the WHAM remote-control 'environments' collection, which the backend
        returns as the set of enrolled devices for the authenticated account. Requires ChatGPT
        (OAuth) auth - an access token and account id (see Get-CodexTokens).

        The function returns the device records as the backend supplies them. If the response wraps
        the records in a 'data' array (the backend's list convention), that array is returned;
        otherwise the raw response is passed through.

    .PARAMETER AccessToken
        Bearer ChatGPT access token. Required.

    .PARAMETER AccountId
        The ChatGPT account id, sent as the 'chatgpt-account-id' header. Required.

    .PARAMETER EnvironmentsUrl
        The environments collection endpoint. Defaults to
        https://chatgpt.com/backend-api/wham/remote/control/environments.

    .OUTPUTS
        The device/environment records returned by the backend (PSCustomObject per device), or
        nothing on a failed request.

    .EXAMPLE
        $tokens = Get-CodexTokens -RefreshToken $env:CODEX_REFRESH_TOKEN
        Get-CodexRemoteDevice -AccessToken $tokens.AccessToken -AccountId $accountId

        Lists every device enrolled in remote control under the account.

    .EXAMPLE
        Get-CodexRemoteDevice -AccessToken $t -AccountId $a | Format-Table

        Tabulates the enrolled devices.

    .NOTES
        Device record fields are defined by the backend and not validated here.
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
        $EnvironmentsUrl = 'https://chatgpt.com/backend-api/wham/remote/control/environments'
    )

    $headers = @{
        'Authorization'      = "Bearer $AccessToken"
        'chatgpt-account-id' = $AccountId
    }

    try {
        $response = Invoke-RestMethod `
            -Method Get `
            -Uri $EnvironmentsUrl `
            -Headers $headers `
            -ErrorAction Stop

        if ($null -ne $response.data) {
            $response.data
        }
        else {
            $response
        }
    }
    catch {
        $errorMessage = $_.Exception.Message
        Write-Error "Codex remote device enumeration failed: $errorMessage"
    }
}
