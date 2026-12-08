$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Threading;

namespace NikkeCollector
{
    public sealed class SearchTestFrame : IDisposable
    {
        public string Image { get; private set; }
        public SearchTestFrame(string text) { Image = text; Desktop.Frames++; }
        public void Dispose() { Desktop.Disposed++; }
    }

    public static class Desktop
    {
        public static string Input;
        public static string Hint;
        public static string Target;
        public static int ReloadFailures;
        public static int Clicks, Clears, Attempts, Frames, Disposed;
        public static Stopwatch ClearDelay;
        public static CancellationTokenSource StopAfterClear;

        public static void Reset(int failures, string oldText, string hint, string target)
        {
            Input = oldText;
            Hint = hint;
            Target = target;
            ReloadFailures = failures;
            Clicks = Clears = Attempts = Frames = Disposed = 0;
            ClearDelay = null;
            StopAfterClear = null;
        }

        public static void Click(SearchTestFrame frame, int x, int y)
        {
            if (x == 1458)
            {
                Clears++;
                Input = Hint;
                ClearDelay = Stopwatch.StartNew();
                if (StopAfterClear != null) StopAfterClear.CancelAfter(250);
            }
            if (x == 1210)
            {
                if (ClearDelay != null && ClearDelay.ElapsedMilliseconds < 2000)
                    throw new InvalidOperationException("Focused the search box before the clear delay ended.");
                Attempts++;
            }
            if (x == 1527)
            {
                if (frame.Image != Target || Input != Target)
                    throw new InvalidOperationException("Submitted search before the query appeared.");
                Clicks++;
            }
        }

        public static void TypeText(SearchTestFrame frame, string text)
        {
            if (Attempts > ReloadFailures) Input = text;
        }
    }
}
'@
. (Join-Path $project 'src\CaptureControls.ps1')
. (Join-Path $project 'src\Search.ps1')
function Assert-NikkeRunning {
    param($Cancellation)
    $Cancellation.ThrowIfCancellationRequested()
    $elapsed = [NikkeCollector.Desktop]::ClearDelay.ElapsedMilliseconds
    if ($script:simulateStopKey -and $elapsed -ge 250 -and $elapsed -lt 700) {
        throw [OperationCanceledException]::new('已按 F8 停止采集。')
    }
}
function Wait-NikkePage {
    param($Window,$Expected,$Cancellation,[switch]$Quick)
    Assert-NikkeRunning $Cancellation
    [pscustomobject]@{ Frame = [NikkeCollector.SearchTestFrame]::new([NikkeCollector.Desktop]::Input) }
}
function Test-NikkeSearchText { param($Image,$Text) $Image -ceq $Text }

$window = [IntPtr]1
$token = [Threading.CancellationToken]::None
$hint = '搜索妮姬的名字'
$target = '莉贝雷利奥'
[NikkeCollector.Desktop]::Reset(2,'白鹤',$hint,$target)
Submit-NikkeSearch $window $target $token
if ([NikkeCollector.Desktop]::Attempts -ne 3 -or [NikkeCollector.Desktop]::Clicks -ne 1 -or
    [NikkeCollector.Desktop]::Clears -ne 1 -or [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
    throw '清除旧搜索后，延迟恢复的输入没有安全重试。'
}

[NikkeCollector.Desktop]::Reset(5,'白鹤',$hint,$target)
$rejected = $false
try { Submit-NikkeSearch $window $target $token } catch [FormatException] { $rejected = $true }
if (-not $rejected -or [NikkeCollector.Desktop]::Clicks -ne 0 -or
    [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
    throw '始终无法输入时，应跳过角色并保持零次搜索提交。'
}

[NikkeCollector.Desktop]::Reset(0,$hint,$hint,$target)
Submit-NikkeSearch $window $target $token
if ([NikkeCollector.Desktop]::Clears -ne 0 -or [NikkeCollector.Desktop]::Attempts -ne 1 -or [NikkeCollector.Desktop]::Clicks -ne 1) {
    throw '空搜索框的首次输入发生了额外清除或重复提交。'
}

[NikkeCollector.Desktop]::Reset(0,'白鹤',$hint,$target)
$stop = [Threading.CancellationTokenSource]::new()
[NikkeCollector.Desktop]::StopAfterClear = $stop
try {
    $cancelled = $false
    try { Submit-NikkeSearch $window $target $stop.Token } catch [OperationCanceledException] { $cancelled = $true }
    if (-not $cancelled -or [NikkeCollector.Desktop]::Clears -ne 1 -or [NikkeCollector.Desktop]::Attempts -ne 0 -or
        [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
        throw '清空后等待期间取消，仍发出了点击或未释放截图。'
    }
}
finally { $stop.Dispose() }

[NikkeCollector.Desktop]::Reset(0,'白鹤',$hint,$target)
$script:simulateStopKey = $true
$stopped = $false
try { Submit-NikkeSearch $window $target $token }
catch [OperationCanceledException] { $stopped = $true }
finally { $script:simulateStopKey = $false }
if (-not $stopped -or [NikkeCollector.Desktop]::Attempts -ne 0) {
    throw '清空后等待期间没有响应 F8。'
}
'已验证清空后等待 2 秒、F8 和取消、空框首次输入、限次重试及未确认时禁止提交。'
