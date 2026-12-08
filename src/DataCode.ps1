function Read-NikkeDataDictionary {
    param($Catalog)
    $directory = Join-Path $PSScriptRoot 'data-code'
    $manifest = Get-Content -LiteralPath (Join-Path $directory 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.protocolVersion -ne 1 -or $manifest.latestDictionaryVersion -lt 1 -or $manifest.latestDictionaryVersion -gt 65535) {
        throw '无法识别内置数据码协议或字典版本。'
    }
    $dictionary = Get-Content -LiteralPath (Join-Path $directory "dictionary-v$($manifest.latestDictionaryVersion).json") -Raw -Encoding UTF8 |
        ConvertFrom-Json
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

function Read-NikkeCodeState {
    param([string]$Path)
    $state = [pscustomobject]@{
        Revision = [uint32]0; Confirmed = @{}; ConfirmedChecksum = ''
        Issued = @{}; Pending = $null; LatestRecords = @{}; ExcludedRoles = @{}
        RecoveringRevision = $false; RecoveryRevision = $null
    }
    if (-not [IO.File]::Exists($Path)) { return $state }
    $saved = Import-Clixml -LiteralPath $Path
    if ($saved.PSObject.Properties['LatestRecords']) {
        if (-not $saved.PSObject.Properties['ExcludedRoles']) {
            $saved | Add-Member -NotePropertyName ExcludedRoles -NotePropertyValue @{}
        }
        if (-not $saved.PSObject.Properties['RecoveryRevision']) {
            $saved | Add-Member -NotePropertyName RecoveryRevision -NotePropertyValue $null
            if ($saved.RecoveringRevision -and -not $saved.Confirmed.Count -and $saved.Revision -ne 0) {
                $saved.Revision = [uint32]0
                $saved.Pending = $null
            }
        }
        return $saved
    }

    if ($saved.PSObject.Properties['Records']) {
        # v0.2.1 recorded emitted batches rather than acknowledged batches.
        $state.LatestRecords = $saved.Records
        $state.RecoveringRevision = $true
        return $state
    }
    $state.Revision = [uint32]$saved.Revision
    if ($saved.Confirmed) { $state.Confirmed = $saved.Confirmed }
    if ($saved.Issued) { $state.Issued = $saved.Issued }
    $state.Pending = $saved.Pending
    if ($state.Pending) { $state.Issued[$state.Pending.Checksum] = $state.Pending }
    foreach ($snapshot in @($saved.Pending.Records, $saved.LastCapture.Records)) {
        foreach ($key in $snapshot.Keys) { $state.LatestRecords[[string]$key] = $snapshot[$key] }
    }
    return $state
}

function Get-NikkeConfirmedNames {
    param([string[]]$Names,$Dictionary,$State)
    foreach ($name in $Names) {
        $number = $Dictionary.Roles[(Get-NikkeNameKey $name)]
        if ($number -and $State.Confirmed.ContainsKey([string]$number)) { $name }
    }
}

function Save-NikkeCodeState {
    param([string]$Path,$State)
    $directory = [IO.Path]::GetDirectoryName($Path)
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ("sync-" + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Export-Clixml -LiteralPath $temporary -InputObject $State -Depth 6
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary,$Path,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$Path) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Update-NikkePendingCode {
    param($State,[int]$DictionaryVersion)
    $State.Pending = $null
    $changes = @{}
    $ordered = [Collections.Generic.List[byte[]]]::new()
    foreach ($key in ($State.LatestRecords.Keys | Sort-Object { [int]$_ })) {
        if ($State.ExcludedRoles.ContainsKey($key)) { continue }
        $record = $State.LatestRecords[$key]
        if ($record -ceq $State.Confirmed[$key]) { continue }
        $changes[$key] = $record
        $ordered.Add([Convert]::FromBase64String($record))
    }
    if (-not $ordered.Count) { return }
    $baseRevision = if ($null -ne $State.RecoveryRevision) { $State.RecoveryRevision } else { $State.Revision }
    $encoded = [NikkeCollector.DataCode]::EncodeFrame(
        $DictionaryVersion, $baseRevision, ($State.Confirmed.Count -gt 0), $ordered.ToArray()
    )
    $issued = $State.Issued[$encoded.Checksum]
    if ($issued -and $issued.Code -cne $encoded.Code) { throw '两批数据码的回执校验值相同，无法安全区分。' }
    $State.Pending = [pscustomobject]@{
        Code = $encoded.Code; Checksum = $encoded.Checksum; Revision = $encoded.Revision; Records = $changes
    }
    $State.Issued[$encoded.Checksum] = $State.Pending
}

function Get-NikkePendingCode {
    param([string]$Path,[int]$DictionaryVersion)
    $state = Read-NikkeCodeState $Path
    if (-not $state.Pending -and $state.LatestRecords.Count) {
        Update-NikkePendingCode $state $DictionaryVersion
        if ($state.Pending) { Save-NikkeCodeState $Path $state }
    }
    return $state.Pending
}

function Confirm-NikkeCodeReceipt {
    param([string]$Path,[string]$Receipt,[int]$DictionaryVersion)
    $revision = [uint32]0
    if ($Receipt.Trim() -cnotmatch '^NK1-ACK (?<revision>[0-9]{1,10}) (?<checksum>[0-9a-f]{8})$' -or
        -not [uint32]::TryParse($Matches.revision, [ref]$revision)) {
        throw '请粘贴 robot 返回的完整 NK1-ACK 回执。'
    }
    $checksum = $Matches.checksum
    $state = Read-NikkeCodeState $Path
    if ($revision -eq $state.Revision -and $checksum -ceq $state.ConfirmedChecksum) { return $revision }
    $batch = $state.Issued[$checksum]
    if (-not $batch -or $revision -ne $batch.Revision -or
        (-not $state.RecoveringRevision -and $revision -ne ([long]$state.Revision + 1))) {
        throw '回执与当前批次的数据码不匹配。'
    }
    foreach ($key in $batch.Records.Keys) { $state.Confirmed[$key] = $batch.Records[$key] }
    $state.Revision = $revision
    $state.ConfirmedChecksum = $checksum
    $state.RecoveringRevision = $false
    $state.RecoveryRevision = $null
    $state.Issued = @{}
    Update-NikkePendingCode $state $DictionaryVersion
    Save-NikkeCodeState $Path $state
    return $revision
}

function Restore-NikkeCodeRevision {
    param([string]$Path,[string]$Reply,[int]$DictionaryVersion)
    $revision = [uint32]0
    if ($Reply.Trim() -cnotmatch '^数据码基准不一致，当前导入版本为 (?<revision>[0-9]{1,10})。$' -or
        -not [uint32]::TryParse($Matches.revision, [ref]$revision) -or $revision -eq [uint32]::MaxValue) {
        throw '请粘贴 robot 返回的完整版本提示。'
    }
    $state = Read-NikkeCodeState $Path
    if (-not $state.RecoveringRevision -or -not $state.Pending) {
        throw '请先粘贴该批次已成功录入时的 NK1-ACK 回执。'
    }
    if ($state.Pending.Revision -eq ([long]$revision + 1)) { return $state.Pending }
    $state.RecoveryRevision = $revision
    $state.Issued = @{}
    Update-NikkePendingCode $state $DictionaryVersion
    Save-NikkeCodeState $Path $state
    return $state.Pending
}

function New-NikkeCodeBatch {
    param([string]$Path,$Records,$Dictionary,[string[]]$FailedNames)
    $state = Read-NikkeCodeState $Path
    $changedRecords = @{}
    $issues = @(foreach ($record in $Records) {
        try {
            $entry = ConvertTo-NikkeCodeRecord $record $Dictionary
            $key = [string]$entry.Number
            $confirmed = $state.Confirmed[$key]
            if ($confirmed -and $confirmed -cne $entry.Encoded) {
                $changedRecords[$record.name] = [pscustomobject]@{ Before = $confirmed; After = $entry.Encoded }
            }
            $state.LatestRecords[$key] = $entry.Encoded
            $state.ExcludedRoles.Remove($key)
        }
        catch { $_.Exception.GetBaseException().Message }
    })
    foreach ($name in $FailedNames) {
        $key = Get-NikkeNameKey $name
        if ($Dictionary.Roles.ContainsKey($key)) { $state.ExcludedRoles[[string]$Dictionary.Roles[$key]] = $true }
    }
    Update-NikkePendingCode $state $Dictionary.Version
    if ($state.LatestRecords.Count) { Save-NikkeCodeState $Path $state }
    return [pscustomobject]@{ Frame = $state.Pending; Issues = $issues; ChangedRecords = $changedRecords }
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
