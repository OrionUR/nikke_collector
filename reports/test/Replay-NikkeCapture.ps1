[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][string]$OutputPath,
    [switch]$UseLiveNames
)
$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
$token = [Threading.CancellationToken]::None
$folder = (Resolve-Path -LiteralPath $Directory).Path
$characters = [Collections.Generic.List[object]]::new()
$issues = [Collections.Generic.List[string]]::new()
$labels = [Collections.Generic.HashSet[string]]::new()
$liveNames = if ($UseLiveNames) {
    Get-Content -LiteralPath (Join-Path $folder 'live-names.json') -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Get-ReplayPage {
    param([string]$Suffix, [string]$Kind)
    $file = Join-Path $folder "$index-$Suffix.png"
    if (-not [IO.File]::Exists($file)) { return }
    $image = [Drawing.Bitmap]::new($file)
    $images.Add($image)
    $page = Get-NikkePage $image $Kind
    if (-not $page) { throw "$Suffix 样张未通过 $Kind 页面识别。" }
    $page | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{
        Image = $image; Window = [IntPtr]::Zero
    })
    return $page
}

$previous = 0
$completed = @(Get-ChildItem -LiteralPath $folder -Filter '*-Return.png' -File |
    Where-Object BaseName -match '^\d+-Return$' | Sort-Object Name)
if (-not $completed.Count) { throw '没有找到已完成的角色样张。' }
foreach ($file in $completed) {
    $index = $file.BaseName.Split('-')[0]
    if ([int]$index -ne $previous + 1) { $issues.Add("$index 样张序号不连续。") }
    $previous = [int]$index
    $images = [Collections.Generic.List[Drawing.Bitmap]]::new()
    try {
        $role = [pscustomobject]@{
            Detail = Get-ReplayPage 'Detail' 'Equipment'
            Skills = Get-ReplayPage 'Skills' 'Skills'
            ReturnDetail = Get-ReplayPage 'Return' 'Equipment'
            Collection = Get-ReplayPage 'Collection' 'Collection'
            Gear = [ordered]@{}
        }
        if (-not $role.Detail -or -not $role.Skills) { throw '角色详情或技能样张缺失。' }
        foreach ($page in $role.Skills,$role.ReturnDetail) {
            if (-not [NikkeCollector.Raster]::SameRoleShape($role.Detail.Signature, $page.Signature)) {
                throw '该角色的页面间属性不一致。'
            }
        }
        if (-not $role.Collection -and -not [NikkeCollector.Raster]::HasEmptyCollection($role.Skills.Frame.Image)) {
            $issues.Add("$index 缺少收藏品样张和未佩戴标志。")
        }
        foreach ($part in $script:SlotPoints.Keys) {
            $gear = Get-ReplayPage $part 'Gear'
            if ($gear -and $gear.Part -cne $part) { $issues.Add("$index $part 弹窗部位不一致。") }
            if (-not $gear -and (Test-NikkeOverload $role.Detail.Frame.Image $part $role.Detail.OffsetY)) {
                $issues.Add("$index $part 缺少改造装备样张。")
            }
            $role.Gear[$part] = $gear
        }
        $name = if ($liveNames -and $liveNames.PSObject.Properties[$index]) { $liveNames.$index }
        else {
            try { Read-NikkeRoleName $role $token } catch { $issues.Add("$index 姓名 $($_.Exception.Message)") }
        }
        if ($name -and -not $labels.Add($name)) { $issues.Add("$index 重复姓名 $name。") }
        $stars = try { Read-NikkeStarLevel $role.Detail.Frame.Image } catch { $issues.Add("$index 星级 $($_.Exception.Message)") }
        $skills = try { @(Read-NikkeSkills $role.Skills.Frame.Image $role.Skills.OffsetY) } catch { $issues.Add("$index 技能 $($_.Exception.Message)") }
        $collection = if ($role.Collection) {
            try { Read-NikkeCollection $role.Collection.Frame.Image } catch { $issues.Add("$index 收藏品 $($_.Exception.Message)"); $null }
        } else { $null }
        $parts = [ordered]@{}
        $gearLevels = [ordered]@{}
        foreach ($part in $role.Gear.Keys) {
            $gear = $role.Gear[$part]
            if ($gear) {
                try { $gearLevels[$part] = Read-NikkeGearLevel $role $part }
                catch { $issues.Add("$index $part 装备等级 $($_.Exception.Message)") }
            }
            $rows = [Collections.Generic.List[object]]::new()
            foreach ($center in $gear.RowsY) {
                try { $rows.Add((Read-NikkeGearRow $gear $center)) }
                catch { $issues.Add("$index $part 第 $($rows.Count + 1) 行 $($_.Exception.Message)"); $rows.Add($null) }
            }
            $parts[$part] = if ($rows.Count) { $rows.ToArray() } else { @($null,$null,$null) }
        }
        $characters.Add([ordered]@{
            name = $name; starDisplay = $stars.Display; stars = $stars.Stars
            skills = @($skills); collection = $collection; gear = $parts; gearLevels = $gearLevels
        })
    }
    catch { $issues.Add("$index 页面 $($_.Exception.Message)") }
    finally { foreach ($image in $images) { $image.Dispose() } }
}
$result = [ordered]@{ count = $characters.Count; characters = $characters.ToArray(); issues = $issues.ToArray() }
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
[IO.File]::WriteAllText($destination, (ConvertTo-Json -InputObject $result -Depth 12) + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
[Console]::WriteLine("样张回放 $($characters.Count) 名，发现 $($issues.Count) 项问题。")
foreach ($issue in $issues) { [Console]::WriteLine($issue) }
if ($issues.Count) { exit 1 }
