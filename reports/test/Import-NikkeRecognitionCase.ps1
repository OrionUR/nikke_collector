[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArchivePath,
    [Parameter(Mandatory)][int]$FrameId,
    [Parameter(Mandatory)][ValidateSet('Synchronizer','Outpost','Skill1','Skill2','Skill3','Material','Consumable')][string]$Field,
    [Parameter(Mandatory)][string]$Expected,
    [string]$Directory
)

# Only import after a human or a separate reference has confirmed the label.
# Discard logs, account data, codes and OCR guesses. No archive paths go to disk.
$ErrorActionPreference = 'Stop'
if (-not $Directory) { $Directory=Join-Path $PSScriptRoot 'frames\confirmed-digits' }
Add-Type -AssemblyName System.Drawing,System.IO.Compression.FileSystem
$phase = 'resources'
switch -Regex ($Field) {
    '^Synchronizer$' { $name='同步器等级'; $pattern='^[1-9][0-9]{0,4}$' }
    '^Outpost$' { $name='防御等级与产出复核'; $pattern='^[1-9][0-9]{0,3}(/[1-9][0-9]{0,4}){3}$' }
    '^Skill([123])$' { $name="技能 $($Matches[1])"; $phase='characters'; $pattern='^([1-9]|10)$' }
    '^(Material|Consumable)$' { $name='物品名称、数量与规格'; $pattern='^(0|[1-9][0-9]{0,14})$' }
}
if ($Expected -cne 'reject' -and $Expected -cnotmatch $pattern) { throw "请提供独立核实的 $Field 读数。基地使用 等级/信用点/战斗数据辑/芯尘。" }
$archive=[IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $ArchivePath).FullName)
$sha=[Security.Cryptography.SHA256]::Create()
function Get-CaseHash([byte[]]$Bytes) { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','').ToLowerInvariant() }
try {
    $index=@{}
    foreach ($entry in $archive.Entries) {
        $key=$entry.FullName.Replace('\','/')
        if ($index.ContainsKey($key)) { throw '压缩包有重名条目。' }
        $index[$key]=$entry
    }
    $log=$index["$phase/observations.jsonl"]
    if (-not $log -or $log.Length -gt 32MB) { throw '缺少识别记录或文件过大。' }
    $reader=[IO.StreamReader]::new($log.Open())
    try {
        $rows=@(while ($null -ne ($line=$reader.ReadLine())) {
            if (-not $line.Contains($name)) { continue }
            $r=$line | ConvertFrom-Json
            if ($r.field -ceq $name -and $r.frameId -eq $FrameId) { $r }
        })
    } finally { $reader.Dispose() }
    if ($rows.Count -ne 1) { throw "无法唯一确定第 $FrameId 帧 $name。" }
    $row=$rows[0]
    $refs=@($row.images)
    if ($Field -in 'Material','Consumable') { $refs=@($refs | Where-Object { $_.area[2] -eq 504 -and $_.area[3] -eq 88 }) }
    $count=if ($Field -eq 'Outpost') { 4 } else { 1 }
    if ($refs.Count -ne $count) { throw '局部图不完整。' }
    $pictures=@(foreach ($ref in $refs) {
        $e=$index[$ref.file]
        [int[]]$rect=$ref.area
        if ($rect.Count -ne 4 -or $rect[0] -lt 0 -or $rect[1] -lt 0 -or $rect[2] -notin 1..504 -or
            $rect[3] -notin 1..120 -or $rect[0]+$rect[2] -gt 2560 -or $rect[1]+$rect[3] -gt 1440 -or
            -not $e -or $e.Length -gt 512KB -or $e.Name -cnotmatch '^[0-9a-f]{64}\.png$') { throw '局部图范围或格式无效。' }
        $s=$e.Open()
        $buf=[IO.MemoryStream]::new()
        try { $s.CopyTo($buf); $bytes=$buf.ToArray() } finally { $s.Dispose(); $buf.Dispose() }
        $hash=Get-CaseHash $bytes
        if ($e.Name -cne "$hash.png" -or $bytes.Length -lt 24 -or
            [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,16)) -ne $rect[2] -or
            [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,20)) -ne $rect[3]) { throw '局部图校验失败。' }
        [ordered]@{area=$rect; hash=$hash; png=[Convert]::ToBase64String($bytes)}
    })
    $id=Get-CaseHash ([Text.Encoding]::UTF8.GetBytes("$Field/$($pictures.hash -join '/')"))
    $width=if ($row.client) { [int]$row.client[0] } else { 0 }
    $record=[ordered]@{field=$Field; expected=$Expected; width=$width; pictures=$pictures}
    [void][IO.Directory]::CreateDirectory($Directory)
    $path=Join-Path $Directory "$id.json"
    if ([IO.File]::Exists($path)) {
        $prior=Get-Content -LiteralPath $path -Encoding UTF8 -Raw | ConvertFrom-Json
        if ($prior.expected -cne $Expected) { throw '同一组截图已有不同的确认值，请复核。' }
        return "已收录 $Field $id"
    }
    $json=ConvertTo-Json -InputObject $record -Depth 5 -Compress
    $writer=[IO.StreamWriter]::new([IO.File]::Open($path,'CreateNew','Write','None'),[Text.UTF8Encoding]::new($false))
    try { $writer.WriteLine($json) } finally { $writer.Dispose() }
    "收录 $Field $id"
} finally { $sha.Dispose(); $archive.Dispose() }
