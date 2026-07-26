function Remove-CodexRemoteDevice {
    <#
    .SYNOPSIS
        Unenrolls (deletes) a remote-control device from the account by its environment id.

    .DESCRIPTION
        Sends a DELETE to the WHAM remote-control 'environments/{env_id}' endpoint, removing the
        device record from the account. This is the unenroll operation - the device disappears from
        Get-CodexRemoteDevice. Requires ChatGPT (OAuth) auth: an access token and account id.

        Destructive: supports -WhatIf and -Confirm. Accepts the device's env_id from the pipeline
        (e.g. piping records from Get-CodexRemoteDevice's .items).

    .PARAMETER AccessToken
        Bearer ChatGPT access token. Required.

    .PARAMETER AccountId
        The ChatGPT account id, sent as the 'chatgpt-account-id' header. Required.

    .PARAMETER EnvironmentId
        The device's env_id to remove. Required; binds from a piped object's 'env_id' property.

    .PARAMETER EnvironmentsUrl
        The environments collection endpoint. Defaults to
        https://chatgpt.com/backend-api/wham/remote/control/environments. The env id is appended.

    .OUTPUTS
        PSCustomObject with EnvironmentId, StatusCode, and Removed, or nothing on a failed request.

    .EXAMPLE
        Remove-CodexRemoteDevice -AccessToken $t -AccountId $a -EnvironmentId 'env_e_6a34...'

        Unenrolls the device with that env id.

    .EXAMPLE
        (Get-CodexRemoteDevice -AccessToken $t -AccountId $a).items |
            Where-Object display_name -eq 'RogueVM' |
            Remove-CodexRemoteDevice -AccessToken $t -AccountId $a

        Finds the device named RogueVM and unenrolls it (env_id binds from the pipeline).

    .NOTES
        On a failed HTTP request the function writes a non-terminating error and returns nothing.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccessToken,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $AccountId,

        [Parameter(Mandatory, ValueFromPipelineByPropertyName)]
        [Alias('env_id')]
        [ValidateNotNullOrEmpty()]
        [string]
        $EnvironmentId,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $EnvironmentsUrl = 'https://chatgpt.com/backend-api/wham/remote/control/environments'
    )

    process {
        $uri = "$EnvironmentsUrl/$EnvironmentId"
        $headers = @{
            'Authorization'      = "Bearer $AccessToken"
            'chatgpt-account-id' = $AccountId
        }

        if (-not $PSCmdlet.ShouldProcess($EnvironmentId, 'Unenroll remote-control device (DELETE)')) {
            return
        }

        try {
            $response = Invoke-WebRequest `
                -Method Delete `
                -Uri $uri `
                -Headers $headers `
                -UseBasicParsing `
                -ErrorAction Stop

            [PSCustomObject]@{
                EnvironmentId = $EnvironmentId
                StatusCode    = $response.StatusCode
                Removed       = $true
            }
        }
        catch {
            $errorMessage = $_.Exception.Message
            Write-Error "Codex remote device removal failed for '$EnvironmentId': $errorMessage"
        }
    }
}
