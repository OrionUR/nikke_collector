$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\DataCode.ps1')
. (Join-Path $project 'src\CaptureResults.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')

$catalog = Read-NikkeCatalogData (Join-Path $project 'src\roster-cn.json')
$dictionary = Read-NikkeDataDictionary $catalog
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
$statePath = Join-Path $directory 'state.xml'
$full = New-NikkeCodeBatch $statePath $records $dictionary
if ($full.Frame.Records.Count -ne 18 -or $full.Frame.Revision -ne 1 -or $full.Issues.Count) {
    throw '首次采集未生成包含全部 18 名角色的数据码。'
}
$state = Read-NikkeCodeState $statePath
if ($state.LatestRecords.Count -ne 18 -or $state.Confirmed.Count -or $state.Revision -ne 0) {
    throw '采集成功后的待确认记录和已确认基准不符。'
}
if ((New-NikkeCodeBatch $statePath $records $dictionary).Frame.Code -cne $full.Frame.Code) {
    throw '未确认时重复采集相同数据丢失了原批次。'
}
if ((Confirm-NikkeCodeReceipt $statePath "NK1-ACK 1 $($full.Frame.Checksum)" $dictionary.Version) -ne 1 -or
    (New-NikkeCodeBatch $statePath $records $dictionary).Frame) {
    throw '确认首次批次后，重复采集仍生成了新码。'
}

$records[2].skills[1] = 9
$early = New-NikkeCodeBatch $statePath @($records[2]) $dictionary
$records[3].skills[1] = 10
$invalid = $records[2].PSObject.Copy()
$invalid.skills = [int[]]@(1,0,3)
$carried = New-NikkeCodeBatch $statePath @($records[3],$invalid) $dictionary
if ($early.Frame.Revision -ne 2 -or $early.Frame.Records.Count -ne 1 -or
    $carried.Frame.Revision -ne 2 -or $carried.Frame.Records.Count -ne 2 -or $carried.Issues.Count -ne 1) {
    throw '下一轮漏掉未重新采集或读数失败角色的待确认变化。'
}
$records[2].skills[1] = 10
$newer = New-NikkeCodeBatch $statePath @($records[2]) $dictionary
if ($newer.Frame.Code -ceq $carried.Frame.Code -or $newer.Frame.Records.Count -ne 2) {
    throw '已经待确认的角色再次变化后未写入最新读数。'
}
$earlyReceipt = "NK1-ACK 2 $($early.Frame.Checksum)"
if ((Confirm-NikkeCodeReceipt $statePath $earlyReceipt $dictionary.Version) -ne 2) { throw '旧批次的有效回执被拒绝。' }
$state = Read-NikkeCodeState $statePath
$earlyRole = @($early.Frame.Records.Keys)[0]
if ($state.Pending.Revision -ne 3 -or $state.Pending.Records.Count -ne 2 -or
    $state.Confirmed[$earlyRole] -cne $early.Frame.Records[$earlyRole]) {
    throw '旧批次回执覆盖了更新的未确认读数。'
}
if ((Confirm-NikkeCodeReceipt $statePath $earlyReceipt $dictionary.Version) -ne 2 -or
    (New-NikkeCodeBatch $statePath @() $dictionary).Frame.Code -cne $state.Pending.Code) {
    throw '重复回执或空本轮破坏了待确认批次。'
}
$rejectedReceipt = $false
try { [void](Confirm-NikkeCodeReceipt $statePath 'NK1-ACK 3 8aa530ab' $dictionary.Version) }
catch { $rejectedReceipt = $_.Exception.Message -like '*不匹配*' }
if (-not $rejectedReceipt -or (Read-NikkeCodeState $statePath).Revision -ne 2) { throw '无效回执推进了基准。' }
if ((Confirm-NikkeCodeReceipt $statePath "NK1-ACK 3 $($state.Pending.Checksum)" $dictionary.Version) -ne 3 -or
    (New-NikkeCodeBatch $statePath $records $dictionary).Frame) {
    throw '确认最新批次后未清除已录入的变化。'
}
$records[2].skills[1] = 8
$obsolete = New-NikkeCodeBatch $statePath @($records[2]) $dictionary
$records[2].skills[1] = 10
if ((New-NikkeCodeBatch $statePath @($records[2]) $dictionary).Frame) {
    throw '数值回到已确认读数时仍生成了数据码。'
}
[void](Confirm-NikkeCodeReceipt $statePath "NK1-ACK 4 $($obsolete.Frame.Checksum)" $dictionary.Version)
$state = Read-NikkeCodeState $statePath
if ($state.Pending.Revision -ne 5 -or $state.Pending.Records.Count -ne 1 -or
    $state.Pending.Records[$earlyRole] -cne $state.LatestRecords[$earlyRole]) {
    throw '迟到的回执未重新生成回到最新读数的增量。'
}

$partialPath = Join-Path $directory 'partial.xml'
$first = New-NikkeCodeBatch $partialPath @($records[0]) $dictionary
$beforeAck = New-NikkeCodeBatch $partialPath @($records[1]) $dictionary
if ($beforeAck.Frame.Revision -ne 1 -or $beforeAck.Frame.Records.Count -ne 2 -or
    (Read-NikkeCodeState $partialPath).Confirmed.Count) {
    throw '从未收到 ACK 时，下一次采集未按首次批次保留全部读数。'
}
$failurePath = Join-Path $directory 'failed-recognition.xml'
$oldBatch = New-NikkeCodeBatch $failurePath @($records[0]) $dictionary
$failedKey = [string]$dictionary.Roles[(Get-NikkeNameKey $records[0].name)]
$filtered = New-NikkeCodeBatch $failurePath @($records[1]) $dictionary -FailedNames @($records[0].name)
$filteredState = Read-NikkeCodeState $failurePath
if ($filtered.Frame.Records.Count -ne 1 -or $filtered.Frame.Records.ContainsKey($failedKey) -or
    $filteredState.LatestRecords[$failedKey] -cne $oldBatch.Frame.Records[$failedKey]) {
    throw '角色识别失败时，新数据码混入该角色的旧读数，或破坏了旧的记录。'
}
if ((New-NikkeCodeBatch $failurePath @($records[2]) $dictionary).Frame.Records.ContainsKey($failedKey)) {
    throw '未重新确认角色数据时，失败角色重新出现在新数据码中。'
}
[void](Confirm-NikkeCodeReceipt $failurePath "NK1-ACK 1 $($oldBatch.Frame.Checksum)" $dictionary.Version)
$records[0].skills[0] = 4
if (-not (New-NikkeCodeBatch $failurePath @($records[0]) $dictionary).Frame.Records.ContainsKey($failedKey)) {
    throw '失败角色重新识别成功后仍被排除在数据码之外。'
}
$records[0].skills[0] = 1
$legacyPath = Join-Path $directory 'legacy.xml'
$legacy = [pscustomobject]@{ Revision = [uint32]0; Confirmed = @{}; Pending = $first.Frame }
Export-Clixml -LiteralPath $legacyPath -InputObject $legacy -Depth 6
if ((Get-NikkePendingCode $legacyPath $dictionary.Version).Code -cne $first.Frame.Code -or
    (New-NikkeCodeBatch $legacyPath @($records[1..17]) $dictionary).Frame.Records.Count -ne 18) {
    throw '从旧版恢复时未保留上一批待确认数据。'
}

$automaticPath = Join-Path $directory 'v021.xml'
Export-Clixml -LiteralPath $automaticPath -InputObject ([pscustomobject]@{ Revision = [uint32]3; Records = $full.Frame.Records }) -Depth 6
$restored = Get-NikkePendingCode $automaticPath $dictionary.Version
if ($restored.Revision -ne 1 -or $restored.Records.Count -ne 18 -or (Read-NikkeCodeState $automaticPath).Confirmed.Count) {
    throw 'v0.2.1 本地保存的记录被误当成 robot 已确认数据。'
}
$rebased = Restore-NikkeCodeRevision $automaticPath '数据码基准不一致，当前导入版本为 1。' $dictionary.Version
$recoveryState = Read-NikkeCodeState $automaticPath
if ($rebased.Revision -ne 2 -or $rebased.Records.Count -ne 18 -or $recoveryState.Revision -ne 0 -or $recoveryState.Confirmed.Count) {
    throw '按 robot 的版本重新生成时漏掉了未确认记录。'
}
$oldRecoveryPath = Join-Path $directory 'v022.xml'
$recoveryState.Revision = [uint32]1
$recoveryState.PSObject.Properties.Remove('RecoveryRevision')
Export-Clixml -LiteralPath $oldRecoveryPath -InputObject $recoveryState -Depth 6
$newFirst = Get-NikkePendingCode $oldRecoveryPath $dictionary.Version
if ($newFirst.Revision -ne 1 -or $newFirst.Code -cne $restored.Code) {
    throw 'v0.2.2 未确认的旧序号仍在用于首次编码。'
}
if ((Confirm-NikkeCodeReceipt $oldRecoveryPath "NK1-ACK 2 $($rebased.Checksum)" $dictionary.Version) -ne 2) {
    throw '已经发给 robot 的旧码收到有效回执后未被确认。'
}
[void](Confirm-NikkeCodeReceipt $automaticPath "NK1-ACK 2 $($rebased.Checksum)" $dictionary.Version)
$state = Read-NikkeCodeState $automaticPath
if ($state.Confirmed.Count -ne 18 -or $state.Pending -or $state.RecoveringRevision) {
    throw '迁移数据确认后未恢复正常增量流程。'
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
$initial = New-NikkeCodeBatch $rescanPath @($old) $dictionary
if (@(Get-NikkeConfirmedNames $selectedNames $dictionary (Read-NikkeCodeState $rescanPath)).Count -or $initial.ChangedRecords.Count) {
    throw '把未确认记录当作可跳过名单或对比基准。'
}
[void](Confirm-NikkeCodeReceipt $rescanPath "NK1-ACK 1 $($initial.Frame.Checksum)" $dictionary.Version)
$eligible = @(Get-NikkeConfirmedNames $selectedNames $dictionary (Read-NikkeCodeState $rescanPath))
if ($eligible.Count -ne 1 -or $eligible[0] -cne $old.name) { throw '可跳过名单未按 ACK 和本轮已选妮姬取交集。' }

$updated = New-NikkeCodeBatch $rescanPath @($current,$records[1]) $dictionary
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
$carry = New-NikkeCodeBatch $rescanPath @($records[1]) $dictionary
$repeat = New-NikkeCodeBatch $rescanPath @($current) $dictionary
if ($carry.Frame.Code -cne $updated.Frame.Code -or $carry.ChangedRecords.Count -or
    $repeat.ChangedRecords[$old.name].Before -cne $entries.Before) {
    throw '未重采角色被列为变化，或未确认的数据覆盖了 ACK 对比基准。'
}
[void](Confirm-NikkeCodeReceipt $rescanPath "NK1-ACK 2 $($repeat.Frame.Checksum)" $dictionary.Version)
if ((New-NikkeCodeBatch $rescanPath @($current) $dictionary).ChangedRecords.Count) { throw 'ACK 确认后重采相同数据仍显示变化。' }
$current.collection = @{ type = 'favorite'; stage = 1 }
$current.gear['臂部'][2] = @('优越代码伤害增加','9.54%')
$differentKind = New-NikkeCodeBatch $rescanPath @($current) $dictionary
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

foreach ($code in @($full.Frame.Code,$beforeAck.Frame.Code,$restored.Code,$rebased.Code)) {
    if ((Read-CodeBytes $code)[0] -band 2) { throw '从未收到 ACK 的全量码使用了增量标记。' }
}
if (-not ((Read-CodeBytes $carried.Frame.Code)[0] -band 2)) { throw '收到 ACK 后未使用增量标记。' }

$characterCode = $full.Frame.Code
$resourceCode = $vectors[0].code
$combinedCode = [NikkeCollector.DataCode]::EncodeCapture($characterCode,$resourceCode)
if ($combinedCode -cnotlike 'NKB1.*' -or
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
if ($session.Stopped -or $session.Issues.Count -ne 1 -or -not $session.Characters -or $session.Resources) {
    throw '资源采集失败后没有保留可单独交付的角色结果。'
}
'已验证 18 人批次、回执推进基准、未确认记录延续、旧批次和重复回执、失败保护及旧版迁移。已验证 ACK 可跳过名单、重采变化明细、资源字典、组合码和三种采集选择。'
