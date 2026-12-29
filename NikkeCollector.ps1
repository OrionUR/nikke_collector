[CmdletBinding()]
param([string]$ProgramDirectory = $PSScriptRoot)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,System.Windows.Forms
try {
    . (Join-Path $PSScriptRoot 'src\Initialize.ps1') -RequireAdministrator
    . (Join-Path $PSScriptRoot 'src\CatalogPicker.ps1')
    . (Join-Path $PSScriptRoot 'src\DataCode.ps1')
    . (Join-Path $PSScriptRoot 'src\CaptureResults.ps1')
    . (Join-Path $PSScriptRoot 'src\CaptureDiagnostics.ps1')
    $updatesScript = Join-Path $PSScriptRoot 'src\CollectorUpdates.ps1'
    . $updatesScript
    Initialize-NikkeCatalogArtwork
    $dialog = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeCollector.xaml')
    $updatePanel = New-NikkeUpdatePanel (Join-Path $PSScriptRoot 'src')
    $dialog.FindName('UpdateOverlay').Child = $updatePanel.View
    $logView = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeCaptureLog.xaml')
    $dialog.FindName('CaptureLogHost').Content = $logView
    $notice = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeCaptureNotice.xaml')
    $bundle = Join-Path $PSScriptRoot 'src\roster-bundle.json'
    if (-not [IO.File]::Exists($bundle)) { $bundle = Join-Path $PSScriptRoot 'src\roster-cn.json' }
    $catalog = Read-NikkeCatalogData $bundle
    $script:catalogRows = @(ConvertTo-NikkeCatalogRows $catalog)
    $dictionary = Read-NikkeDataDictionary $catalog
    $resourceDictionary = Read-NikkeResourceDictionary
    $version = [version](Get-Item -LiteralPath (Join-Path $ProgramDirectory 'NikkeCollector.exe')).VersionInfo.ProductVersion
}
catch {
    [void][Windows.MessageBox]::Show($_.Exception.GetBaseException().Message, 'NIKKE 采集器')
    return
}

$ui = @{}
foreach ($control in @('StartButton','PauseButton','StopButton','CollectCharacters','CollectResources','UpdateButton','CountText','StatusText','Progress',
    'VersionText','CatalogSource','SelectedCount','EmptySelection','RosterScroll','ConfirmedPortraits','PortraitHint',
    'CodeLine','CodeBox','CopyCodeButton','ModalShade','MainViewport','MainLayout','UpdateOverlay')) {
    $ui[$control] = $dialog.FindName($control)
}
$log = @{}
foreach ($control in @('CaptureTabs','ActivityTab','ResultTab','Activity','ResultScroll','ResultKinds','ViewCharacters',
    'ViewResources','RoleResults','ResultRoles',
    'RoleResultNote','RoleTables','RoleChangeOverview','RoleChangeTable','RoleSummaryTable','RoleGearTable','ResourceResults','SynchronizerResult',
    'ResourceSummaryTable','ResourceBoxTable','SaveDiagnostics')) {
    $log[$control] = $logView.FindName($control)
}
$log.ResultRoles.DisplayMemberPath = 'Label'
$noticeTitle = $notice.FindName('NoticeTitle')
$noticeProgress = $notice.FindName('NoticeProgress')
$noticePauseKey = $notice.FindName('NoticePauseKey')
$noticePauseText = $notice.FindName('NoticePauseText')
$noticeDetail = $notice.FindName('NoticeDetail')
$script:noticeHandle = [IntPtr]::Zero
$notice.Add_SourceInitialized({
    $script:noticeHandle = [Windows.Interop.WindowInteropHelper]::new($notice).Handle
    [NikkeCollector.Desktop]::ConfigureCaptureNotice($script:noticeHandle)
})
$script:capturePending = $null
$script:capturePause = $null
$script:captureHotkey = $false
$script:dialogHandle = [IntPtr]::Zero
$dialog.Add_SourceInitialized({
    $script:dialogHandle = [Windows.Interop.WindowInteropHelper]::new($dialog).Handle
    $source = [Windows.Interop.HwndSource]::FromHwnd($script:dialogHandle)
    $source.AddHook([Windows.Interop.HwndSourceHook]{
        param($window, $message, $wParam, $lParam, [ref]$handled)
        if ($message -in 0x0312,0x0021 -and $script:capturePending -and -not $script:capturePending.IsCompleted) {
            $foreground = [NikkeCollector.Desktop]::ForegroundGame()
            $original = $script:capturePause.Window
            if ($foreground -eq [IntPtr]::Zero -or ($original -ne [IntPtr]::Zero -and $foreground -ne $original)) {
                return [IntPtr]::Zero
            }
            if ($message -eq 0x0312 -and $wParam.ToInt32() -eq [NikkeCollector.Desktop]::PauseHotkeyId) {
                Switch-NikkeCapturePause
                $handled.Value = $true
            }
            elseif ($message -eq 0x0021) {
                # WM_MOUSEACTIVATE. Deliver the click without taking focus from the game.
                $handled.Value = $true
                return [IntPtr]3
            }
        }
        return [IntPtr]::Zero
    })
})
$script:updatePending = $null
$script:updateOperation = 'Startup'
$script:availableRelease = $null
$script:installerHandoff = $null
$script:allowUpdateExit = $false
$script:activePicker = $null
$script:pickerSize = [Windows.Size]::new(0,0)
$script:confirmedRows = @()
$script:characterCode = ''
$script:resourceCode = ''
$script:diagnosticRun = $null
$script:activityLines = [Collections.Generic.List[string]]::new()
$script:updateLines = [Collections.Generic.List[object]]::new()
$settings = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NikkeCollector'
$selectionPath = Join-Path $settings 'selection.txt'
$captureModePath = Join-Path $settings 'capture-mode.json'
$captureHistoryPath = Join-Path $settings 'capture-history.xml'
$firstUsePath = Join-Path $settings 'first-use-shown.txt'
$engineScript = Join-Path $PSScriptRoot 'Collect-Nikke.ps1'
$sessionScript = Join-Path $PSScriptRoot 'src\CaptureSession.ps1'
$ui.VersionText.Text = "v$version"
$ui.CatalogSource.Text = "收录妮姬 $($script:catalogRows.Count) 名"
$defaultLayoutHeight = $ui.MainLayout.Height
$defaultRosterHeight = $ui.RosterScroll.MaxHeight
# 常规窗口显示三行头像，行高包含垂直间距。
$portraitRowHeight = $defaultRosterHeight / 3

function Update-NikkeMainLayout {
    param([Windows.WindowState]$State)

    $height = $defaultLayoutHeight
    if ($State -eq 'Maximized' -and $ui.MainViewport.ActualWidth -gt 0) {
        $height = [Math]::Max($height, $ui.MainLayout.Width * $ui.MainViewport.ActualHeight / $ui.MainViewport.ActualWidth)
    }
    $extraRows = [Math]::Floor(0.75 * ($height - $defaultLayoutHeight) / $portraitRowHeight)
    $ui.MainLayout.Height = $height
    $ui.RosterScroll.MaxHeight = $defaultRosterHeight + $extraRows * $portraitRowHeight
}

$ui.MainViewport.Add_SizeChanged({ Update-NikkeMainLayout $dialog.WindowState })
$dialog.Add_StateChanged({ Update-NikkeMainLayout $dialog.WindowState })

function Request-NikkeActivityScroll {
    if ($log.CaptureTabs.SelectedItem -ne $log.ActivityTab -or $script:activityScrollPending) { return }
    $script:activityScrollPending = $true
    [void]$dialog.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action]{
        $script:activityScrollPending = $false
        if ($log.CaptureTabs.SelectedItem -eq $log.ActivityTab) {
            [void]$log.Activity.ApplyTemplate()
            $scroll = $log.Activity.Template.FindName('ActivityScroll', $log.Activity)
            if ($scroll) { $scroll.ScrollToEnd() }
        }
    })
}

function Add-NikkeActivity {
    param([string]$Message, [switch]$Update)
    $row = [pscustomobject]@{ Text = $Message; IsDownload = $false }
    if ($Update) { $script:updateLines.Add($row) }
    elseif ($script:captureLogActive) {
        $script:activityLines.Add(('{0:HH:mm:ss.fff} {1}' -f [DateTimeOffset]::Now,$Message))
    }
    [void]$log.Activity.Items.Add($row)
    Request-NikkeActivityScroll
}

function Show-NikkeFirstUse {
    if ([IO.File]::Exists($firstUsePath)) { return }
    foreach ($line in @(
        '使用方法'
        '1. 登录 NIKKE，让游戏停在大厅。'
        '2. 采集妮姬时，先点「点击选择妮姬」选人。勾选需要的采集项，再点「开始采集」。'
        '3. 采集完成后，点击「复制数据码」，把数据码发给 QQ 机器人。'
        '4. 重采时，已成功采集的妮姬默认跳过。取消对应勾选后可重新采集。'
        '5. 点击「暂停」或「继续」控制本轮任务。游戏在前台时，按 F7 暂停或继续，按 F8 停止。'
    )) { Add-NikkeActivity $line }
    try {
        [void][IO.Directory]::CreateDirectory($settings)
        [IO.File]::WriteAllText($firstUsePath,$version.ToString())
    }
    catch { Add-NikkeActivity "无法记录首次启动状态。$($_.Exception.GetBaseException().Message)" }
}

function Show-NikkeDownloadStatus {
    param($Row)
    if ($script:downloadRow) {
        $log.Activity.Items[$log.Activity.Items.IndexOf($script:downloadRow)] = $Row
        $script:updateLines[$script:updateLines.IndexOf($script:downloadRow)] = $Row
    } else {
        $script:updateLines.Add($Row)
        [void]$log.Activity.Items.Add($Row)
    }
    $script:downloadRow = $Row
    Request-NikkeActivityScroll
}

function Show-NikkeInstalledUpdate {
    $previous = $null
    $from = $env:NIKKE_COLLECTOR_UPDATED_FROM
    $to = $env:NIKKE_COLLECTOR_UPDATED_TO
    $env:NIKKE_COLLECTOR_UPDATED_FROM = $null
    $env:NIKKE_COLLECTOR_UPDATED_TO = $null
    if ($to -cne $version.ToString()) { return }
    if (-not [version]::TryParse($from, [ref]$previous) -or $previous -ge $version) {
        Add-NikkeActivity "已更新到 v$version" -Update
        return
    }
    Add-NikkeActivity "已从 v$previous 更新到 v$version" -Update
}

function Clear-NikkeDiagnostics {
    try { Remove-NikkeDiagnosticRun $script:diagnosticRun }
    catch { Add-NikkeActivity $_.Exception.GetBaseException().Message }
    finally { $script:diagnosticRun = $null }
}

function Update-NikkeCaptureNotice {
    if ($script:noticeUnavailable) { return }
    try {
        $game = $script:capturePause.Window
        $foreground = [NikkeCollector.Desktop]::ForegroundGame()
        if ($game -eq [IntPtr]::Zero) { $game = $foreground }
        $keepVisible = [bool]$script:capturePause.ForegroundLossProcess
        if ($game -eq [IntPtr]::Zero -or (-not $keepVisible -and $foreground -ne $game)) {
            if ($notice.IsVisible) { $notice.Hide() }
            return
        }
        if (-not $notice.IsVisible) { $notice.Show() }
        if (-not [NikkeCollector.Desktop]::PlaceCaptureNotice($script:noticeHandle,$game,$keepVisible)) { $notice.Hide() }
    }
    catch {
        $script:noticeUnavailable = $true
        if ($notice.IsVisible) { $notice.Hide() }
        Add-NikkeActivity "采集提醒显示失败。$($_.Exception.GetBaseException().Message)"
    }
}

function Update-NikkeRoster {
    $script:confirmedRows = @($script:catalogRows.Where({ $_.Selected }))
    $count = $script:confirmedRows.Count
    $ui.SelectedCount.Text = "已选 $count 名"
    $ui.ConfirmedPortraits.ItemsSource = @(foreach ($row in $script:confirmedRows) { New-NikkeCatalogCard $row })
    $ui.PortraitHint.Visibility = if ($count) { 'Visible' } else { 'Collapsed' }
    $ui.EmptySelection.Visibility = if ($count) { 'Collapsed' } else { 'Visible' }
    $ui.RosterScroll.Visibility = if ($count) { 'Visible' } else { 'Collapsed' }
}

function Update-NikkeControls {
    $running = $null -ne $script:capturePending
    $available = -not $running -and -not $script:updateOperation -and -not $script:availableRelease
    $characters = $ui.CollectCharacters.IsChecked -and $script:confirmedRows.Count -gt 0
    $ui.StartButton.IsEnabled = $available -and ($characters -or $ui.CollectResources.IsChecked)
    $ui.StopButton.IsEnabled = $running -and -not $script:capturePending.IsCompleted -and -not $script:captureCancellation.IsCancellationRequested
    $pauseState = $script:capturePause.State
    $ui.PauseButton.IsEnabled = $ui.StopButton.IsEnabled -and $pauseState -in 'Running','Paused','RestoreRequired'
    $ui.PauseButton.Content = if ($pauseState -in 'Paused','Resuming','RestoreRequired') { '继续' } else { '暂停' }
    $ui.CollectCharacters.IsEnabled = $available
    $ui.CollectResources.IsEnabled = $available
    $ui.ConfirmedPortraits.IsEnabled = $available
    $ui.EmptySelection.IsEnabled = $available
    $ui.UpdateButton.IsEnabled = $available -and $null -eq $script:updatePending
    $ui.CopyCodeButton.IsEnabled = $available -and [bool]$ui.CodeBox.Text
    $ui.CodeLine.Visibility = if ($available -and $ui.CodeBox.Text) { 'Visible' } else { 'Collapsed' }
    $log.SaveDiagnostics.IsEnabled = $available -and $null -ne $script:diagnosticRun
}

function Restore-NikkeCaptureMode {
    if (-not [IO.File]::Exists($captureModePath)) { return }
    $saved = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($captureModePath))
    if ($saved.Characters -is [bool]) { $ui.CollectCharacters.IsChecked = $saved.Characters }
    if ($saved.Resources -is [bool]) { $ui.CollectResources.IsChecked = $saved.Resources }
}

function Save-NikkeCaptureMode {
    $mode = [ordered]@{
        Characters = [bool]$ui.CollectCharacters.IsChecked
        Resources = [bool]$ui.CollectResources.IsChecked
    }
    [void][IO.Directory]::CreateDirectory($settings)
    $temporary = Join-Path $settings ('capture-mode-{0}.tmp' -f [Guid]::NewGuid())
    try {
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $mode -Compress))
        if ([IO.File]::Exists($captureModePath)) { [IO.File]::Replace($temporary, $captureModePath, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $captureModePath) }
    }
    finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Show-NikkeSelectedResult {
    $item = $log.ResultRoles.SelectedItem
    $log.RoleChangeTable.ItemsSource = $item.Changes
    $log.RoleChangeTable.Visibility = if ($item.Changes.Count) { 'Visible' } else { 'Collapsed' }
    if ($item.Record) {
        $tables = Get-NikkeCharacterTables $item.Record $dictionary
        $log.RoleSummaryTable.ItemsSource = @($tables.Summary)
        $log.RoleGearTable.ItemsSource = $tables.Gear
        $log.RoleResultNote.Visibility = 'Collapsed'
        $log.RoleTables.Visibility = 'Visible'
    }
    else {
        $log.RoleTables.Visibility = 'Collapsed'
        $log.RoleSummaryTable.ItemsSource = $null
        $log.RoleGearTable.ItemsSource = $null
        $log.RoleResultNote.Text = if ($item) { $item.Detail } else { '暂无采集结果' }
        $log.RoleResultNote.Visibility = 'Visible'
    }
}

function Update-NikkeCodeDisplay {
    $code = [NikkeCollector.DataCode]::EncodeCapture($script:characterCode,$script:resourceCode)
    if ($ui.CodeBox.Text -cne $code) {
        $ui.CodeBox.Text = $code
        $ui.CopyCodeButton.Content = '复制数据码'
    }
    $ui.CodeBox.Visibility = if ($code) { 'Visible' } else { 'Collapsed' }
    $ui.CopyCodeButton.Visibility = $ui.CodeBox.Visibility
    Update-NikkeControls
}

function Show-NikkeRescanDialog {
    param([hashtable]$Choices)
    try {
        $prompt = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeRescanDialog.xaml')
        $prompt.Owner = $dialog
        $rows = @(foreach ($row in $script:confirmedRows.Where({ $Choices.ContainsKey($_.Name) })) {
            $choice = $row.Copy()
            $choice.Selected = $Choices[$row.Name]
            $choice
        })
        $prompt.FindName('SkipChoices').ItemsSource = @(foreach ($row in $rows) { New-NikkeCatalogCard $row })
        $setAll = {
            param($sender,$eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            $checked = $sender.Name -eq 'CheckAll'
            foreach ($card in $window.FindName('SkipChoices').ItemsSource) { $card.Row.Selected = $checked }
        }
        $prompt.FindName('CheckAll').Add_Click($setAll)
        $prompt.FindName('UncheckAll').Add_Click($setAll)
        $prompt.FindName('ContinueCapture').Add_Click({
            param($sender,$eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            $window.DialogResult = $true
        })
        $ui.ModalShade.Visibility = 'Visible'
        if ($prompt.ShowDialog()) {
            return [pscustomobject]@{ Skipped = [string[]]@($rows | Where-Object Selected | ForEach-Object Name) }
        }
    }
    catch { Add-NikkeActivity "无法打开重采窗口。$($_.Exception.GetBaseException().Message)" }
    finally { $ui.ModalShade.Visibility = 'Collapsed' }
}

function Select-NikkeResultKind {
    param([switch]$Resources)
    $log.RoleResults.Visibility = if ($Resources) { 'Collapsed' } else { 'Visible' }
    $log.ResourceResults.Visibility = if ($Resources) { 'Visible' } else { 'Collapsed' }
    $log.ResultScroll.ScrollToTop()
}

function Show-NikkeCharacters {
    param($Session)
    $Result = $Session.Characters
    $found = @{}
    $missed = @{}
    $changes = @{}
    foreach ($record in $Result.characters) { $found[$record.name] = $record }
    foreach ($skip in $Result.skipped) { $missed[$skip.name] = $skip.detail }
    try {
        $failedNames = @($Result.skipped | ForEach-Object { $_.name })
        $encoded = New-NikkeCharacterCode $captureHistoryPath $Result.characters $dictionary -FailedNames $failedNames
        foreach ($issue in $encoded.Issues) { Add-NikkeActivity $issue }
        $script:characterCode = $encoded.Code
        # 历史记录读写失败不影响本轮已成功编码的角色。
        $missing = $Result.characters.Count - $encoded.RecordCount
        if ($missing -gt 0) { $Session.Issues += "$missing 名已读取的妮姬未能写入数据码。" }
        if ($encoded.Code) { Add-NikkeActivity "本轮数据码包含 $($encoded.RecordCount) 名妮姬。" }
        foreach ($name in $encoded.ChangedRecords.Keys) {
            try { $changes[$name] = @(Get-NikkeCharacterChanges $encoded.ChangedRecords[$name] $dictionary) }
            catch { Add-NikkeActivity "无法显示 $name 的变化。$($_.Exception.GetBaseException().Message)" }
        }
    }
    catch {
        $Session.Issues += "妮姬数据码生成失败。$($_.Exception.GetBaseException().Message)"
    }

    $roles = @(foreach ($name in $Result.requested) {
        [pscustomobject]@{
            Name = $name
            Label = if ($changes[$name].Count) { "$name（$($changes[$name].Count) 项变化）" }
                elseif ($found.ContainsKey($name)) { $name }
                elseif ($missed.ContainsKey($name)) { "$name（已跳过）" }
                else { "$name（未采集）" }
            Record = $found[$name]
            Changes = $changes[$name]
            Detail = if ($missed.ContainsKey($name)) { $missed[$name] } elseif (-not $found.ContainsKey($name)) { $Result.captureError }
        }
    })
    $changedRoles = @($roles.Where({ $_.Changes.Count }))
    $log.RoleChangeOverview.Text = if ($changedRoles.Count) { "有变化的妮姬（$($changedRoles.Count) 名） $($changedRoles.Name -join '、')" } else { '' }
    $log.RoleChangeOverview.Visibility = if ($changedRoles.Count) { 'Visible' } else { 'Collapsed' }
    $log.ResultRoles.ItemsSource = $roles
    if ($changedRoles.Count) { $log.ResultRoles.SelectedItem = $changedRoles[0] }
    else { $log.ResultRoles.SelectedIndex = 0 }
}

function Show-NikkeResources {
    param($Session)
    $Result = $Session.Resources
    $tables = Get-NikkeResourceTables $Result $resourceDictionary
    $log.SynchronizerResult.Text = "同步器 $($Result.synchronizerLevel)"
    $log.ResourceSummaryTable.ItemsSource = $tables.Summary
    $log.ResourceBoxTable.ItemsSource = $tables.Boxes
    try {
        $script:resourceCode = New-NikkeResourceCode $Result $resourceDictionary
    }
    catch {
        $Session.Issues += "资源数据码生成失败。$($_.Exception.GetBaseException().Message)"
    }
}

function Open-NikkeRosterPicker {
    if ($script:activePicker -or $script:capturePending -or $script:updateOperation -or $script:availableRelease) { return }
    $view = New-NikkePickerView $dialog $script:pickerSize
    $script:activePicker = $view
    try {
        Set-NikkePickerRows $script:catalogRows
        if ($view.Window.ShowDialog()) {
            $selection = Get-NikkeSelectionKeys $view.Rows
            Save-NikkeSelection $selectionPath $selection
            Set-NikkeCatalogSelection $script:catalogRows $selection
            Update-NikkeRoster
        }
    }
    catch { Add-NikkeActivity $_.Exception.GetBaseException().Message }
    finally {
        foreach ($row in $view.Rows) { $row.remove_PropertyChanged($view.SelectionChanged) }
        $script:activePicker = $null
        Update-NikkeControls
    }
}
$ui.ConfirmedPortraits.AddHandler(
    [Windows.Controls.Primitives.ButtonBase]::ClickEvent,
    [Windows.RoutedEventHandler]{ Open-NikkeRosterPicker }
)
$ui.EmptySelection.Add_Click({ Open-NikkeRosterPicker })
try { Restore-NikkeCaptureMode }
catch { Add-NikkeActivity "无法读取采集选项。$($_.Exception.GetBaseException().Message)" }
$captureModeChanged = {
    Update-NikkeControls
    try { Save-NikkeCaptureMode }
    catch { Add-NikkeActivity "无法保存采集选项。$($_.Exception.GetBaseException().Message)" }
}
foreach ($mode in $ui.CollectCharacters,$ui.CollectResources) {
    $mode.Add_Checked($captureModeChanged)
    $mode.Add_Unchecked($captureModeChanged)
}
$log.ViewCharacters.Add_Checked({ Select-NikkeResultKind })
$log.ViewResources.Add_Checked({ Select-NikkeResultKind -Resources })
$log.ResourceResults.Add_PreviewMouseWheel({
    param($sender,$eventArgs)
    if ($log.ResultScroll.ScrollableHeight -le 0) { return }
    # Hand the wheel to the result page before the table's internal viewer consumes it.
    $eventArgs.Handled = $true
    $wheel = [Windows.Input.MouseWheelEventArgs]::new($eventArgs.MouseDevice,$eventArgs.Timestamp,$eventArgs.Delta)
    $wheel.RoutedEvent = [Windows.Input.Mouse]::MouseWheelEvent
    $log.ResultScroll.RaiseEvent($wheel)
})
$log.ResultRoles.Add_SelectionChanged({ Show-NikkeSelectedResult })
$log.CaptureTabs.Add_SelectionChanged({
    param($sender, $eventArgs)
    if ($eventArgs.Source -eq $sender) { Request-NikkeActivityScroll }
})
function Save-NikkeCaptureDiagnostic {
    param($Owner = $dialog, [switch]$PassThru)
    if ($script:capturePending -or -not $script:diagnosticRun) { return }
    $save = [Microsoft.Win32.SaveFileDialog]::new()
    $save.Filter = 'ZIP (*.zip)|*.zip'
    $save.DefaultExt = '.zip'
    $save.FileName = ('NIKKE-diagnostic-{0:yyyyMMdd-HHmmss}.zip' -f [DateTime]::Now)
    if (-not $save.ShowDialog($Owner)) { return }
    try {
        Save-NikkeDiagnosticArchive -Run $script:diagnosticRun -Destination $save.FileName -Messages $script:activityLines.ToArray()
        Add-NikkeActivity "已生成诊断包 $([IO.Path]::GetFileName($save.FileName))"
        if ($PassThru) { return [IO.Path]::GetFileName($save.FileName) }
    }
    catch {
        Add-NikkeActivity "生成诊断包失败。$($_.Exception.GetBaseException().Message)"
        if ($PassThru) { $Owner.FindName('CorrectionHint').Text = '诊断包保存失败，请重新选择保存位置。数据码可正常使用。' }
    }
}

function Initialize-NikkeOutpostCorrection {
    param($Window, $Correction)
    $Window.FindName('CorrectionSummary').Text = "前哨基地有 $($Correction.items.Count) 项产出识别异常。已结合基地等级和原始画面完成校正，数据码可正常使用。"
    $Window.FindName('CorrectionItems').ItemsSource = @(
        [pscustomobject]@{ Name='防御等级'; Value="$($Correction.level) 级"; Unit=''; Divider='0' }
        foreach ($item in $Correction.items) {
            [pscustomobject]@{ Name=$item.name; Value=[string]$item.value; Unit=" /$($item.unit)"; Divider='1,0,0,0' }
        }
    )
    $saveButton = $Window.FindName('SaveCorrection')
    if (-not $script:diagnosticRun) {
        $Window.FindName('CorrectionHint').Text = '本轮未能记录诊断信息，数据码可正常使用。'
        $saveButton.IsEnabled = $false
    }
    $saveButton.Add_Click({
        param($sender,$eventArgs)
        $owner = [Windows.Window]::GetWindow($sender)
        $fileName = Save-NikkeCaptureDiagnostic -Owner $owner -PassThru
        if (-not $fileName) { return }
        $owner.FindName('SavedFile').Text = $fileName
        $owner.FindName('CorrectionPanel').Visibility = 'Collapsed'
        $owner.FindName('SavedPanel').Visibility = 'Visible'
        [void]$owner.FindName('FinishCorrection').Focus()
    })
}

function Show-NikkeOutpostCorrection {
    param($Correction)
    try {
        $prompt = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeOutpostCorrection.xaml')
        $prompt.Owner = $dialog
        Initialize-NikkeOutpostCorrection $prompt $Correction
        $ui.ModalShade.Visibility = 'Visible'
        [void]$prompt.ShowDialog()
    }
    catch { Add-NikkeActivity "无法显示基地产出校正明细。$($_.Exception.GetBaseException().Message)" }
    finally { $ui.ModalShade.Visibility = 'Collapsed' }
}

function Show-NikkeCaptureFailure {
    param([string]$Summary)
    try {
        $prompt = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeCaptureFailureDialog.xaml')
        $prompt.Owner = $dialog
        $prompt.FindName('FailureSummary').Text = $Summary
        $saveButton = $prompt.FindName('SaveFailureDiagnostics')
        $saveButton.IsEnabled = $null -ne $script:diagnosticRun
        $saveButton.Add_Click({
            param($sender,$eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            $window.DialogResult = $true
        })
        $ui.ModalShade.Visibility = 'Visible'
        $save = $prompt.ShowDialog()
    }
    catch { Add-NikkeActivity "无法显示识别失败提醒。$($_.Exception.GetBaseException().Message)" }
    finally { $ui.ModalShade.Visibility = 'Collapsed' }
    if ($save) { Save-NikkeCaptureDiagnostic }
}

$log.SaveDiagnostics.Add_Click({ Save-NikkeCaptureDiagnostic })
Show-NikkeSelectedResult
$ui.CopyCodeButton.Add_Click({
    $code = $ui.CodeBox.Text
    if (-not $code) { return }
    try {
        $data = [Windows.Forms.DataObject]::new()
        $data.SetText($code,[Windows.Forms.TextDataFormat]::UnicodeText)
        [Windows.Forms.Clipboard]::SetDataObject($data,$true,15,80)
        $ui.CopyCodeButton.Content = '已复制'
    }
    catch {
        Add-NikkeActivity "复制数据码失败。$($_.Exception.GetBaseException().Message)"
        return
    }
})
try { Set-NikkeCatalogSelection $script:catalogRows (Read-NikkeSavedSelection $selectionPath) }
catch { Add-NikkeActivity '本地已选名单无法读取。' }
Update-NikkeRoster
Update-NikkeControls

function Start-NikkeCapture {
    if ($script:capturePending -or $script:updateOperation -or $script:availableRelease) { return }
    $names = [string[]]@(if ($ui.CollectCharacters.IsChecked) { $script:confirmedRows.Name })
    $resources = [bool]$ui.CollectResources.IsChecked
    $skipped = @()
    $historyError = ''
    if ($names.Count) {
        $choices = try { Get-NikkeCaptureChoices $names $dictionary (Read-NikkeCaptureHistory $captureHistoryPath) }
            catch { $historyError = "无法读取本地采集记录。$($_.Exception.GetBaseException().Message)" }
        if ($choices.Count) {
            $selection = Show-NikkeRescanDialog $choices
            if (-not $selection) { return }
            $skipped = $selection.Skipped
            $names = [string[]]@($names.Where({ $_ -notin $skipped }))
        }
    }
    if (-not $resources -and -not $names.Count -and -not $skipped.Count) { return }
    $log.Activity.Items.Clear()
    foreach ($row in $script:updateLines) { [void]$log.Activity.Items.Add($row) }
    $script:activityLines.Clear()
    $script:captureLogActive = $true
    Clear-NikkeDiagnostics
    if ($historyError) { Add-NikkeActivity $historyError }
    try { $script:diagnosticRun = New-NikkeDiagnosticRun $version $names.Count $resources -Names $names -SkippedNames $skipped }
    catch { Add-NikkeActivity "无法创建诊断目录。$($_.Exception.GetBaseException().Message)" }
    $log.ResultRoles.ItemsSource = $null
    $log.RoleChangeOverview.Text = ''
    $log.RoleChangeOverview.Visibility = 'Collapsed'
    $log.SynchronizerResult.Text = ''
    $log.ResourceSummaryTable.ItemsSource = $null
    $log.ResourceBoxTable.ItemsSource = $null
    $log.ResultKinds.Visibility = 'Collapsed'
    $log.ViewCharacters.IsChecked = $true
    Select-NikkeResultKind
    $log.CaptureTabs.SelectedItem = $log.ActivityTab
    $script:characterCode = ''
    $script:resourceCode = ''
    Update-NikkeCodeDisplay
    $script:rolesRequested = $names.Count
    $script:rolesProcessed = 0
    $script:resourcesRequested = $resources
    $ui.CountText.Text = if ($names.Count) { "已处理 0 / $($names.Count) 名" } else { '' }
    if (-not $resources -and -not $names.Count) {
        $ui.Progress.Visibility = 'Collapsed'
        $ui.StatusText.Text = "本轮已跳过全部 $($skipped.Count) 名妮姬"
        Add-NikkeActivity $ui.StatusText.Text
        Set-NikkeDiagnosticOutcome $script:diagnosticRun $null $ui.StatusText.Text ''
        $script:captureLogActive = $false
        return
    }
    if ($skipped.Count) { Add-NikkeActivity "本轮按选择跳过 $($skipped.Count) 名妮姬。" }
    $ui.Progress.Maximum = [Math]::Max(1,$names.Count)
    $ui.Progress.Value = 0
    $ui.Progress.IsIndeterminate = -not $names.Count
    $ui.Progress.Visibility = 'Visible'
    $ui.StatusText.Text = '正在启动采集'
    Add-NikkeActivity $ui.StatusText.Text
    $script:captureMessage = $ui.StatusText.Text
    $script:captureStep = $script:captureMessage
    $script:capturePhase = '启动采集'
    $script:captureStopRequest = $null
    $script:noticePhase = $script:captureMessage
    $script:shownPauseState = $null
    $noticeTitle.Text = $script:noticePhase
    $noticeProgress.Visibility = 'Collapsed'
    $noticeDetail.Visibility = 'Collapsed'
    $script:noticeUnavailable = $false
    $script:messageIndex = 0
    $script:captureCancellation = [Threading.CancellationTokenSource]::new()
    $script:capturePause = [NikkeCollector.CapturePause]::new()
    $script:captureWorker = [PowerShell]::Create()
    [void]$script:captureWorker.AddScript({
        param($SessionScript,$Collector,$Cancellation,[string[]]$Names,[bool]$Resources,[string]$DiagnosticDirectory,$Pause)
        $ErrorActionPreference = 'Stop'
        . $SessionScript
        Invoke-NikkeCaptureSession -Collector $Collector -Names $Names -Resources:$Resources -Cancellation $Cancellation `
            -DiagnosticDirectory $DiagnosticDirectory -Pause $Pause
    }.ToString()).AddArgument($sessionScript).AddArgument($engineScript).AddArgument(
        $script:captureCancellation.Token
    ).AddArgument($names).AddArgument($resources).AddArgument($script:diagnosticRun.Directory).AddArgument($script:capturePause)
    try {
        $script:captureHotkey = [NikkeCollector.Desktop]::RegisterPauseHotkey($script:dialogHandle)
        $noticePauseKey.Visibility = if ($script:captureHotkey) { 'Visible' } else { 'Collapsed' }
        if (-not $script:captureHotkey) { Add-NikkeActivity 'F7 未能注册，可使用「暂停」按钮。' }
        if (-not [NikkeCollector.Desktop]::BringGameToFront()) {
            Add-NikkeActivity '请在 12 秒内把游戏切到前台。'
        }
        $script:capturePending = $script:captureWorker.BeginInvoke()
        Update-NikkeControls
        $captureTimer.Start()
    }
    catch {
        $script:captureCancellation.Cancel()
        $script:captureWorker.Dispose()
        $script:captureCancellation.Dispose()
        $script:capturePending = $null
        Clear-NikkeCapturePause
        $ui.Progress.IsIndeterminate = $false
        $ui.StatusText.Text = $_.Exception.GetBaseException().Message
        Add-NikkeActivity $ui.StatusText.Text
        Set-NikkeDiagnosticOutcome $script:diagnosticRun $null $ui.StatusText.Text ''
        $script:captureLogActive = $false
        Update-NikkeControls
    }
}

function Clear-NikkeCapturePause {
    if ($script:captureHotkey) {
        [NikkeCollector.Desktop]::UnregisterPauseHotkey($script:dialogHandle)
        $script:captureHotkey = $false
    }
    $script:capturePause = $null
}

function Switch-NikkeCapturePause {
    if (-not $ui.PauseButton.IsEnabled) { return }
    if ($script:capturePause.State -in 'Paused','RestoreRequired') {
        $window = $script:capturePause.Window
        if ($window -ne [IntPtr]::Zero -and [NikkeCollector.Desktop]::ForegroundGame() -ne $window) {
            [void][NikkeCollector.Desktop]::BringGameToFront($window)
        }
    }
    $script:capturePause.Toggle()
    Update-NikkeControls
}

function Stop-NikkeCapture {
    param([string]$Source = 'StopButton')
    if (-not $script:capturePending -or $script:capturePending.IsCompleted -or $script:captureCancellation.IsCancellationRequested) { return }
    $script:captureStopRequest = [pscustomobject]@{ Source = $Source; Time = [DateTimeOffset]::Now }
    $script:captureCancellation.Cancel()
    $ui.StatusText.Text = '正在停止采集'
    Add-NikkeActivity $ui.StatusText.Text
    Update-NikkeControls
}

function Add-NikkeCaptureStopDetail {
    param($Stop)
    $line = Format-NikkeCaptureStop $Stop $script:captureStopRequest $script:capturePhase $script:captureStep $script:rolesProcessed $script:rolesRequested
    $script:activityLines.Add($line)
}

$captureTimer = [Windows.Threading.DispatcherTimer]::new()
$captureTimer.Interval = [TimeSpan]::FromMilliseconds(140)
$captureTimer.Add_Tick({
    $completed = $script:capturePending.IsCompleted
    $entries = $script:captureWorker.Streams.Information
    while ($script:messageIndex -lt $entries.Count) {
        $entry = $entries[$script:messageIndex]
        $script:messageIndex++
        $update = $entry.MessageData
        if ('NikkeDiagnostic' -in $entry.Tags) {
            $script:activityLines.Add(('{0:HH:mm:ss.fff} {1}' -f $entry.TimeGenerated,$update))
            continue
        }
        if ('NikkeCaptureStep' -in $entry.Tags) {
            $script:captureStep = [string]$update
            $script:activityLines.Add(('{0:HH:mm:ss.fff} {1}' -f $entry.TimeGenerated,$update))
            continue
        }
        if ($update.Phase) {
            $readingResources = $update.Phase -eq 'Resources'
            $script:capturePhase = if ($readingResources) { '资源采集' } else { '妮姬采集' }
            $script:noticePhase = $update.Message
            $noticeProgress.Visibility = if ($readingResources) { 'Collapsed' } else { 'Visible' }
            $noticeProgress.Text = "$script:rolesProcessed / $script:rolesRequested"
        }
        if ($null -ne $update.Done) {
            $script:rolesProcessed = $update.Done
            $ui.Progress.Value = $update.Done
            $ui.CountText.Text = "已处理 $script:rolesProcessed / $script:rolesRequested 名"
            $noticeProgress.Text = "$script:rolesProcessed / $script:rolesRequested"
        }
        $message = if ($update -is [string]) { $update } else { $update.Message }
        if ($message) {
            $script:captureMessage = $script:captureStep = $message
            Add-NikkeActivity $message
        }
    }
    if (-not $completed) {
        $game = $script:capturePause.Window
        $foreground = [NikkeCollector.Desktop]::ForegroundGame()
        if ($game -ne [IntPtr]::Zero -and $foreground -ne $game -and -not $script:capturePause.ForegroundLossProcess) {
            $script:capturePause.PauseForForeground([NikkeCollector.Desktop]::ForegroundProcessName())
        }
        $pauseState = $script:capturePause.State
        $pauseMessage = switch ([string]$pauseState) {
            'PauseRequested' { '正在暂停采集' }
            { $_ -in 'Paused','RestoreRequired' } { '采集已暂停' }
            'Resuming' { '正在确认游戏画面' }
        }
        $pauseDetail = ''
        if (($pauseState -eq 'Paused' -and $script:capturePause.ForegroundLossProcess) -or $pauseState -eq 'RestoreRequired') {
            $reason = if ($pauseState -eq 'RestoreRequired' -and $foreground -eq $game) { '当前游戏画面未通过恢复校验。' }
                else { 'NIKKE 已失去前台。' }
            $help = if ($script:captureHotkey) { '切回原游戏窗口、恢复原画面后按 F7，或在采集器点击「继续」。' }
                else { '恢复原游戏画面后，在采集器点击「继续」。' }
            $pauseDetail = $reason + [Environment]::NewLine + $help
        }
        if ($pauseState -ne $script:shownPauseState) {
            $script:shownPauseState = $pauseState
            Update-NikkeControls
            if ($pauseState -in 'Paused','RestoreRequired') {
                $activity = if ($pauseDetail) { "$pauseMessage。$reason" } else { $pauseMessage }
                Add-NikkeActivity $activity
            }
        }
        $ui.Progress.IsIndeterminate = $noticeProgress.Visibility -eq 'Collapsed' -and $pauseState -eq 'Running'
        if ($script:captureCancellation.IsCancellationRequested) {
            $pauseMessage = '正在停止采集'
            $pauseDetail = ''
        }
        $ui.StatusText.Text = if ($pauseDetail) { $pauseMessage + [Environment]::NewLine + $pauseDetail }
            elseif ($pauseMessage) { $pauseMessage } else { $script:captureMessage }
        $noticeTitle.Text = if ($pauseMessage) { $pauseMessage } else { $script:noticePhase }
        $noticeDetail.Text = $pauseDetail
        $noticeDetail.Visibility = if ($pauseDetail) { 'Visible' } else { 'Collapsed' }
        $noticePauseText.Text = if ($pauseState -in 'Paused','RestoreRequired') { 'F7 继续' } else { 'F7 暂停' }
        Update-NikkeCaptureNotice
        return
    }
    $failureSummary = ''
    $correction = $null
    $session = $null
    try {
        $output = @($script:captureWorker.EndInvoke($script:capturePending))
        if ($script:captureWorker.Streams.Error.Count) { throw $script:captureWorker.Streams.Error[0] }
        if ($output.Count -ne 1) { throw '本轮采集未返回完整结果。' }
        $session = $output[0]
        Add-NikkeRoleFailureDiagnostics $script:activityLines $session.Characters.skipped
        if ($session.Characters) { Show-NikkeCharacters $session }
        if ($session.Resources) { Show-NikkeResources $session }
        foreach ($issue in $session.Issues) { Add-NikkeActivity $issue }
        Update-NikkeCodeDisplay
        if ($session.Characters -or $session.Resources) {
            $log.ResultKinds.Visibility = if ($session.Characters -and $session.Resources) { 'Visible' } else { 'Collapsed' }
            if ($session.Characters) {
                $log.ViewCharacters.IsChecked = $true
                Select-NikkeResultKind
            } else {
                $log.ViewResources.IsChecked = $true
                Select-NikkeResultKind -Resources
            }
            $log.CaptureTabs.SelectedItem = $log.ResultTab
        }
        if ($session.Stopped) { Add-NikkeCaptureStopDetail $session.Stop }
        $ui.StatusText.Text = if ($session.Stopped) { '已停止本轮采集' }
            elseif ($session.Issues.Count) {
                if ($ui.CodeBox.Text) { '部分采集完成，请查看运行日志' }
                else { '采集失败，请查看运行日志' }
            }
            else { '采集完成' }
        if (-not $session.Stopped -and -not $session.Issues.Count) { $ui.Progress.Value = $ui.Progress.Maximum }
        if ($script:rolesRequested -and $script:resourcesRequested) {
            $resourceProgress = if ($script:resourceCode) { '资源已完成' } else { '资源未完成' }
            $ui.CountText.Text = "妮姬 $script:rolesProcessed / $script:rolesRequested · $resourceProgress"
        }
        Add-NikkeActivity $ui.StatusText.Text
        $failureSummary = Get-NikkeCaptureFailureSummary $session
        if ($session.Resources.outpostCorrection -and $script:resourceCode -and $ui.CodeBox.Text -and -not $session.Stopped) {
            $correction = $session.Resources.outpostCorrection
            Add-NikkeActivity "前哨基地 $($correction.level) 级，已校正$($correction.items.name -join '、')。请将诊断包发给管理员 Orion。"
        }
    }
    catch {
        $cause = $_.Exception.GetBaseException()
        $message = if ($script:captureCancellation.IsCancellationRequested) {
            Add-NikkeCaptureStopDetail ([pscustomobject]@{
                Source = 'CancellationRequest'
                Detail = if ($cause -isnot [OperationCanceledException]) { "$($cause.GetType().FullName) $($cause.Message)" }
            })
            '已停止本轮采集。'
        } else { $cause.Message }
        $ui.StatusText.Text = $message
        Add-NikkeActivity $message
    }
    finally {
        Set-NikkeDiagnosticOutcome $script:diagnosticRun $session $ui.StatusText.Text $ui.CodeBox.Text $script:captureStopRequest
        $captureTimer.Stop()
        $script:captureLogActive = $false
        if ($notice.IsVisible) { $notice.Hide() }
        $script:captureWorker.Dispose()
        $script:captureCancellation.Dispose()
        $script:capturePending = $null
        Clear-NikkeCapturePause
        $ui.Progress.IsIndeterminate = $false
        Update-NikkeControls
        if ($script:closeRequested) {
            try { Save-NikkeClosedDiagnosticArchive $script:diagnosticRun $settings $script:activityLines.ToArray() }
            catch { Add-NikkeActivity "关闭前无法保存诊断。$($_.Exception.GetBaseException().Message)" }
            if (-not $script:updatePending) { $dialog.Close() }
        }
        else {
            if ($dialog.WindowState -eq 'Minimized') { $dialog.WindowState = 'Normal' }
            [void]$dialog.Activate()
        }
    }
    if ($failureSummary -and -not $script:closeRequested -and $dialog.IsVisible) {
        Show-NikkeCaptureFailure $failureSummary
    }
    if ($correction -and -not $script:closeRequested -and $dialog.IsVisible) {
        Show-NikkeOutpostCorrection $correction
    }
})
$ui.StartButton.Add_Click({ Start-NikkeCapture })
$ui.PauseButton.Add_Click({ Switch-NikkeCapturePause })
$ui.StopButton.Add_Click({ Stop-NikkeCapture })

function Stop-NikkeReleaseWorker {
    $updateTimer.Stop()
    if ($script:updateWorker) { $script:updateWorker.Dispose() }
    if ($script:updateCancellation) { $script:updateCancellation.Dispose() }
    $script:updateWorker = $script:updateCancellation = $script:updatePending = $null
}

function Show-NikkeUpdateError {
    param([string]$Message)
    $ui.UpdateButton.ToolTip = $Message
    if ($script:availableRelease) {
        $script:updateOperation = 'Failed'
        Add-NikkeActivity "更新失败。$Message" -Update
        Set-NikkeUpdateFailure $updatePanel $Message
    } else {
        $script:updateOperation = $null
        $ui.UpdateButton.Content = '检查更新'
        Add-NikkeActivity "检查更新失败。$Message" -Update
    }
    Update-NikkeControls
}

function Start-NikkeReleaseTask {
    param([ValidateSet('Check','Install')][string]$Operation,[switch]$Manual)
    if ($script:updatePending -or $script:capturePending -or $script:installerHandoff -or $script:closeRequested) { return }
    if (($Operation -eq 'Install') -ne [bool]$script:availableRelease) { return }
    $script:updateOperation = $Operation
    $script:updateManual = [bool]$Manual
    $script:updateMessageIndex = 0
    $script:downloadRow = $null
    $ui.UpdateButton.ToolTip = $null
    if ($Manual) { $log.CaptureTabs.SelectedItem = $log.ActivityTab }
    if ($Operation -eq 'Check') {
        $ui.UpdateButton.Content = '正在检查'
        Add-NikkeActivity "正在检查更新（当前 v$version）" -Update
    } else {
        $ui.MainViewport.IsEnabled = $false
        $ui.UpdateOverlay.Visibility = 'Visible'
        $dialog.ResizeMode = 'NoResize'
        [Windows.Input.Keyboard]::ClearFocus()
        $updatePanel.Versions.Text = "v$version   →   v$($script:availableRelease.Version)"
        Set-NikkeUpdateProgress $updatePanel '准备下载更新包'
        $ui.StatusText.Text = '等待更新完成'
        $ui.UpdateButton.Content = '正在更新'
        Add-NikkeActivity "正在准备更新到 v$($script:availableRelease.Version)" -Update
    }
    Update-NikkeControls
    try {
        Start-NikkeReleaseWorker $Operation
    } catch {
        Stop-NikkeReleaseWorker
        Show-NikkeUpdateError $_.Exception.GetBaseException().Message
    }
}

function Start-NikkeReleaseWorker {
    param([string]$Operation)
    $script:updateCancellation = [Threading.CancellationTokenSource]::new()
    $script:updateWorker = [PowerShell]::Create()
    [void]$script:updateWorker.AddScript({
        param($UpdateScript,$Operation,$Version,$Release,$Directory,$Cancellation)
        $ErrorActionPreference = 'Stop'
        . $UpdateScript
        if ($Operation -eq 'Install') {
            New-NikkeUpdateStage $Release $Directory $Cancellation {
                param($Message)
                Write-Information -MessageData $Message -InformationAction Continue
            }
            return
        }
        Find-NikkeCollectorRelease $Version $Cancellation {
            param($Message)
            Write-Information -MessageData $Message -InformationAction Continue
        }
    }.ToString()).AddArgument($updatesScript).AddArgument($Operation).AddArgument($version).AddArgument(
        $script:availableRelease
    ).AddArgument($ProgramDirectory).AddArgument($script:updateCancellation.Token)
    $script:updatePending = $script:updateWorker.BeginInvoke()
    $updateTimer.Start()
}

function Invoke-NikkeReleaseInstaller {
    param($Staged)
    $installer = if ('NikkeCollector.PackagedRuntime' -as [type]) {
        [NikkeCollector.PackagedRuntime]::PrepareInstaller($Staged.Payload,$Staged.Stage)
    } else { Join-Path $Staged.Payload 'src\InstallCollectorUpdate.ps1' }
    if (-not [IO.File]::Exists($installer)) { throw '更新包缺少安装入口。' }
    $arguments = @($installer,$Staged.Payload,$Staged.Target) | ForEach-Object { "'" + $_.Replace("'","''") + "'" }
    $eventName = 'Local\NikkeCollector.Update.' + [Guid]::NewGuid().ToString('N')
    $command = "& $($arguments[0]) -Payload $($arguments[1]) -Target $($arguments[2]) -ParentProcess $PID -PreviousVersion '$version' -ReadyEvent '$eventName'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $ready = [Threading.EventWaitHandle]::new($false,'ManualReset',$eventName)
    try {
        $process = Start-Process -FilePath $powershell -ArgumentList @(
            '-NoLogo','-NoProfile','-NonInteractive','-STA','-ExecutionPolicy','RemoteSigned','-EncodedCommand',$encoded
        ) -WindowStyle Hidden -PassThru
        return @{ Process = $process; Ready = $ready; Clock = [Diagnostics.Stopwatch]::StartNew() }
    } catch { $ready.Dispose(); throw }
}

function Complete-NikkeInstallerHandoff {
    $handoff = $script:installerHandoff
    $ready = $handoff.Ready.WaitOne(0)
    $exited = $handoff.Process.HasExited
    if (-not $ready -and -not $exited -and $handoff.Clock.Elapsed.TotalSeconds -lt 30) { return }
    $updateTimer.Stop()
    $handoff.Ready.Dispose()
    $handoff.Process.Dispose()
    $script:installerHandoff = $null
    if ($exited -or -not $ready) {
        Show-NikkeUpdateError '安装器未能启动，请重试。'
        return
    }
    # 安装器已显示进度窗口，才允许旧程序退出、释放文件。
    $script:allowUpdateExit = $true
    $dialog.Close()
}

$updateTimer = [Windows.Threading.DispatcherTimer]::new()
$updateTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$updateTimer.Add_Tick({
    if ($script:installerHandoff) { Complete-NikkeInstallerHandoff; return }
    if (-not $script:updatePending) { return }
    # Record completion before draining so the last progress callbacks are also consumed.
    $completed = $script:updatePending.IsCompleted
    $entries = $script:updateWorker.Streams.Information
    while ($script:updateMessageIndex -lt $entries.Count) {
        $message = $entries[$script:updateMessageIndex].MessageData
        $script:updateMessageIndex++
        if ($message.IsDownload) {
            Show-NikkeDownloadStatus $message
            Set-NikkeUpdateProgress $updatePanel '下载更新包' -Download $message
        } else {
            Add-NikkeActivity $message -Update
            if ($script:availableRelease) { Set-NikkeUpdateProgress $updatePanel $message }
        }
    }
    if (-not $completed) { return }
    $failure = $null
    try {
        $outcome = @($script:updateWorker.EndInvoke($script:updatePending))
        if ($script:updateWorker.Streams.Error.Count) { throw $script:updateWorker.Streams.Error[0] }
    }
    catch { $failure = $_.Exception.GetBaseException().Message }
    finally { Stop-NikkeReleaseWorker }
    if ($script:closeRequested) {
        $script:updateOperation = $null
        if (-not $script:capturePending) { $dialog.Close() }
        return
    }
    if ($failure) { Show-NikkeUpdateError $failure; return }
    if ($script:updateOperation -eq 'Check') {
        $script:availableRelease = $outcome | Select-Object -First 1
        if ($script:availableRelease) {
            Add-NikkeActivity "检测到新版本 v$($script:availableRelease.Version)（当前 v$version）" -Update
            Start-NikkeReleaseTask Install
            return
        }
        $script:updateOperation = $null
        $ui.UpdateButton.Content = if ($script:updateManual) { '已是最新版本' } else { '检查更新' }
        Add-NikkeActivity "v$version 已是最新版本" -Update
        Update-NikkeControls
        return
    }
    try {
        if ($outcome.Count -ne 1 -or -not $outcome[0].Payload) { throw '更新包未能准备完成。' }
        Set-NikkeUpdateProgress $updatePanel '正在启动安装器'
        $script:installerHandoff = Invoke-NikkeReleaseInstaller $outcome[0]
        $script:updateOperation = 'Handoff'
        $updateTimer.Start()
    }
    catch { Show-NikkeUpdateError $_.Exception.GetBaseException().Message }
})
$ui.UpdateButton.Add_Click({ Start-NikkeReleaseTask Check -Manual })
$updatePanel.Retry.Add_Click({
    if ($script:updateOperation -eq 'Failed') { Start-NikkeReleaseTask Install }
})
$updatePanel.Quit.Add_Click({
    if ($script:updateOperation -ne 'Failed') { return }
    $script:allowUpdateExit = $true
    $dialog.Close()
})
$dialog.Add_Closing({
    param($sender,$eventArgs)
    if ($script:availableRelease -and -not $script:allowUpdateExit) {
        $eventArgs.Cancel = $true
        return
    }
    if ($script:capturePending) {
        $eventArgs.Cancel = $true
        $script:closeRequested = $true
        Stop-NikkeCapture -Source WindowClose
    }
    if ($script:updatePending) {
        $eventArgs.Cancel = $true
        $script:closeRequested = $true
        $script:updateCancellation.Cancel()
        $ui.UpdateButton.ToolTip = '正在结束更新任务。'
    }
})
$dialog.Add_Closed({ $notice.Close(); Clear-NikkeDiagnostics })
$dialog.Add_ContentRendered({
    if (-not $script:checkedOnStartup) {
        $script:checkedOnStartup = $true
        $startedEvent = $env:NIKKE_COLLECTOR_STARTED_EVENT
        $env:NIKKE_COLLECTOR_STARTED_EVENT = $null
        if ($startedEvent -cmatch '^Local\\NikkeCollector\.Started\.[0-9a-f]{32}$') {
            try {
                $started = [Threading.EventWaitHandle]::OpenExisting($startedEvent)
                try { [void]$started.Set() } finally { $started.Dispose() }
            }
            catch { Add-NikkeActivity '安装器已结束，当前窗口已就绪。' -Update }
        }
        Show-NikkeFirstUse
        Show-NikkeInstalledUpdate
        Start-NikkeReleaseTask Check
    }
})
[void]$dialog.ShowDialog()
