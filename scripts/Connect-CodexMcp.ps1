function Connect-CodexMcp {
    <#
    .SYNOPSIS
        Opens a ChatGPT WHAM apps MCP session and returns its session id.

    .DESCRIPTION
        Sends initialize followed by notifications/initialized. The returned session id is used by
        subsequent Invoke-CodexMcp calls.

    .PARAMETER AccessToken
        Normal ChatGPT access token used to authenticate the MCP session.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent with the MCP requests.

    .PARAMETER AppsUrl
        ChatGPT WHAM apps MCP endpoint.

    .PARAMETER ProtocolVersion
        MCP protocol version requested during initialization.

    .OUTPUTS
        String containing the MCP session id.

    .EXAMPLE
        $session = Connect-CodexMcp -AccessToken $accessToken -AccountId $accountId
        $session

        Initializes an MCP session and returns its session id.

    .EXAMPLE
        $session = Connect-CodexMcp -AccessToken $accessToken -AccountId $accountId
        Get-CodexTool -AccessToken $accessToken -AccountId $accountId -SessionId $session

        Initializes a session and reuses it with a higher-level MCP command.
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
        $AppsUrl = 'https://chatgpt.com/backend-api/wham/apps',

        [Parameter()]
        [ValidateSet('2025-06-18', '2025-11-25')]
        [string]
        $ProtocolVersion = '2025-06-18'
    )

    $init = Invoke-CodexMcp -AccessToken $AccessToken -AccountId $AccountId `
        -AppsUrl $AppsUrl -ProtocolVersion $ProtocolVersion -Method 'initialize' -Params @{
            protocolVersion = $ProtocolVersion
            capabilities    = @{}
            clientInfo      = @{ name = 'CodexArsenal'; version = '1.0' }
        }

    if (-not $init.SessionId) {
        throw 'MCP initialize did not return an Mcp-Session-Id.'
    }

    Invoke-CodexMcp -AccessToken $AccessToken -AccountId $AccountId `
        -AppsUrl $AppsUrl -ProtocolVersion $ProtocolVersion `
        -Method 'notifications/initialized' -SessionId $init.SessionId | Out-Null

    $init.SessionId
}
