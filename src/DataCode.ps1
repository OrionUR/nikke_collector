function Read-NikkeDataDictionary {
    param($Catalog)
    $directory = Join-Path $PSScriptRoot 'data-code'
    $manifest = Get-Content -LiteralPath (Join-Path $directory 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.protocolVersion -ne 2 -or $manifest.bundleProtocolVersion -ne 2 -or $manifest.latestDictionaryVersion -lt 1 -or $manifest.latestDictionaryVersion -gt 65535) {
        throw '无法识别内置数据码协议或字典版本。'
    }
    $dictionary = Get-Content -LiteralPath (Join-Path $directory "dictionary-v$($manifest.latestDictionaryVersion).json") -Raw -Encoding UTF8 |
        ConvertFrom-Json
    if ($dictionary.dictionaryVersion -ne $manifest.latestDictionaryVersion) { throw '角色字典与清单版本不一致。' }
    $roles = @{}
    if ($Catalog) {
        $numbers = @{}
        foreach ($entry in $dictionary.characters.PSObject.Properties) { $numbers[[string]$entry.Value] = [int]$entry.Name }
        foreach ($character in $Catalog.characters) {
            if ($numbers.ContainsKey([string]$character.id)) {
                $roles[(Get-NikkeNameKey $character.official_name)] = $numbers[[string]$character.id]
            }
        }
    }
    $affixes = @{}
    $affixValues = @{}
    foreach ($type in $dictionary.affixTypes) {
        for ($index = 0; $index -lt $type.percentByTier.Count; $index++) {
            $percent = $type.percentByTier[$index]
            $code = ([int]$type.code - 1) * 15 + $index + 1
            $affixes["$($type.name)|$percent%"] = $code
            $affixValues[$code] = [pscustomobject]@{ Label = $type.name; Percent = $percent }
        }
    }
    return [pscustomobject]@{
        Version = [int]$dictionary.dictionaryVersion; Roles = $roles; Affixes = $affixes; AffixValues = $affixValues
    }
}

function Get-NikkeAffixLabel {
    param([string]$Label)
    switch ($Label) {
        '优越代码伤害增加' { '优越代码' }
        '最大装弹数增加' { '最大装弹量' }
        default { $Label -replace '增加$', '' }
    }
}

function ConvertTo-NikkeCodeRecord {
    param($Record, $Dictionary)
    $key = Get-NikkeNameKey $Record.name
    if (-not $Dictionary.Roles.ContainsKey($key)) { throw "$($Record.name) 在本版数据码字典中没有角色编号。" }
    $number = $Dictionary.Roles[$key]
    $collection = 0
    if ($Record.collection) {
        $type = switch -CaseSensitive ($Record.collection.type) {
            'R' { 1 }
            'SR' { 2 }
            'favorite' { 3 }
            default { throw "$($Record.name) 的收藏品品质未确认。" }
        }
        $grade = [int]$Record.collection.stage
        if ($grade -lt 0 -or $grade -gt 15) { throw '收藏品等级超出范围。' }
        $collection = 16 * $type + $grade
    }
    $levels = [int[]]::new(4)
    $affixes = [int[]]::new(12)
    $parts = @('头部','身躯','臂部','腿部')
    for ($part = 0; $part -lt $parts.Count; $part++) {
        $name = $parts[$part]
        $level = $Record.gearLevels[$name]
        $levels[$part] = if ($null -eq $level) { 7 } else { [int]$level }
        $entries = $Record.gear[$name]
        if ($entries.Count -ne 3) { throw "$($Record.name) 的 $name 词条槽位未读全。" }
        for ($slot = 0; $slot -lt 3; $slot++) {
            $affix = $entries[$slot]
            if (-not $affix) { continue }
            $label = Get-NikkeAffixLabel $affix[0]
            $affixKey = "$label|$($affix[1])"
            if (-not $Dictionary.Affixes.ContainsKey($affixKey)) {
                throw "$($Record.name) 的 $name 词条 $($affix[0]) $($affix[1]) 与档位字典不符。"
            }
            $affixes[3 * $part + $slot] = $Dictionary.Affixes[$affixKey]
        }
    }
    $packed = [NikkeCollector.DataCode]::EncodeRecord($number,$Record.stars,[int[]]$Record.skills,$collection,$levels,$affixes)
    return [pscustomobject]@{ Number = $number; Encoded = [Convert]::ToBase64String($packed) }
}

function Read-NikkeCaptureHistory {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return @{} }
    $history = Import-Clixml -LiteralPath $Path -ErrorAction Stop
    if ($history -isnot [hashtable]) { throw '本地采集记录的格式无效。' }
    foreach ($entry in $history.Values) {
        if ($entry.Succeeded -isnot [bool] -or ($entry.Succeeded -and -not $entry.Encoded)) {
            throw '本地采集记录的内容无效。'
        }
    }
    return $history
}

function Get-NikkeCaptureChoices {
    param([string[]]$Names,$Dictionary,[hashtable]$History)
    $choices = @{}
    foreach ($name in $Names) {
        $number = $Dictionary.Roles[(Get-NikkeNameKey $name)]
        if ($number -and $History.ContainsKey([string]$number)) {
            $choices[$name] = $History[[string]$number].Succeeded
        }
    }
    return $choices
}

function Save-NikkeCaptureHistory {
    param([string]$Path,[hashtable]$History)
    $directory = [IO.Path]::GetDirectoryName($Path)
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ("capture-" + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Export-Clixml -LiteralPath $temporary -InputObject $History -Depth 6 -ErrorAction Stop
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary,$Path,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$Path) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function New-NikkeCharacterCode {
    param([string]$HistoryPath,$Records,$Dictionary,[string[]]$FailedNames)
    $issues = [Collections.Generic.List[string]]::new()
    $canSave = $true
    try { $history = Read-NikkeCaptureHistory $HistoryPath }
    catch {
        $history = @{}
        $canSave = $false
        $issues.Add("无法读取本地采集记录。$($_.Exception.GetBaseException().Message)")
    }

    $failed = [Collections.Generic.HashSet[string]]::new()
    foreach ($name in $FailedNames) {
        $number = $Dictionary.Roles[(Get-NikkeNameKey $name)]
        if ($number) { [void]$failed.Add([string]$number) }
    }
    $current = @{}
    foreach ($record in $Records) {
        $key = [string]$Dictionary.Roles[(Get-NikkeNameKey $record.name)]
        if ($failed.Contains($key)) { continue }
        try {
            $entry = ConvertTo-NikkeCodeRecord $record $Dictionary
            $current[$key] = [pscustomobject]@{ Name = $record.name; Encoded = $entry.Encoded }
        }
        catch {
            $issues.Add($_.Exception.GetBaseException().Message)
            if ($key) {
                [void]$failed.Add($key)
                $current.Remove($key)
            }
        }
    }

    $changedRecords = @{}
    $ordered = [Collections.Generic.List[byte[]]]::new()
    foreach ($key in ($current.Keys | Sort-Object { [int]$_ })) {
        $record = $current[$key]
        $before = $history[$key].Encoded
        if ($before -and $before -cne $record.Encoded) {
            $changedRecords[$record.Name] = [pscustomobject]@{ Before = $before; After = $record.Encoded }
        }
        $ordered.Add([Convert]::FromBase64String($record.Encoded))
        $history[$key] = [pscustomobject]@{ Succeeded = $true; Encoded = $record.Encoded }
    }
    foreach ($key in $failed) {
        $history[$key] = [pscustomobject]@{ Succeeded = $false; Encoded = $history[$key].Encoded }
    }

    $code = if ($ordered.Count) { [NikkeCollector.DataCode]::EncodeCharacters($Dictionary.Version,$ordered.ToArray()) } else { '' }
    if ($canSave -and ($ordered.Count -or $failed.Count)) {
        try { Save-NikkeCaptureHistory $HistoryPath $history }
        catch { $issues.Add("无法保存本地采集记录。$($_.Exception.GetBaseException().Message)") }
    }
    return [pscustomobject]@{ Code = $code; RecordCount = $ordered.Count; Issues = $issues.ToArray(); ChangedRecords = $changedRecords }
}

function Read-NikkeResourceDictionary {
    $directory = Join-Path $PSScriptRoot 'data-code'
    $manifest = Get-Content -LiteralPath (Join-Path $directory 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $version = [int]$manifest.latestResourceDictionaryVersion
    if ($manifest.resourceProtocolVersion -ne 1 -or $version -lt 1 -or $version -gt 65535) {
        throw '无法识别内置资源数据码协议或字典版本。'
    }
    $dictionary = Get-Content -LiteralPath (Join-Path $directory "resource-dictionary-v$version.json") -Raw -Encoding UTF8 |
        ConvertFrom-Json
    if ($dictionary.dictionaryVersion -ne $version -or $dictionary.fields.Count -ne 7 -or $dictionary.hourTiers.Count -gt 6) {
        throw '资源数据码字典内容无效。'
    }
    return $dictionary
}

function New-NikkeResourceCode {
    param($Result, $Dictionary = (Read-NikkeResourceDictionary))
    $values = [long[]]@(foreach ($field in $dictionary.fields) {
        $value = $Result
        foreach ($segment in $field.path.Split('.')) { $value = $value.$segment }
        if ($null -eq $value) { [long]-1 }
        elseif ($value -lt 0) { throw "$($field.name)读数无效。" }
        else { [long]$value }
    })
    $boxes = @(foreach ($item in $Result.consumables) {
        $kind = $dictionary.boxKinds.PSObject.Properties[[string]$item.kind].Value
        if (-not $kind -or $null -eq $item.quantity) { throw "资源箱 $($item.name) 的种类或持有数未确认。" }
        $hours = [int]$item.hours
        $marker = switch ($kind.hours) {
            'none' {
                if ($hours) { throw "$($kind.name) 出现了意外的小时标记。" }
                0
            }
            'tier' {
                $tier = [Array]::IndexOf($dictionary.hourTiers, $hours)
                if ($tier -lt 0) { throw "$($kind.name) 的小时数 $hours 与资源字典不符。" }
                $tier + 1
            }
            'extended' {
                if ($hours -lt 1) { throw "$($kind.name) 的小时数未确认。" }
                7
            }
            default { throw '资源字典的小时标记无效。' }
        }
        $box = [NikkeCollector.ResourceCodeBox]::new()
        $box.Code = ([int]$kind.id -shl 3) -bor $marker
        $box.ExtendedHours = if ($marker -eq 7) { $hours } else { 0 }
        $box.Quantity = [long]$item.quantity
        $box
    })
    $sorted = [NikkeCollector.ResourceCodeBox[]]@($boxes | Sort-Object Code, ExtendedHours)
    return [NikkeCollector.DataCode]::EncodeResources($dictionary.dictionaryVersion, $values, $sorted)
}
