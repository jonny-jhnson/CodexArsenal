$scriptsPath = Join-Path $PSScriptRoot 'scripts'

Get-ChildItem -LiteralPath $scriptsPath -Filter '*.ps1' -File -Recurse |
    Sort-Object FullName |
    ForEach-Object { . $_.FullName }
