param([string]$PackageRoot)
$ErrorActionPreference = 'Stop'
$project = if ($PackageRoot) { $PackageRoot } else { Split-Path (Split-Path $PSScriptRoot) }
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\DataCode.ps1')
. (Join-Path $project 'src\CaptureResults.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')

$roster = if ($PackageRoot) { 'src\roster-bundle.json' } else { 'src\roster-cn.json' }
$catalog = Read-NikkeCatalogData (Join-Path $project $roster)
$dictionary = Read-NikkeDataDictionary $catalog
$folder = Join-Path $project 'src\data-code'
$files = @(Get-ChildItem -LiteralPath $folder -File -Filter 'dictionary-v*.json')
if ($files.Count -ne 1 -or $files[0].Name -cne 'dictionary-v3.json' -or
    $dictionary.Version -ne 3 -or $dictionary.Roles.Count -ne 168) {
    throw '角色字典应仅提供 v3，且全部 168 名角色均有编号。'
}
$newDictionary = Read-NikkeCatalogData $files[0].FullName
$entries = 1..164 | ForEach-Object { "$_=$($newDictionary.characters.([string]$_))" }
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($entries -join '|')))).Replace('-','')
    if ($digest -cne '7B26CE4E7490E2336FBE170D5BBABAEBAE2F2104AD414FCC847FFB8CC4006457' -or
        @($newDictionary.characters.PSObject.Properties).Count -ne 168) { throw '原有角色编号或字典规模不符。' }
}
finally { $sha.Dispose() }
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
$cases = @(
    @{ Name='白雪公主'; Number=28; Id='1962e888-4a07-4acd-ba7b-adbc236cf393'; Code='NK2.AAMBHAEjAP8PmhOZNg' },
    @{ Name='白雪公主：纯真年代'; Number=90; Id='77528f9b-3e8a-49aa-931d-00175c1ac430'; Code='NK2.AAMBWgEjAP8P6_qY7w' },
    @{ Name='梅登：冰玫瑰'; Number=163; Id='33b1eefb-251e-4389-9f70-a861c7a1ca4b'; Code='NK2.AAMBowEjAP8POrIF3Q' },
    @{ Name='吉萝婷：寒冬杀手'; Number=164; Id='8e0131fa-3136-47fa-8c6e-3b052e70becc'; Code='NK2.AAMBpAEjAP8PgoIAwA' },
    @{ Name='索拉'; Number=165; Id='9fc5b135-d5af-4e5d-9aea-801f8398207b'; Code='NK2.AAMBpQEjAP8PJ1FcCw' },
    @{ Name='阿尔卡娜'; Number=166; Id='bf92175a-a462-4104-87a2-583b123587cd'; Code='NK2.AAMBpgEjAP8PiSPIjQ' },
    @{ Name='蕾贝儿'; Number=167; Id='f921a645-690c-4a0f-a433-3c5bfb638f86'; Code='NK2.AAMBpwEjAP8PLPCURg' },
    @{ Name='白雪公主：重型武装'; Number=168; Id='f99c04b4-cb56-4675-95ed-59ff3246dd44'; Code='NK2.AAMBqAEjAP8P-ULCtw' }
)
foreach ($case in $cases) {
    $role = $records[0].PSObject.Copy()
    $role.name = $case.Name
    $sample = ConvertTo-NikkeCodeRecord $role $dictionary
    if ($newDictionary.characters.([string]$case.Number) -cne $case.Id -or
        $dictionary.Roles[(Get-NikkeNameKey $case.Name)] -ne $case.Number -or
        [NikkeCollector.DataCode]::EncodeCharacters($dictionary.Version,[byte[][]]@(,([Convert]::FromBase64String($sample.Encoded)))) -cne $case.Code) {
        throw "$($case.Name) 的 UUID、编号或短帧不符。"
    }
}
if ((Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $statePath)).Count) {
    throw '首次启动不应从旧状态导入重采名单。'
}

$batch = foreach ($case in $cases[0,1,4,5,6,7]) {
    $copy = $records[0].PSObject.Copy()
    $copy.name = $case.Name
    $copy
}
$four = New-NikkeCharacterCode (Join-Path $directory 'new.xml') ($batch[2..5]) $dictionary
$mixed = New-NikkeCharacterCode (Join-Path $directory 'mixed.xml') $batch $dictionary
$resource = New-NikkeResourceCode @{ synchronizerLevel=582; consumables=@() }
if ($four.RecordCount -ne 4 -or $four.Code -cne 'NK2.AQNjWcqozPCffxmYXA4mV4BJACL7tQs' -or
    $mixed.RecordCount -ne 6 -or $mixed.Code -cne 'NK2.AQNjk2FUZvjPHwUml4LJZWByOZhcASYB9F-kHg' -or
    $resource -cne 'NKR1.AAEBxgQAgMBQxQ' -or
    [NikkeCollector.DataCode]::EncodeCapture($mixed.Code,$resource) -cne 'NKB2.HAEDY5NhVGb4zx8FJpeCyWVgcjmYXAEmAfRfpB4AAQHGBACAwFDF') {
    throw '新角色、新旧混合、资源或组合码与 robot 对接说明不一致。'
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
$oneCode = [NikkeCollector.DataCode]::EncodeCharacters($dictionary.Version,[byte[][]]@(,$oneRecord))
if ($oneCode -cne 'NK2.AAMBAQEjAP8P3wLRiQ') { throw "角色短帧偏离协议样例。$oneCode" }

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
