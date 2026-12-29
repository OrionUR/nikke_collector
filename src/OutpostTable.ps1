# The reference, CN observations and predictions have separate trust levels.
function Import-NikkeOutpostTable {
    param([string]$Path)
    try {
        $text = [IO.File]::ReadAllText($Path).Replace("`r`n","`n")
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','') }
        finally { $sha.Dispose() }
        if ($hash -cne 'D04D1B14CDD7705DDF9B12636BC6E48D352E5B3BBBCDA5E8916F9CE003D70F87') { return }
        return ConvertFrom-Json -InputObject $text -ErrorAction Stop
    }
    catch { return }
}
$script:NikkeOutpostTable = Import-NikkeOutpostTable (Join-Path $PSScriptRoot 'outpost-verified.json')

function Get-NikkePredictedRates {
    param([int]$Level)
    # High-level curve from NIKKE Synergy. Truncate internal units, then daily
    # output, then the displayed rate. Do not round an already rounded rate.
    $credit = [Math]::Floor((203.9 + 1.516 * [Math]::Pow($Level,0.9)) * 10000 / 3)
    $battle = [Math]::Floor((899.7 + 40.5 * [Math]::Pow($Level,0.8)) * 10000 / 3)
    $dust = [Math]::Floor((0.2008 + 0.112 * [Math]::Pow($Level,0.54)) * 10000 / 3)
    foreach ($pair in @(@($credit,4320,1440),@($battle,4320,1440),@($dust,1440,24),
                        @($credit,6912,1440),@($battle,6264,1440),@($dust,2088,24))) {
        [long][Math]::Floor([Math]::Floor($pair[0]*$pair[1]/10000)/$pair[2])
    }
}

function Get-NikkeOutpostReference {
    param([int]$Level, [string]$Store)
    $table = $script:NikkeOutpostTable
    if (-not $table -or $Level -lt $table.firstLevel -or $Level -gt 9999) { return }
    if ($Level -le $table.rates.Count) {
        $values = $table.rates[$Level - $table.firstLevel]
        $source = if ($Level -gt 712) { 'projection' } else { 'reference' }
    } else {
        $values = @(Get-NikkePredictedRates $Level)
        $source = 'extrapolated'
    }
    $row = [ordered]@{
        level=$Level; source=$source; version=$table.sourceVersion
        base=[ordered]@{credit=$values[0];battleData=$values[1];coreDust=$values[2]}
        full=[ordered]@{credit=$values[3];battleData=$values[4];coreDust=$values[5]}
        verified=($Level -in $table.cnVerifiedFull)
    }
    if ($row.verified) { $row.proof='bundled' }
    elseif ($Store) {
        # A record only proves this server, bonus, rule revision and exact triple.
        # It never supplies the actual rate numbers to the reader.
        $row.stamp = "cn/full/1/$($row.version)/$Level/$($row.full.Values -join '/')"
        $row.path = Join-Path $Store "$Level.txt"
        try {
            if ([IO.File]::Exists($row.path) -and [IO.FileInfo]::new($row.path).Length -lt 128 -and
                [IO.File]::ReadAllText($row.path) -ceq $row.stamp) {
                $row.verified=$true
                $row.proof='local'
            }
        } catch { $row.proof='unreadable' }
    }
    return $row
}

function Save-NikkeOutpostProof {
    param($Row)
    if (-not $Row.path) { return 'not-persisted' }
    $temp = "$($Row.path).$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Row.path))
        [IO.File]::WriteAllText($temp,$Row.stamp,[Text.Encoding]::ASCII)
        if ([IO.File]::Exists($Row.path)) { [IO.File]::Replace($temp,$Row.path,[NullString]::Value) }
        else { [IO.File]::Move($temp,$Row.path) }
        return 'saved'
    } catch { return 'save-failed' }
    finally {
        try { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } } catch {}
    }
}
