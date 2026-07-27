function Invoke-CodexMcp {
    <#
    .SYNOPSIS
        Sends one JSON-RPC request or notification to the ChatGPT WHAM apps MCP endpoint.

    .DESCRIPTION
        Low-level MCP transport used by Connect-CodexMcp, Get-CodexTool, and Invoke-CodexTool.
        Handles session headers and both JSON and SSE-framed JSON-RPC responses.

    .PARAMETER AccessToken
        Normal ChatGPT access token used to authenticate the MCP request.

    .PARAMETER AccountId
        ChatGPT workspace/account id sent with the MCP request.

    .PARAMETER Method
        JSON-RPC method to invoke, such as initialize, tools/list, or tools/call.

    .PARAMETER Params
        Hashtable containing the JSON-RPC method parameters.

    .PARAMETER SessionId
        Optional MCP session id returned by Connect-CodexMcp. Initialization does not require an
        existing session. Most subsequent MCP methods require the initialized session id.

    .PARAMETER RequestId
        JSON-RPC request id. Defaults to a newly generated GUID.

    .PARAMETER AppsUrl
        ChatGPT WHAM apps MCP endpoint.

    .PARAMETER ProtocolVersion
        MCP protocol version sent with the request.

    .OUTPUTS
        Object containing the HTTP status, session id, request id, parsed response, and result.

    .EXAMPLE
        $init = Invoke-CodexMcp -AccessToken $accessToken -AccountId $accountId `
            -Method 'initialize' -Params @{
                protocolVersion = '2025-06-18'
                capabilities = @{}
                clientInfo = @{ name = 'CodexArsenal'; version = '1.0' }
            }

        Sends an initialization request without an existing session.

    .EXAMPLE
        $session = Connect-CodexMcp -AccessToken $accessToken -AccountId $accountId
        Invoke-CodexMcp -AccessToken $accessToken -AccountId $accountId `
            -SessionId $session -Method 'tools/list' -Params @{}

        Sends a low-level MCP request using an initialized session.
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
        $Method,

        [Parameter()]
        [hashtable]
        $Params,

        [Parameter()]
        [string]
        $SessionId,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $RequestId = [guid]::NewGuid().ToString(),

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]
        $AppsUrl = 'https://chatgpt.com/backend-api/wham/apps',

        [Parameter()]
        [ValidateSet('2025-06-18', '2025-11-25')]
        [string]
        $ProtocolVersion = '2025-06-18'
    )

    $isNotification = $Method -like 'notifications/*'
    $payload = [ordered]@{
        jsonrpc = '2.0'
        method  = $Method
    }
    if (-not $isNotification) { $payload.id = $RequestId }
    if ($null -ne $Params) { $payload.params = $Params }

    $headers = @{
        Authorization          = "Bearer $AccessToken"
        'ChatGPT-Account-ID'   = $AccountId
        Accept                 = 'application/json, text/event-stream'
        'MCP-Protocol-Version' = $ProtocolVersion
    }
    if ($SessionId) { $headers['Mcp-Session-Id'] = $SessionId }

    $response = Invoke-WebRequest -Method Post -Uri $AppsUrl -Headers $headers `
        -ContentType 'application/json' -Body ($payload | ConvertTo-Json -Depth 12) `
        -UseBasicParsing -ErrorAction Stop

    # HTTP header names are case-insensitive, but Invoke-WebRequest stores them in a
    # case-sensitive dictionary (OrdinalComparer). Servers commonly return the session
    # header lowercased ('mcp-session-id'), so match on the key case-insensitively.
    $resolvedSession = $SessionId
    foreach ($key in $response.Headers.Keys) {
        if ($key -eq 'Mcp-Session-Id') {
            $resolvedSession = [string]($response.Headers[$key] | Select-Object -First 1)
            break
        }
    }

    $parsed = $null
    if (-not $isNotification -and $response.Content) {
        $content = [string]$response.Content
        if ($content -match '(?m)^\s*data:') {
            $json = $content -split "`n" |
                Where-Object { $_ -match '^\s*data:\s*' } |
                ForEach-Object { $_ -replace '^\s*data:\s*', '' } |
                Where-Object { $_ -and $_ -ne '[DONE]' } |
                Select-Object -Last 1
            if ($json) { $parsed = $json | ConvertFrom-Json }
        }
        else {
            $parsed = $content | ConvertFrom-Json
        }
    }

    [PSCustomObject]@{
        StatusCode = $response.StatusCode
        SessionId  = $resolvedSession
        RequestId  = $RequestId
        Method     = $Method
        Response   = $parsed
        Result     = if ($parsed) { $parsed.result } else { $null }
    }
}
