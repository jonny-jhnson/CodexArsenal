function Get-CodexTool {
    <#
    .SYNOPSIS
        Lists MCP tools exposed to the selected ChatGPT account.

    .DESCRIPTION
        Lists tools from the ChatGPT WHAM apps MCP endpoint. If SessionId is omitted, the function
        initializes a new MCP session automatically. Pass a session returned by Connect-CodexMcp to
        reuse an existing session.

    .PARAMETER AccessToken
        Normal ChatGPT access token used to authenticate the MCP request.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent with the MCP request.

    .PARAMETER SessionId
        Optional MCP session id returned by Connect-CodexMcp. If omitted, a new session is created.

    .PARAMETER AppsUrl
        ChatGPT WHAM apps MCP endpoint.

    .PARAMETER ProtocolVersion
        MCP protocol version used to initialize and communicate with the session.

    .EXAMPLE
        Get-CodexTool -AccessToken $accessToken -AccountId $accountId

        Creates a new MCP session and lists the available tools.

    .EXAMPLE
        $session = Connect-CodexMcp -AccessToken $accessToken -AccountId $accountId
        Get-CodexTool -AccessToken $accessToken -AccountId $accountId -SessionId $session

        Reuses an existing MCP session to list the available tools.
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
        $ProtocolVersion = '2025-06-18',

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $SessionId
    )

    try {
        # Use a local: never reassign the [ValidateNotNullOrEmpty()] $SessionId param, since a
        # stateless server yields an empty session and an empty header is correct (omitted).
        $session = $SessionId
        if (-not $session) {
            $session = Connect-CodexMcp -AccessToken $AccessToken -AccountId $AccountId `
                -AppsUrl $AppsUrl -ProtocolVersion $ProtocolVersion
        }

        (Invoke-CodexMcp -AccessToken $AccessToken -AccountId $AccountId `
            -AppsUrl $AppsUrl -ProtocolVersion $ProtocolVersion `
            -Method 'tools/list' -Params @{} -SessionId $session).Result.tools
    }
    catch {
        Write-Error "MCP tools/list request failed: $($_.Exception.Message)"
    }
}
