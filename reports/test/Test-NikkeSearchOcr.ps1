[CmdletBinding()]
param([string]$FrameDirectory)

$ErrorActionPreference = 'Stop'
if (-not $FrameDirectory) { $FrameDirectory = Join-Path $PSScriptRoot 'frames\v023-roster-audit' }
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Search.ps1')

$cases = @(
    @{ File = '047-待核实.jpg'; Name = '吉洛'; Reject = @('洛','桑迪') }
    @{ File = '076-待核实.jpg'; Name = '布兰儿'; Reject = @('布兰','布蕾德','布丽德') }
    @{ File = '086-待核实.jpg'; Name = '森'; Reject = @('杨','D') }
    @{ File = '100-待核实.jpg'; Name = '哈兰'; Reject = @('哈','兰','桑迪') }
    @{ File = '004-待核实.jpg'; Name = '哈兰'; Reject = @('哈','兰','桑迪') }
    @{ File = '101-待核实.jpg'; Name = '杨'; Reject = @('森','N') }
    @{ File = '120-待核实.jpg'; Name = '桑迪'; Reject = @('吉洛','桑') }
    @{ File = '141-待核实.jpg'; Name = '百合'; Reject = @('合','白鹤') }
    @{ File = '161-待核实.jpg'; Name = 'iDoll太阳'; Reject = @('iDoll','太阳','iDoll海洋','iDoll花朵') }
)

foreach ($case in $cases) {
    $image = [Drawing.Bitmap]::new((Resolve-Path -LiteralPath (Join-Path $FrameDirectory $case.File)).Path)
    try {
        if (-not (Test-NikkeSearchText $image $case.Name)) {
            throw "未能识别 $($case.File) 中的 $($case.Name)。"
        }
        foreach ($other in ($case.Reject + '搜索妮姬的名字')) {
            if (Test-NikkeSearchText $image $other) {
                throw "把 $($case.File) 中的 $($case.Name) 误认成了 $other。"
            }
        }
    }
    finally { $image.Dispose() }
}

'已验证 8 名漏识别妮姬的 9 张实机样张，并拒绝错名、截断姓名和空白提示。'
