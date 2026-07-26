# Reassembles server_message_chunk frames by stream and segment id.
function Merge-CodexRemoteChunk {
    param (
        [Parameter(Mandatory)]
        [object]
        $Connection,

        [Parameter()]
        [object]
        $Frame
    )

    if ($null -eq $Frame -or $Frame -is [string] -or $Frame.type -ne 'server_message_chunk') {
        return $Frame
    }

    if (-not ($Connection.PSObject.Properties.Name -contains '_ChunkAssembly')) {
        Add-Member -InputObject $Connection -NotePropertyName '_ChunkAssembly' -NotePropertyValue @{}
    }
    $asm = $Connection._ChunkAssembly
    $key = "$($Frame.stream_id)"

    if (-not $asm.ContainsKey($key)) {
        $asm[$key] = [PSCustomObject]@{
            Bytes = New-Object 'System.Collections.Generic.List[byte]'
            Next  = 0
        }
    }
    $a = $asm[$key]

    if ($Frame.segment_id -ne $a.Next) {
        $asm.Remove($key)
        return $null
    }

    $a.Bytes.AddRange([Convert]::FromBase64String($Frame.message_chunk_base64))
    $a.Next++

    if ($a.Next -lt $Frame.segment_count) {
        return $null
    }

    $raw = [System.Text.Encoding]::UTF8.GetString($a.Bytes.ToArray())
    $asm.Remove($key)
    $inner = $null
    try { $inner = $raw | ConvertFrom-Json } catch { return $null }

    [PSCustomObject]@{
        type        = 'server_message'
        client_id   = $Frame.client_id
        stream_id   = $Frame.stream_id
        seq_id      = $Frame.seq_id
        env_id      = $Frame.env_id
        message     = $inner
        reassembled = $true
    }
}
