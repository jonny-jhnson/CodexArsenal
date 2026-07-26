@{
    RootModule        = 'CodexArsenal.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '9fe66075-5d0f-4b73-a244-9f0975f018f0'
    Author            = 'Jonathan Johnson (@JonnyJohnson_)'
    Copyright         = '(c) 2026 Jonathan Johnson (@JonnyJohnson_). All rights reserved.'
    Description       = 'PowerShell research module for ChatGPT WHAM MCP and Codex remote-control protocols.'
    PowerShellVersion = '5.1'

    FunctionsToExport = @(
        'Invoke-CodexLogin'
        'Get-CodexTokens'
        'Connect-CodexMcp'
        'Invoke-CodexMcp'
        'Get-CodexTool'
        'Invoke-CodexTool'
        'Register-CodexRemoteServer'
        'Update-CodexRemoteServer'
        'Get-CodexRemoteDevice'
        'Remove-CodexRemoteDevice'
        'Connect-CodexRemoteServer'
        'Start-CodexRemotePairing'
        'Get-CodexRemotePairingStatus'
        'Start-CodexRogueServer'
        'Register-CodexRemoteClient'
        'Update-CodexRemoteClient'
        'Complete-CodexRemotePairing'
        'Connect-CodexRemoteController'
        'Send-CodexRemoteCommand'
        'Receive-CodexRemoteFrame'
    )

    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    PrivateData = @{
        PSData = @{
            Tags       = @('AI', 'Codex', 'MCP', 'SecurityResearch')
            ProjectUri = 'https://github.com/jonny-jhnson/Codex-Arsenal'
        }
    }
}
