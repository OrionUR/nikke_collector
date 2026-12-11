$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $project 'src\CapturePause.cs')
Add-Type -Path (Join-Path $project 'src\Raster.cs') -ReferencedAssemblies System.dll,System.Drawing.dll
Add-Type -ReferencedAssemblies System.dll,System.Drawing.dll -TypeDefinition @'
using System;
using System.Drawing;
using System.Threading;

namespace NikkeCollector
{
    public sealed class WindowFrame : IDisposable
    {
        public readonly IntPtr Window;
        public readonly Rectangle Client = new Rectangle(0, 0, 2560, 1440);
        public readonly Bitmap Image = new Bitmap(2560, 1440, System.Drawing.Imaging.PixelFormat.Format32bppRgb);

        public WindowFrame(IntPtr window, int view)
        {
            Window = window;
            using (Graphics graphics = Graphics.FromImage(Image))
            {
                graphics.Clear(Color.White);
                if (view != 0)
                    graphics.FillRectangle(Brushes.Black, 132, 530, 102, 115);
            }
        }

        public void Dispose() { Image.Dispose(); }
    }

    public static class Desktop
    {
        public static volatile int Foreground = 1, View;
        public static int Inputs, LoseOnInput;
        public static volatile bool StopKey;
        public static IntPtr ForegroundGame() { return new IntPtr(Foreground); }
        public static string ForegroundProcessName() { return Foreground == 0 ? "Browser" : "NIKKE"; }
        public static bool IsStopKeyDown() { return StopKey; }
        private static void CheckForeground(IntPtr window)
        {
            if (window == ForegroundGame()) return;
            var failure = new InvalidOperationException("Game is not in the foreground.");
            failure.Data["NikkeForegroundProcess"] = ForegroundProcessName();
            throw failure;
        }
        public static WindowFrame Capture(IntPtr window)
        {
            CheckForeground(window);
            return new WindowFrame(window, View);
        }
        public static void RecordInput(WindowFrame frame)
        {
            if (Interlocked.Exchange(ref LoseOnInput, 0) != 0)
                Foreground = 0;
            CheckForeground(frame.Window);
            Interlocked.Increment(ref Inputs);
        }
    }
}
'@

$runCapture = {
    param($Project,$Pause,$Cancellation,[string[]]$Names,[bool]$Resources,[bool]$PauseBetweenPhases,[string]$AutoMode)
    $ErrorActionPreference = 'Stop'
    . (Join-Path $Project 'src\CaptureSession.ps1')
    . (Join-Path $Project 'src\Navigation.ps1')

    function Get-NikkePage {
        param($Image,$Expected)
        if ($AutoMode -eq 'Transition' -and $Image.GetPixel(160,560).R -eq 0) { return }
        [pscustomobject]@{ Page = $Expected }
    }
    $collector = {
        param($Names,[switch]$AccountResources,$Pause,$Cancellation)
        $script:NikkeCapturePause = $Pause
        $Pause.TrackWindow([IntPtr]1)
        if ($AccountResources -and $PauseBetweenPhases) { $Pause.Toggle() }
        $expected = if ($AccountResources) { 'Materials' } else { 'Search' }
        if ($AutoMode -eq 'Transition') {
            [NikkeCollector.Desktop]::Foreground = 0
            $page = Wait-NikkePage ([IntPtr]1) $expected $Cancellation -TimeoutSeconds 0.4
        } else {
            $page = [pscustomobject]@{ Page = $expected; Frame = [NikkeCollector.Desktop]::Capture([IntPtr]1) }
            if ($AutoMode -eq 'BeforeInput') { [NikkeCollector.Desktop]::Foreground = 0 }
            if ($AutoMode -eq 'NativeRace') { [NikkeCollector.Desktop]::LoseOnInput = 1 }
        }
        try {
            Invoke-NikkeInput $page $Cancellation { param($Frame) [NikkeCollector.Desktop]::RecordInput($Frame) }
        }
        finally { $page.Frame.Dispose() }
        [pscustomobject]@{ Completed = $true }
    }
    Invoke-NikkeCaptureSession $collector $Names -Resources:$Resources -Pause $Pause -Cancellation $Cancellation
}

function Wait-TestCondition {
    param([scriptblock]$Condition, [string]$Message)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Condition)) {
        if ($timer.Elapsed.TotalSeconds -ge 10) { throw $Message }
        Start-Sleep -Milliseconds 20
    }
}

foreach ($test in @(
    @{ Characters = $true; Resources = $false; End = 'Continue' },
    @{ Characters = $false; Resources = $true; End = 'Continue' },
    @{ Characters = $true; Resources = $true; End = 'Continue' },
    @{ Characters = $false; Resources = $true; End = 'StopKey' },
    @{ Characters = $true; Resources = $false; End = 'Cancellation' },
    @{ Characters = $true; Resources = $false; End = 'Continue'; Auto = 'BeforeInput' },
    @{ Characters = $false; Resources = $true; End = 'Continue'; Auto = 'Transition' },
    @{ Characters = $true; Resources = $false; End = 'Continue'; Auto = 'NativeRace' },
    @{ Characters = $false; Resources = $true; End = 'StopKey'; Auto = 'NativeRace' },
    @{ Characters = $true; Resources = $false; End = 'Cancellation'; Auto = 'BeforeInput' }
)) {
    [NikkeCollector.Desktop]::Foreground = 1
    [NikkeCollector.Desktop]::View = 0
    [NikkeCollector.Desktop]::Inputs = 0
    [NikkeCollector.Desktop]::LoseOnInput = 0
    [NikkeCollector.Desktop]::StopKey = $false
    $names = [string[]]@(if ($test.Characters) { '伊芙' })
    $betweenPhases = $test.Characters -and $test.Resources
    $pause = [NikkeCollector.CapturePause]::new()
    $clock = $pause.StartClock()
    if (-not $test.Auto) {
        $pause.Toggle()
        $pause.Toggle()
        if ($pause.State -ne 'PauseRequested') { throw '到达安全位置前的重复操作取消了暂停。' }
    }
    $cancel = [Threading.CancellationTokenSource]::new()
    $worker = [PowerShell]::Create()
    try {
        $pending = $worker.AddScript($runCapture.ToString()).AddArgument($project).AddArgument($pause).AddArgument(
            $cancel.Token).AddArgument($names).AddArgument($test.Resources).AddArgument($betweenPhases).AddArgument(
            [string]$test.Auto).BeginInvoke()
        Wait-TestCondition { $pause.State -eq 'Paused' -or $pending.IsCompleted } '采集未进入已暂停状态。'
        if ($pending.IsCompleted) { [void]$worker.EndInvoke($pending); throw '采集在暂停前提前退出。' }
        $before = $clock.Elapsed
        Start-Sleep -Milliseconds 120
        if ($clock.Elapsed -ne $before -or [NikkeCollector.Desktop]::Inputs) {
            throw '暂停期间计入了超时或向游戏发出了操作。'
        }
        if ($test.Auto) {
            if ($pause.ForegroundLossProcess -cne 'Browser' -or $pause.Window -ne [IntPtr]1) {
                throw '自动暂停丢失了原窗口或失焦原因。'
            }
            if ($test.End -eq 'Continue') {
                [NikkeCollector.Desktop]::Foreground = 1
                Start-Sleep -Milliseconds 450
                if ($pause.State -ne 'Paused' -or [NikkeCollector.Desktop]::Inputs -or $clock.Elapsed -ne $before) {
                    throw '窗口回到前台后自动继续了采集，或页面等待已超时。'
                }
            }
        }
        if ($test.End -eq 'StopKey') { [NikkeCollector.Desktop]::StopKey = $true }
        elseif ($test.End -eq 'Cancellation') { $cancel.Cancel() }
        else {
            [NikkeCollector.Desktop]::Foreground = 2
            $pause.Toggle()
            Wait-TestCondition { $pause.State -eq 'RestoreRequired' } '切换了前台窗口，仍未提示恢复。'
            [NikkeCollector.Desktop]::Foreground = 1
            [NikkeCollector.Desktop]::View = 1
            $pause.Toggle()
            Wait-TestCondition { $pause.State -eq 'RestoreRequired' } '同页内容变化后仍然尝试继续采集。'
            if ([NikkeCollector.Desktop]::Inputs -or $clock.Elapsed -ne $before) {
                throw '未恢复原画面时发出了操作或启动了计时。'
            }
            [NikkeCollector.Desktop]::View = 0
            $pause.Toggle()
            if ($betweenPhases) {
                Wait-TestCondition { $pause.State -eq 'Paused' -and [NikkeCollector.Desktop]::Inputs -eq 1 } '双选任务无法在切到资源后再次暂停。'
                $pause.Toggle()
            }
        }
        Wait-TestCondition { $pending.IsCompleted } '继续或停止后未结束模拟采集。'
        $result = $worker.EndInvoke($pending)
        if ($worker.Streams.Error.Count -or $result.Count -ne 1) { throw '模拟采集未返回一份结果。' }
        if ($test.End -eq 'Continue') {
            $expected = [int]$test.Characters + [int]$test.Resources
            if ($result[0].Issues.Count -or $result[0].Stopped -or
                [bool]$result[0].Characters -ne $test.Characters -or [bool]$result[0].Resources -ne $test.Resources -or
                [NikkeCollector.Desktop]::Inputs -ne $expected -or $clock.Elapsed -le $before) {
                throw "继续后结果不符。操作 $([NikkeCollector.Desktop]::Inputs)/$expected，暂停状态 $($pause.State)，反馈 $($result[0].Issues -join ' / ')。"
            }
            if ($pause.ForegroundLossProcess) { throw '恢复后仍显示上一次失焦原因。' }
        }
        elseif (-not $result[0].Stopped -or [NikkeCollector.Desktop]::Inputs) {
            throw '暂停期间停止后仍操作了游戏。'
        }
        elseif ($test.End -eq 'StopKey' -and ($result[0].Stop.Source -cne 'F8' -or -not $result[0].Stop.Time)) {
            throw '暂停时按 F8 应保留停止来源和触发时间。'
        }
    }
    finally {
        $cancel.Cancel()
        $worker.Dispose()
        $cancel.Dispose()
    }
}
'暂停回归通过，覆盖三种采集组合、点击前和切页时失焦、原生输入前失焦、恢复画面校验、计时、F8 和停止按钮。'
