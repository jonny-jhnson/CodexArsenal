function Invoke-CodexTool {
    <#
    .SYNOPSIS
        Invokes one MCP tool exposed to the selected ChatGPT account.

    .DESCRIPTION
        Invokes a tool through the ChatGPT WHAM apps MCP endpoint. If SessionId is omitted, the
        function initializes a new MCP session automatically. Pass a session returned by
        Connect-CodexMcp to reuse an existing session.

    .PARAMETER AccessToken
        Normal ChatGPT access token used to authenticate the MCP request.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent with the MCP request.

    .PARAMETER Name
        Name of the MCP tool to invoke.

    .PARAMETER Arguments
        Hashtable containing the arguments passed to the selected tool.

    .PARAMETER SessionId
        Optional MCP session id returned by Connect-CodexMcp. If omitted, a new session is created.

    .PARAMETER AppsUrl
        ChatGPT WHAM apps MCP endpoint.

    .PARAMETER ProtocolVersion
        MCP protocol version used to initialize and communicate with the session.

    .EXAMPLE
        Invoke-CodexTool -AccessToken $accessToken -AccountId $accountId `
            -Name 'tool-name' -Arguments @{ value = 'example' }

        Creates a new MCP session and invokes the selected tool.

    .EXAMPLE
        $session = Connect-CodexMcp -AccessToken $accessToken -AccountId $accountId
        Invoke-CodexTool -AccessToken $accessToken -AccountId $accountId `
            -SessionId $session -Name 'tool-name' -Arguments @{ value = 'example' }

        Reuses an existing MCP session to invoke the selected tool.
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
        $Name,

        [Parameter()]
        [hashtable]
        $Arguments = @{},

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
            -Method 'tools/call' -SessionId $session -Params @{
                name      = $Name
                arguments = $Arguments
            }).Result
    }
    catch {
        Write-Error "MCP tools/call request failed for '$Name': $($_.Exception.Message)"
    }
}
