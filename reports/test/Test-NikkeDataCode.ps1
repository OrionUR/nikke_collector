$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\DataCode.ps1')
. (Join-Path $project 'src\CaptureResults.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')

$catalog = Read-NikkeCatalogData (Join-Path $project 'src\roster-cn.json')
$dictionary = Read-NikkeDataDictionary $catalog
$oldDictionary = Read-NikkeCatalogData (Join-Path $project 'src\data-code\dictionary-v1.json')
$newDictionary = Read-NikkeCatalogData (Join-Path $project 'src\data-code\dictionary-v2.json')
if ($dictionary.Version -lt 2 -or $newDictionary.dictionaryVersion -ne 2 -or
    @($oldDictionary.characters.PSObject.Properties).Count -ne 162 -or @($newDictionary.characters.PSObject.Properties).Count -ne 164 -or
    (ConvertTo-Json $oldDictionary.affixTypes -Depth 5 -Compress) -cne (ConvertTo-Json $newDictionary.affixTypes -Depth 5 -Compress)) {
    throw '角色字典版本、角色数量或词条映射不符。'
}
foreach ($pair in $oldDictionary.characters.PSObject.Properties) {
    if ($newDictionary.characters.($pair.Name) -cne $pair.Value) { throw "角色编号 $($pair.Name) 与旧字典不兼容。" }
}
$records = @(foreach ($person in $catalog.characters | Select-Object -First 18) {
    [pscustomobject]@{
        name = $person.official_name
        stars = 0
        skills = [int[]]@(1,2,3)
        gear = @{ '头部'=@($null,$null,$null); '身躯'=@($null,$null,$null); '臂部'=@($null,$null,$null); '腿部'=@($null,$null,$null) }
        gearLevels = @{}
        collection = $null
    }
})
$directory = Join-Path $PSScriptRoot ('frames\data-code-' + [Guid]::NewGuid().ToString('N'))
$statePath = Join-Path $directory 'capture-history.xml'
[void][IO.Directory]::CreateDirectory($directory)
$oldPath = Join-Path $directory 'data-code-state.xml'
Export-Clixml -LiteralPath $oldPath -InputObject @{ Revision = [uint32]3; Pending = 'NK1.example' }
$legacyHash = (Get-FileHash -LiteralPath $oldPath).Hash
$names = [string[]]$records.name
foreach ($case in @(
    @{ Name='梅登：冰玫瑰'; Number=163; Id='33b1eefb-251e-4389-9f70-a861c7a1ca4b'; Code='NK2.AAIBowEjAP8PpLKvEQ' },
    @{ Name='吉萝婷：寒冬杀手'; Number=164; Id='8e0131fa-3136-47fa-8c6e-3b052e70becc'; Code='NK2.AAIBpAEjAP8PHIKqDA' }
)) {
    $role = $records[0].PSObject.Copy()
    $role.name = $case.Name
    $sample = ConvertTo-NikkeCodeRecord $role $dictionary
    if ($newDictionary.characters.([string]$case.Number) -cne $case.Id -or
        $dictionary.Roles[(Get-NikkeNameKey $case.Name)] -ne $case.Number -or
        [NikkeCollector.DataCode]::EncodeCharacters(2,[byte[][]]@(,([Convert]::FromBase64String($sample.Encoded)))) -cne $case.Code) {
        throw "$($case.Name) 的 UUID、编号或短帧不符。"
    }
}
if ((Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $statePath)).Count) {
    throw '首次启动不应从旧状态导入重采名单。'
}

$winter = foreach ($name in '吉萝婷','梅登','梅登：冰玫瑰','吉萝婷：寒冬杀手') {
    $copy = $records[0].PSObject.Copy()
    $copy.name = $name
    $copy
}
$sampleDictionary = $dictionary.PSObject.Copy()
$sampleDictionary.Version = 2
$four = New-NikkeCharacterCode (Join-Path $directory 'winter.xml') $winter $sampleDictionary
$resource = New-NikkeResourceCode @{ synchronizerLevel=582; consumables=@() }
if ($four.RecordCount -ne 4 -or $four.Code -cne 'NK2.AQJjqWdUZvjP3wQmF4PJJWASANRJutE' -or
    [NikkeCollector.DataCode]::EncodeCapture($four.Code,$resource) -cne 'NKB2.FwECY6lnVGb4z98EJheDySVgEgDUSbrRAAEBxgQAgMBQxQ') {
    throw '原版与新角色的混合样例或组合码与 robot 对接说明不一致。'
}

$full = New-NikkeCharacterCode $statePath $records $dictionary
$defaults = Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $statePath)
if ($full.Code -cnotlike 'NK2.*' -or $full.RecordCount -ne 18 -or $full.Issues.Count -or
    $full.ChangedRecords.Count -or $defaults.Count -ne 18 -or $defaults.Values -contains $false) {
    throw '首次采集的 18 名妮姬没有完整编码及默认跳过。'
}
if ((New-NikkeCharacterCode $statePath $records $dictionary).Code -cne $full.Code -or
    (Get-FileHash -LiteralPath $oldPath).Hash -cne $legacyHash) {
    throw '重复采集同样读数或旧状态文件的隔离不符。'
}

$sharedPath = Join-Path $directory 'shared-computer.xml'
$soloPath = Join-Path $directory 'second-account-only.xml'
$firstAccount = New-NikkeCharacterCode $sharedPath @($records[0],$records[1]) $dictionary
$secondAccount = New-NikkeCharacterCode $sharedPath @($records[2]) $dictionary -FailedNames $records[1].name
$single = New-NikkeCharacterCode $soloPath @($records[2]) $dictionary
$choices = Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $sharedPath)
if ($firstAccount.RecordCount -ne 2 -or $secondAccount.RecordCount -ne 1 -or $secondAccount.Code -cne $single.Code -or
    $choices.Count -ne 3 -or -not $choices[$records[0].name] -or $choices[$records[1].name] -or -not $choices[$records[2].name]) {
    throw '同机代采时混入上一轮记录，或误改了主动跳过和识别失败的默认值。'
}

$invalid = $records[2].PSObject.Copy()
$invalid.skills = [int[]]@(1,0,3)
$failedOnly = New-NikkeCharacterCode $sharedPath @($invalid) $dictionary
$choices = Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $sharedPath)
if ($failedOnly.Code -or $failedOnly.RecordCount -or $failedOnly.Issues.Count -ne 1 -or $choices[$records[2].name] -or
    (New-NikkeCharacterCode $sharedPath @() $dictionary).Code) {
    throw '编码失败或空轮次生成了旧记录，或未将失败项置为默认重采。'
}
if ((New-NikkeCharacterCode $sharedPath @($records[2]) $dictionary).Code -cne $single.Code -or
    -not (Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $sharedPath))[$records[2].name]) {
    throw '曾失败的角色恢复采集后没有重新编码及标记成功。'
}

$allFailedPath = Join-Path $directory 'all-failed.xml'
$allFailed = New-NikkeCharacterCode $allFailedPath @($records[1]) $dictionary -FailedNames $records[1].name
$failedChoices = Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $allFailedPath)
if ($allFailed.Code -or $failedChoices.Count -ne 1 -or $failedChoices[$records[1].name]) {
    throw '首次实际采集失败时生成了码或漏记失败状态。'
}
$brokenPath = Join-Path $directory 'broken.xml'
[IO.File]::WriteAllText($brokenPath,'invalid history')
$withoutHistory = New-NikkeCharacterCode $brokenPath @($records[2]) $dictionary
if ($withoutHistory.Code -cne $single.Code -or $withoutHistory.Issues.Count -ne 1 -or
    [IO.File]::ReadAllText($brokenPath) -cne 'invalid history') {
    throw '无法读取的本地记录阻塞了本轮编码，或被覆盖。'
}

$rescanPath = Join-Path $directory 'rescan.xml'
$old = [pscustomobject]@{
    name = $records[0].name; stars = 2; skills = [int[]]@(7,8,9); collection = @{ type = 'SR'; stage = 12 }
    gearLevels = @{ '头部'=0; '身躯'=5 }
    gear = @{
        '头部'=@(@('优越代码伤害增加','9.54%'),@('命中率','4.77%'),$null)
        '身躯'=@(@('蓄力速度增加','2.57%'),@('优越代码伤害增加','9.54%'),$null)
        '臂部'=@($null,$null,$null); '腿部'=@($null,$null,$null)
    }
}
$current = [pscustomobject]@{
    name = $old.name; stars = 3; skills = [int[]]@(9,7,9); collection = @{ type = 'SR'; stage = 15 }
    gearLevels = @{ '头部'=3; '臂部'=0 }
    gear = @{
        '头部'=@(@('优越代码伤害增加','12.34%'),@('优越代码伤害增加','9.54%'),$null)
        '身躯'=@($null,$null,$null); '臂部'=@($null,$null,$null); '腿部'=@($null,$null,$null)
    }
}
$selectedNames = @($old.name,$records[1].name)
$initial = New-NikkeCharacterCode $rescanPath @($old) $dictionary
$eligible = Get-NikkeCaptureChoices $selectedNames $dictionary (Read-NikkeCaptureHistory $rescanPath)
if ($eligible.Count -ne 1 -or -not $eligible[$old.name] -or $initial.ChangedRecords.Count) {
    throw '已采集名单未与本轮选择取交集，或首次采集出现变化明细。'
}

$updated = New-NikkeCharacterCode $rescanPath @($current,$records[1]) $dictionary
if ($updated.Issues.Count -or $updated.ChangedRecords.Count -ne 1 -or -not $updated.ChangedRecords.ContainsKey($old.name)) {
    throw '本轮变化没有区分重采变化和首次采集。'
}
$expectedChanges = @(
    '星级|2|3|+1', '技能 1|7|9|+2', '技能 2|8|7|-1', '收藏品|SR 12|SR 15|+3'
    '头部 装备等级|0|3|+3', '头部 第 1 槽|优越 9.54%（1）|优越 12.34%（3）|+2.8 个百分点'
    '头部 第 2 槽|命中 4.77%（1）|优越 9.54%（1）|—', '身躯 装备等级|5|-|—'
    '身躯 第 1 槽|蓄速 2.57%（3）|-|—', '身躯 第 2 槽|优越 9.54%（1）|-|—', '臂部 装备等级|-|0|—'
)
$entries = $updated.ChangedRecords[$old.name]
$changes = @(Get-NikkeCharacterChanges $entries $dictionary | ForEach-Object {
    "$($_.Field)|$($_.Before)|$($_.After)|$($_.Delta)"
})
if (($changes -join "`n") -cne ($expectedChanges -join "`n")) { throw "变化明细不符。`n$($changes -join "`n")" }
$dense = [Convert]::FromBase64String($entries.Before)
$sparse = [Convert]::FromBase64String($entries.After)
foreach ($encoded in @($dense,$sparse)) {
    $value = [NikkeCollector.DataCode]::DecodeRecord($encoded)
    $copy = [NikkeCollector.DataCode]::EncodeRecord(65535,$value.Stars,$value.Skills,$value.Collection,$value.Levels,$value.Affixes)
    $wide = [NikkeCollector.DataCode]::DecodeRecord($copy)
    if ($wide.Number -ne 65535 -or ($wide.Levels -join ',') -cne ($value.Levels -join ',') -or
        ($wide.Affixes -join ',') -cne ($value.Affixes -join ',')) { throw '长编号、装备等级或装备槽位回读失败。' }
}
$repeat = New-NikkeCharacterCode $rescanPath @($current) $dictionary
if (-not $repeat.Code -or $repeat.ChangedRecords.Count) { throw '本地记录未在成功后更新重采对比基准。' }
$current.collection = @{ type = 'favorite'; stage = 1 }
$current.gear['臂部'][2] = @('优越代码伤害增加','9.54%')
$differentKind = New-NikkeCharacterCode $rescanPath @($current) $dictionary
$changes = @(Get-NikkeCharacterChanges $differentKind.ChangedRecords[$old.name] $dictionary | ForEach-Object {
    "$($_.Field)|$($_.Before)|$($_.After)|$($_.Delta)"
})
if (($changes -join ';') -cne '收藏品|SR 15|珍藏品 1|—;臂部 第 3 槽|-|优越 9.54%（1）|—') {
    throw '收藏品换品质或新增词条的变化不符。'
}

$vectors = (Read-NikkeCatalogData (Join-Path $PSScriptRoot 'nikke-resource-code-v1-vectors.json')).vectors
foreach ($vector in $vectors) {
    if ((New-NikkeResourceCode $vector.expected) -cne $vector.code) { throw "资源样例不一致：$($vector.name)" }
}
$display = Get-NikkeResourceTables $vectors[0].expected (Read-NikkeResourceDictionary)
$order = ($display.Boxes | ForEach-Object { "$($_.KindOrder)/$($_.HourOrder)" }) -join '|'
if ($order -cne '1/0|2/0|3/0|4/24|4/8|4/1|5/12|5/2|6/4|7/168|7/8') {
    throw '资源结果的物品分组或小时降序不符。'
}
if ($display.Boxes[3].Name -cne '信用点箱' -or $display.Boxes[6].Name -cne '战斗数据箱' -or
    $display.Boxes[8].Name -cne '芯尘箱') { throw '资源箱显示名不符。' }
$records[0].gearLevels['头部'] = '05'
$records[0].gear['头部'][0] = @('蓄力速度增加','2.57%')
$records[0].collection = @{ type = 'SR'; stage = 15 }
$display = Get-NikkeCharacterTables $records[0] $dictionary
if ($display.Summary.Stars -ne 0 -or $display.Summary.Collection -cne 'SR 15' -or
    $display.Gear[0].Part -cne '头' -or $display.Gear[0].Level -ne 5 -or
    $display.Gear[0].Slot1 -cne '蓄速 2.57%（3）' -or $display.Gear[0].Slot2 -cne '-') {
    throw '角色结果表格的简称、档位或空槽格式不符。'
}
$result = $vectors[0].expected
[Array]::Reverse($result.consumables)
if ((New-NikkeResourceCode $result) -cne $vectors[0].code) { throw '资源箱顺序影响了最终编码。' }
$box = $result.consumables | Where-Object kind -CEQ 'creditBox' | Select-Object -First 1
$box.hours = 3
$rejected = $false
try { $null = New-NikkeResourceCode $result } catch { $rejected = $_.Exception.Message -like '*与资源字典不符*' }
if (-not $rejected) { throw '无法识别的资源箱小时档未被拒绝。' }

function Read-CodeBytes {
    param([string]$Code)
    $body = $Code.Substring($Code.IndexOf('.') + 1).Replace('-','+').Replace('_','/')
    $padding = (4 - $body.Length % 4) % 4
    return ,[Convert]::FromBase64String($body + ('=' * $padding))
}

$oneRecord = [NikkeCollector.DataCode]::EncodeRecord(1,0,[int[]]@(1,2,3),0,[int[]]@(7,7,7,7),[int[]]::new(12))
$oneCode = [NikkeCollector.DataCode]::EncodeCharacters(1,[byte[][]]@(,$oneRecord))
if ($oneCode -cne 'NK2.AAEBAQEjAP8PogX0yw') { throw "角色短帧偏离协议样例。$oneCode" }
if ([NikkeCollector.DataCode]::EncodeCharacters(2,[byte[][]]@(,$oneRecord)) -cne 'NK2.AAIBAQEjAP8PQQJ7RQ') {
    throw '旧角色使用第二版字典的样例不符。'
}

$wire = Read-CodeBytes $full.Code
if ($wire[0] -ne 1 -or $wire[1] -ne $dictionary.Version) { throw '可压缩的 18 人角色帧未使用对应字典的 v2 压缩头。' }
$characterCode = $full.Code
$resourceCode = $vectors[0].code
$combinedCode = [NikkeCollector.DataCode]::EncodeCapture($characterCode,$resourceCode)
if ($combinedCode -cnotlike 'NKB2.*' -or
    [NikkeCollector.DataCode]::EncodeCapture($characterCode,$null) -cne $characterCode -or
    [NikkeCollector.DataCode]::EncodeCapture($null,$resourceCode) -cne $resourceCode) {
    throw '组合码或单项数据码未按当前采集结果生成。'
}
$bundle = Read-CodeBytes $combinedCode
$length = 0
$offset = 0
do {
    $byte = $bundle[$offset]
    $length = $length -bor (($byte -band 127) -shl (7 * $offset))
    $offset++
} while ($byte -band 128)
$innerRole = [Convert]::ToBase64String([byte[]]$bundle[$offset..($offset + $length - 1)])
$innerResource = [Convert]::ToBase64String([byte[]]$bundle[($offset + $length)..($bundle.Length - 1)])
if ($innerRole -cne [Convert]::ToBase64String((Read-CodeBytes $characterCode)) -or
    $innerResource -cne [Convert]::ToBase64String((Read-CodeBytes $resourceCode))) { throw '组合码没有完整保留角色和资源子帧。' }

$calls = [Collections.Generic.List[string]]::new()
$collector = {
    param([string[]]$Names,[switch]$AccountResources,[Threading.CancellationToken]$Cancellation)
    if ($AccountResources) { $calls.Add('资源'); return [pscustomobject]@{ synchronizerLevel = 582 } }
    $calls.Add('妮姬')
    return [pscustomobject]@{ requested = $Names }
}.GetNewClosure()
$session = Invoke-NikkeCaptureSession $collector @('莉贝雷利奥') -Resources 6>$null
if (($calls -join ',') -cne '妮姬,资源' -or -not $session.Characters -or -not $session.Resources) {
    throw '双选没有依次完成妮姬和资源两项。'
}
$calls.Clear()
$session = Invoke-NikkeCaptureSession $collector -Resources 6>$null
if (($calls -join ',') -cne '资源' -or $session.Characters -or -not $session.Resources) { throw '资源单选执行了错误的采集流程。' }
$calls.Clear()
$session = Invoke-NikkeCaptureSession $collector @('莉贝雷利奥') 6>$null
if (($calls -join ',') -cne '妮姬' -or -not $session.Characters -or $session.Resources) { throw '妮姬单选执行了错误的采集流程。' }
$stoppingCollector = {
    param([string[]]$Names,[switch]$AccountResources,[Threading.CancellationToken]$Cancellation)
    if ($AccountResources) { throw [OperationCanceledException]::new('已停止') }
    return [pscustomobject]@{ requested = $Names }
}
$session = Invoke-NikkeCaptureSession $stoppingCollector @('莉贝雷利奥') -Resources 6>$null
if (-not $session.Stopped -or -not $session.Characters -or $session.Resources) { throw '停止第二项后没有保留已完成的角色结果。' }
$failingCollector = {
    param([string[]]$Names,[switch]$AccountResources,[Threading.CancellationToken]$Cancellation)
    if ($AccountResources) { throw [FormatException]::new('无法确认资源数量。') }
    return [pscustomobject]@{ requested = $Names }
}
$session = Invoke-NikkeCaptureSession $failingCollector @('莉贝雷利奥') -Resources 6>$null
if ($session.Stopped -or $session.Issues.Count -ne 1 -or -not $session.Characters -or $session.Resources -or
    (Get-NikkeCaptureFailureSummary $session) -cne '资源识别失败。') {
    throw '资源识别失败后没有保留角色结果或生成资源失败提示。'
}
$failureFixture = [pscustomobject]@{
    Characters = [pscustomobject]@{ skipped = @(
        @{ name = '技能失败'; reason = 'read_error'; detail = '技能等级读取失败。第 3 个技能。' },
        @{ name = '姓名失败'; reason = 'unconfirmed'; detail = '角色名称无法确认。' },
        @{ name = '未拥有'; reason = 'not_in_roster'; detail = '已拥有列表中未找到。' }
    ) }
    ResourceReadFailed = $true
    Stopped = $false
}
$failureLines = @('1 名妮姬的技能等级识别失败。','1 名妮姬识别失败。','资源识别失败。')
if ((Get-NikkeCaptureFailureSummary $failureFixture) -cne ($failureLines -join [Environment]::NewLine)) {
    throw '双选时未正确汇总角色和资源识别失败。'
}
$failureFixture.Stopped = $true
if (Get-NikkeCaptureFailureSummary $failureFixture) { throw '手动停止时仍显示了完成失败提示。' }
$failureFixture.Stopped = $false
$failureFixture.Characters.skipped = @($failureFixture.Characters.skipped[-1])
$failureFixture.ResourceReadFailed = $false
if (Get-NikkeCaptureFailureSummary $failureFixture) { throw '未拥有角色触发了识别失败提示。' }

'已验证本地重采状态、同机代采、本轮数据隔离、角色变更明细、资源码、组合码和失败提示。'
