$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $project 'src\CapturePause.cs')
Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Threading;

namespace NikkeCollector
{
    public sealed class SearchTestFrame : IDisposable
    {
        public readonly IntPtr Window = new IntPtr(1);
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
        public static int Typed, Pasted;
        public static volatile int Foreground;
        public static bool ReplaceWithQuestion, PasteUnavailable;
        public static Stopwatch ClearDelay;
        public static CancellationTokenSource StopAfterClear;

        public static void Reset(int failures, string oldText, string hint, string target)
        {
            Input = oldText;
            Hint = hint;
            Target = target;
            ReloadFailures = failures;
            Clicks = Clears = Attempts = Frames = Disposed = 0;
            Typed = Pasted = 0;
            Foreground = 1;
            ReplaceWithQuestion = PasteUnavailable = false;
            ClearDelay = null;
            StopAfterClear = null;
        }

        public static IntPtr ForegroundGame() { return new IntPtr(Foreground); }
        public static string ForegroundProcessName() { return "Browser"; }
        public static SearchTestFrame Capture(IntPtr window) { return new SearchTestFrame(Input); }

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
            Typed++;
            if (Attempts > ReloadFailures)
                Input = ReplaceWithQuestion ? new string('?', text.Length) : text;
        }

        public static bool TryPasteText(SearchTestFrame frame, string text, CancellationToken cancellation)
        {
            cancellation.ThrowIfCancellationRequested();
            Pasted++;
            if (PasteUnavailable) return false;
            if (Attempts > ReloadFailures) Input = text;
            return true;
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
function Test-NikkeSearchText {
    param($Image,$Text,[ref]$Observed)
    if ($Observed) { $Observed.Value = $Image }
    $Image -ceq $Text
}

function Test-NikkeResumeFrame {
    param($Page,$Frame)
    $Page.Frame.Window -eq $Frame.Window -and $Page.Frame.Image -ceq $Frame.Image
}

function Write-NikkeDiagnosticFrame {
    param($State,$Frame,$Page,[switch]$Failure,[switch]$CropOnly,$Region,$Detail)
    if (-not $Failure) { return }
    if (-not $CropOnly -or $Page -cne 'SearchInputMismatch' -or $Region.Width -ne 590) {
        throw '搜索失败应只保留输入框区域。'
    }
    if ($State.FailureFrame) { $State.FailureFrame.Image.Dispose() }
    $State.FailureFrame = [pscustomobject]@{
        Image = [NikkeCollector.SearchTestFrame]::new($Frame.Image); Page = $Page; Detail = $Detail
    }
    if ($script:stopOnMismatch) { $script:stopOnMismatch.Cancel() }
}

function Complete-NikkeDiagnosticScope {
    param($State,$Failure)
    $State.Archived = "$Failure $($State.FailureFrame.Detail)"
    $State.FailureFrame.Image.Dispose()
    $State.FailureFrame = $null
}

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

[NikkeCollector.Desktop]::Reset(0,'白鹤',$hint,$target)
$script:NikkeCapturePause = [NikkeCollector.CapturePause]::new()
$stop = [Threading.CancellationTokenSource]::new(6500)
$observer = [PowerShell]::Create()
try {
    $pending = $observer.AddScript({
        param($Pause,$Cancellation)
        $ErrorActionPreference = 'Stop'
        while ([NikkeCollector.Desktop]::ClearDelay.ElapsedMilliseconds -lt 220) {
            [void]$Cancellation.WaitHandle.WaitOne(20)
            $Cancellation.ThrowIfCancellationRequested()
        }
        [NikkeCollector.Desktop]::Foreground = 0
        while ($Pause.State -ne 'Paused') {
            [void]$Cancellation.WaitHandle.WaitOne(20)
            $Cancellation.ThrowIfCancellationRequested()
        }
        $null = $Cancellation.WaitHandle.WaitOne(500)
        if ([NikkeCollector.Desktop]::Attempts) { throw '搜索框暂停时仍尝试输入。' }
        [NikkeCollector.Desktop]::Foreground = 1
        $Pause.Toggle()
    }.ToString()).AddArgument($script:NikkeCapturePause).AddArgument($stop.Token).BeginInvoke()
    Submit-NikkeSearch $window $target $stop.Token
    [void]$observer.EndInvoke($pending)
    if ($observer.Streams.Error.Count -or [NikkeCollector.Desktop]::Attempts -ne 1 -or
        [NikkeCollector.Desktop]::Clicks -ne 1 -or [NikkeCollector.Desktop]::ClearDelay.ElapsedMilliseconds -lt 2500 -or
        [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
        throw '搜索框清空后的等待未能暂停并正常继续。'
    }
}
finally {
    $stop.Cancel()
    $observer.Dispose()
    $stop.Dispose()
    $script:NikkeCapturePause = $null
}

[NikkeCollector.Desktop]::Reset(0,$hint,$hint,$target)
[NikkeCollector.Desktop]::ReplaceWithQuestion = $true
$script:NikkeSearchPreferPaste = $false
$script:NikkeCaptureDiagnostics = @{}
Submit-NikkeSearch $window $target $token
if ([NikkeCollector.Desktop]::Typed -ne 1 -or [NikkeCollector.Desktop]::Pasted -ne 1 -or
    [NikkeCollector.Desktop]::Clicks -ne 1 -or -not $script:NikkeSearchPreferPaste -or
    $script:NikkeCaptureDiagnostics.FailureFrame -or [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
    throw '查到问号后应换用粘贴并核对，恢复成功后应释放暂存诊断图。'
}

[NikkeCollector.Desktop]::Reset(0,$hint,$hint,'D')
Submit-NikkeSearch $window 'D' $token
if ([NikkeCollector.Desktop]::Typed -ne 1 -or [NikkeCollector.Desktop]::Pasted -ne 0) {
    throw '纯 ASCII 姓名应沿用按键路径。'
}

[NikkeCollector.Desktop]::Reset(0,$hint,$hint,$target)
[NikkeCollector.Desktop]::PasteUnavailable = $true
Submit-NikkeSearch $window $target $token
if ([NikkeCollector.Desktop]::Typed -ne 1 -or [NikkeCollector.Desktop]::Pasted -ne 1 -or
    [NikkeCollector.Desktop]::Clicks -ne 1 -or $script:NikkeSearchPreferPaste) {
    throw '粘贴不可用时应回到按键路径并核对回显。'
}

[NikkeCollector.Desktop]::Reset(0,$hint,$hint,$target)
[NikkeCollector.Desktop]::ReplaceWithQuestion = $true
$script:stopOnMismatch = [Threading.CancellationTokenSource]::new()
$cancelled = $false
try {
    try { Find-NikkeSearchHits $window $target $script:stopOnMismatch.Token }
    catch [OperationCanceledException] { $cancelled = $true }
}
finally { $script:stopOnMismatch.Dispose(); $script:stopOnMismatch = $null }
if (-not $cancelled -or [NikkeCollector.Desktop]::Clicks -ne 0 -or [NikkeCollector.Desktop]::Pasted -ne 0 -or
    $script:NikkeCaptureDiagnostics.Archived -cnotmatch '未确认时停止.*莉贝雷利奥.*Unicode 模拟按键.*\?{5}' -or
    [NikkeCollector.Desktop]::Frames -ne [NikkeCollector.Desktop]::Disposed) {
    throw '输入问号后停止应保存异常诊断，禁止提交搜索并释放截图。'
}

'搜索验证通过，覆盖清空后等待与失焦恢复、F8 和取消、限次重试、问号切换 Unicode 粘贴、粘贴不可用和手动停止保留证据。'
