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
    'CodeLine','CodeBox','CopyCodeButton','OpenAckButton','ModalShade','MainViewport','MainLayout')) {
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
        if ($script:capturePending -and -not $script:capturePending.IsCompleted -and
            [NikkeCollector.Desktop]::ForegroundGame() -ne [IntPtr]::Zero) {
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
$script:updateOperation = $null
$script:availableRelease = $null
$script:activePicker = $null
$script:pickerSize = [Windows.Size]::new(0,0)
$script:confirmedRows = @()
$script:characterCode = ''
$script:resourceCode = ''
$script:pendingReceipt = $null
$script:diagnosticRun = $null
$script:activityLines = [Collections.Generic.List[string]]::new()
$script:updateLines = [Collections.Generic.List[object]]::new()
$settings = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NikkeCollector'
$selectionPath = Join-Path $settings 'selection.txt'
$captureModePath = Join-Path $settings 'capture-mode.json'
$syncStatePath = Join-Path $settings 'data-code-state.xml'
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
    param([string]$Message, [switch]$Update, [switch]$Diagnostic)
    $row = [pscustomobject]@{ Text = $Message; IsDownload = $false }
    if ($Update) { $script:updateLines.Add($row) }
    elseif ($Diagnostic -and $script:captureLogActive) {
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
        '4. 收到妮姬数据的 ACK 码后，在弹窗中粘贴并确认。可点击「填写 ACK」重新打开弹窗。'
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
    try {
        $changelog = [IO.File]::ReadAllText((Join-Path $ProgramDirectory 'CHANGELOG.md'))
        foreach ($change in (Get-NikkeUpdateChanges $changelog $previous $version)) {
            Add-NikkeActivity $change -Update
        }
    }
    catch { Add-NikkeActivity "读取更新记录失败。$($_.Exception.GetBaseException().Message)" -Update }
}

function Clear-NikkeDiagnostics {
    try { Remove-NikkeDiagnosticRun $script:diagnosticRun }
    catch { Add-NikkeActivity $_.Exception.GetBaseException().Message }
    finally { $script:diagnosticRun = $null }
}

function Update-NikkeCaptureNotice {
    if ($script:noticeUnavailable) { return }
    try {
        if ([NikkeCollector.Desktop]::ForegroundGame() -eq [IntPtr]::Zero) {
            if ($notice.IsVisible) { $notice.Hide() }
            return
        }
        if (-not $notice.IsVisible) { $notice.Show() }
        if (-not [NikkeCollector.Desktop]::PlaceCaptureNotice($script:noticeHandle)) { $notice.Hide() }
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
    $available = -not $running -and $script:updateOperation -ne 'Install'
    $characters = $ui.CollectCharacters.IsChecked -and $script:confirmedRows.Count -gt 0
    $needsReceipt = $null -ne $script:pendingReceipt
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
    $ui.OpenAckButton.Visibility = if ($needsReceipt) { 'Visible' } else { 'Collapsed' }
    $ui.OpenAckButton.IsEnabled = $available -and $needsReceipt
    $ui.CodeLine.Visibility = if ($available -and ($ui.CodeBox.Text -or $needsReceipt)) { 'Visible' } else { 'Collapsed' }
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
    $ui.CodeBox.ToolTip = if ($script:characterCode) { '收到 NK1-ACK 后，点击「填写 ACK」或在主界面按 Ctrl+V。' }
    $ui.CodeBox.Visibility = if ($code) { 'Visible' } else { 'Collapsed' }
    $ui.CopyCodeButton.Visibility = $ui.CodeBox.Visibility
    Update-NikkeControls
}

function Apply-NikkeRobotReply {
    param([string]$Reply)
    if ($Reply -clike '数据码基准不一致，当前导入版本为 *') {
        $script:pendingReceipt = Restore-NikkeCodeRevision $syncStatePath $Reply $dictionary.Version
        if (-not $script:characterCode) { $script:resourceCode = '' }
        $script:characterCode = $script:pendingReceipt.Code
        Update-NikkeCodeDisplay
        Add-NikkeActivity '已按 robot 的导入版本重新生成数据码，请复制后发送。'
        return
    }
    $revision = Confirm-NikkeCodeReceipt $syncStatePath $Reply $dictionary.Version
    $script:pendingReceipt = (Read-NikkeCodeState $syncStatePath).Pending
    if ($script:characterCode -or -not $script:resourceCode) {
        $script:characterCode = $script:pendingReceipt.Code
    }
    Update-NikkeCodeDisplay
    Add-NikkeActivity "已确认 robot 录入第 $revision 批。"
}

function Show-NikkeAckDialog {
    param([ValidateSet('Copied','Entry','Pending')][string]$Mode)
    try {
        $prompt = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeAckDialog.xaml')
        $prompt.Owner = $dialog
        if ($Mode -eq 'Pending') {
            $prompt.Title = '上一批数据码尚未确认'
            $prompt.FindName('ReceiptField').Visibility = 'Collapsed'
            $prompt.FindName('Message').Text = @(
                '上一批妮姬数据码尚未填写 ACK 码。'
                '确认后继续采集，新数据码会包含未确认的变化。'
                '取消可返回补填。'
            ) -join [Environment]::NewLine
        }
        else {
            $instruction = if ($Mode -eq 'Copied') { '请把已复制的数据码发给 QQ 机器人。' }
                else { '请将数据码发给 QQ 机器人。' }
            $prompt.FindName('Message').Text = $instruction + [Environment]::NewLine + '收到 ACK 码后，粘贴到下方并确认。'
        }
        $prompt.FindName('Heading').Text = $prompt.Title
        $prompt.Add_ContentRendered({
            param($sender,$eventArgs)
            $focus = if ($sender.FindName('ReceiptField').IsVisible) { 'ReceiptInput' } else { 'CancelAck' }
            [void]$sender.FindName($focus).Focus()
        })
        $prompt.FindName('ConfirmAck').Add_Click({
            param($sender,$eventArgs)
            $window = [Windows.Window]::GetWindow($sender)
            if ($window.FindName('ReceiptField').Visibility -eq 'Visible') {
                $inputBox = $window.FindName('ReceiptInput')
                try { Apply-NikkeRobotReply $inputBox.Text.Trim() }
                catch {
                    $message = $window.FindName('ReceiptError')
                    $message.Text = $_.Exception.GetBaseException().Message
                    $message.Visibility = 'Visible'
                    [void]$inputBox.Focus()
                    return
                }
            }
            $window.DialogResult = $true
        })
        $ui.ModalShade.Visibility = 'Visible'
        return [bool]$prompt.ShowDialog()
    }
    catch {
        Add-NikkeActivity "无法打开回执窗口。$($_.Exception.GetBaseException().Message)"
        return $false
    }
    finally { $ui.ModalShade.Visibility = 'Collapsed' }
}

function Show-NikkeRescanDialog {
    param([string[]]$Names)
    try {
        $prompt = Read-NikkeWindow (Join-Path $PSScriptRoot 'src\NikkeRescanDialog.xaml')
        $prompt.Owner = $dialog
        $rows = @(foreach ($row in $script:confirmedRows.Where({ $_.Name -in $Names })) {
            $choice = $row.Copy()
            $choice.Selected = $true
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
    param($Result)
    $found = @{}
    $missed = @{}
    $changes = @{}
    foreach ($record in $Result.characters) { $found[$record.name] = $record }
    foreach ($skip in $Result.skipped) { $missed[$skip.name] = $skip.detail }
    try {
        $failedNames = @($Result.skipped | Where-Object { $_.reason -in @('read_error','unconfirmed') } | ForEach-Object { $_.name })
        $batch = New-NikkeCodeBatch $syncStatePath $Result.characters $dictionary -FailedNames $failedNames
        foreach ($issue in $batch.Issues) { Add-NikkeActivity $issue }
        $script:pendingReceipt = $batch.Frame
        $script:characterCode = $batch.Frame.Code
        if ($batch.Frame) { Add-NikkeActivity "本轮数据码包含 $($batch.Frame.Records.Count) 名妮姬。" }
        elseif ($found.Count -and -not $batch.Issues.Count) { Add-NikkeActivity '本轮妮姬数据没有变化。' }
        foreach ($name in $batch.ChangedRecords.Keys) {
            try { $changes[$name] = @(Get-NikkeCharacterChanges $batch.ChangedRecords[$name] $dictionary) }
            catch { Add-NikkeActivity "无法显示 $name 的变化。$($_.Exception.GetBaseException().Message)" }
        }
    }
    catch {
        Add-NikkeActivity $_.Exception.GetBaseException().Message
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
    param($Result)
    $tables = Get-NikkeResourceTables $Result $resourceDictionary
    $log.SynchronizerResult.Text = "同步器 $($Result.synchronizerLevel)"
    $log.ResourceSummaryTable.ItemsSource = $tables.Summary
    $log.ResourceBoxTable.ItemsSource = $tables.Boxes
    try {
        $script:resourceCode = New-NikkeResourceCode $Result $resourceDictionary
    }
    catch {
        Add-NikkeActivity $_.Exception.GetBaseException().Message
    }
}

function Open-NikkeRosterPicker {
    if ($script:activePicker -or $script:capturePending -or $script:updateOperation -eq 'Install') { return }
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
$log.SaveDiagnostics.Add_Click({
    if ($script:capturePending -or -not $script:diagnosticRun) { return }
    $save = [Microsoft.Win32.SaveFileDialog]::new()
    $save.Filter = 'ZIP (*.zip)|*.zip'
    $save.DefaultExt = '.zip'
    $save.FileName = ('NIKKE-diagnostic-{0:yyyyMMdd-HHmmss}.zip' -f [DateTime]::Now)
    if (-not $save.ShowDialog($dialog)) { return }
    try {
        Save-NikkeDiagnosticArchive -Run $script:diagnosticRun -Destination $save.FileName -Messages $script:activityLines.ToArray()
        Add-NikkeActivity "已生成诊断包 $([IO.Path]::GetFileName($save.FileName))"
    }
    catch { Add-NikkeActivity "生成诊断包失败。$($_.Exception.GetBaseException().Message)" }
})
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
    if ($script:characterCode -and $script:pendingReceipt) { [void](Show-NikkeAckDialog Copied) }
})
$ui.OpenAckButton.Add_Click({
    if ($ui.OpenAckButton.IsEnabled) { [void](Show-NikkeAckDialog Entry) }
})
$dialog.Add_PreviewKeyDown({
    param($sender,$eventArgs)
    if ($eventArgs.Key -ne 'V' -or -not ([Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control)) { return }
    if ($script:capturePending -or $script:updateOperation -eq 'Install') { return }
    try {
        $reply = [Windows.Forms.Clipboard]::GetText([Windows.Forms.TextDataFormat]::UnicodeText).Trim()
        if ($reply -cnotlike 'NK1-ACK *' -and $reply -cnotlike '数据码基准不一致，当前导入版本为 *') { return }
        $eventArgs.Handled = $true
        Apply-NikkeRobotReply $reply
    }
    catch { Add-NikkeActivity $_.Exception.GetBaseException().Message }
})
try { Set-NikkeCatalogSelection $script:catalogRows (Read-NikkeSavedSelection $selectionPath) }
catch { Add-NikkeActivity '本地已选名单无法读取。' }
try {
    $script:pendingReceipt = Get-NikkePendingCode $syncStatePath $dictionary.Version
    if ($script:pendingReceipt) {
        $script:characterCode = $script:pendingReceipt.Code
        Update-NikkeCodeDisplay
        Add-NikkeActivity '已恢复待确认的妮姬数据码。'
    }
}
catch { Add-NikkeActivity $_.Exception.GetBaseException().Message }
Update-NikkeRoster
Update-NikkeControls

function Start-NikkeCapture {
    if ($script:capturePending -or $script:updateOperation -eq 'Install') { return }
    $names = [string[]]@(if ($ui.CollectCharacters.IsChecked) { $script:confirmedRows.Name })
    $resources = [bool]$ui.CollectResources.IsChecked
    $skipped = @()
    $confirmationError = ''
    if ($names.Count) {
        $eligible = @(try { Get-NikkeConfirmedNames $names $dictionary (Read-NikkeCodeState $syncStatePath) }
            catch { $confirmationError = "无法读取 ACK 确认记录。$($_.Exception.GetBaseException().Message)" })
        if ($eligible.Count) {
            $selection = Show-NikkeRescanDialog $eligible
            if (-not $selection) { return }
            $skipped = $selection.Skipped
            $names = [string[]]@($names.Where({ $_ -notin $skipped }))
        }
    }
    if (-not $resources -and -not $names.Count -and $skipped.Count) {
        $ui.CountText.Text = ''
        $ui.Progress.Visibility = 'Collapsed'
        $ui.StatusText.Text = "本轮已跳过全部 $($skipped.Count) 名妮姬"
        Add-NikkeActivity $ui.StatusText.Text
        return
    }
    if (-not $resources -and -not $names.Count) { return }
    if ($names.Count -and $script:pendingReceipt -and -not (Show-NikkeAckDialog Pending)) { return }
    $log.Activity.Items.Clear()
    foreach ($row in $script:updateLines) { [void]$log.Activity.Items.Add($row) }
    $script:activityLines.Clear()
    $script:captureLogActive = $true
    Clear-NikkeDiagnostics
    if ($confirmationError) { Add-NikkeActivity $confirmationError }
    if ($skipped.Count) { Add-NikkeActivity "本轮按选择跳过 $($skipped.Count) 名妮姬。" }
    try { $script:diagnosticRun = New-NikkeDiagnosticRun $version $names.Count $resources }
    catch { Add-NikkeActivity "无法创建诊断目录。$($_.Exception.GetBaseException().Message)" }
    $log.ResultRoles.ItemsSource = $null
    $log.RoleChangeOverview.Visibility = 'Collapsed'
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
    $ui.Progress.Maximum = [Math]::Max(1,$names.Count)
    $ui.Progress.Value = 0
    $ui.Progress.IsIndeterminate = -not $names.Count
    $ui.Progress.Visibility = 'Visible'
    $ui.StatusText.Text = '正在启动采集'
    Add-NikkeActivity $ui.StatusText.Text -Diagnostic
    $script:captureMessage = $ui.StatusText.Text
    $script:captureStep = $script:captureMessage
    $script:capturePhase = '启动采集'
    $script:captureStopRequest = $null
    $script:noticePhase = $script:captureMessage
    $script:shownPauseState = $null
    $noticeTitle.Text = $script:noticePhase
    $noticeProgress.Visibility = 'Collapsed'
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
        Add-NikkeActivity $ui.StatusText.Text -Diagnostic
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
    if ($script:capturePause.State -in 'Paused','RestoreRequired' -and
        [NikkeCollector.Desktop]::ForegroundGame() -eq [IntPtr]::Zero) {
        [void][NikkeCollector.Desktop]::BringGameToFront()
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
        $pauseState = $script:capturePause.State
        $pauseMessage = switch ([string]$pauseState) {
            'PauseRequested' { '正在暂停采集' }
            'Paused' { '采集已暂停' }
            'Resuming' { '正在确认游戏画面' }
            'RestoreRequired' { '采集已暂停，请恢复原游戏画面后继续' }
        }
        if ($pauseState -ne $script:shownPauseState) {
            $script:shownPauseState = $pauseState
            Update-NikkeControls
            if ($pauseState -in 'Paused','RestoreRequired') { Add-NikkeActivity $pauseMessage }
        }
        $ui.Progress.IsIndeterminate = $noticeProgress.Visibility -eq 'Collapsed' -and $pauseState -eq 'Running'
        if ($script:captureCancellation.IsCancellationRequested) { $pauseMessage = '正在停止采集' }
        $ui.StatusText.Text = if ($pauseMessage) { $pauseMessage } else { $script:captureMessage }
        $noticeTitle.Text = if ($pauseMessage) { $pauseMessage } else { $script:noticePhase }
        $noticePauseText.Text = if ($pauseState -in 'Paused','RestoreRequired') { 'F7 继续' } else { 'F7 暂停' }
        Update-NikkeCaptureNotice
        return
    }
    try {
        $output = @($script:captureWorker.EndInvoke($script:capturePending))
        if ($script:captureWorker.Streams.Error.Count) { throw $script:captureWorker.Streams.Error[0] }
        if ($output.Count -ne 1) { throw '本轮采集未返回完整结果。' }
        $session = $output[0]
        if ($session.Characters) { Show-NikkeCharacters $session.Characters }
        if ($session.Resources) { Show-NikkeResources $session.Resources }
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
                if ($session.Characters.characters.Count -or $session.Resources) { '部分采集完成，请查看运行日志' }
                else { '采集失败，请查看运行日志' }
            }
            else { '采集完成' }
        if (-not $session.Stopped -and -not $session.Issues.Count) { $ui.Progress.Value = $ui.Progress.Maximum }
        if ($script:rolesRequested -and $script:resourcesRequested) {
            $resourceProgress = if ($session.Resources) { '资源已完成' } else { '资源未完成' }
            $ui.CountText.Text = "妮姬 $script:rolesProcessed / $script:rolesRequested · $resourceProgress"
        }
        Add-NikkeActivity $ui.StatusText.Text -Diagnostic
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
        Add-NikkeActivity $message -Diagnostic
    }
    finally {
        $captureTimer.Stop()
        $script:captureLogActive = $false
        if ($notice.IsVisible) { $notice.Hide() }
        $script:captureWorker.Dispose()
        $script:captureCancellation.Dispose()
        $script:capturePending = $null
        Clear-NikkeCapturePause
        $ui.Progress.IsIndeterminate = $false
        Update-NikkeControls
        if ($script:closeRequested -and -not $script:updatePending) {
            try { Save-NikkeClosedDiagnosticArchive $script:diagnosticRun $settings $script:activityLines.ToArray() }
            catch { Add-NikkeActivity "关闭前无法保存诊断。$($_.Exception.GetBaseException().Message)" }
            $dialog.Close()
        }
        else {
            if ($dialog.WindowState -eq 'Minimized') { $dialog.WindowState = 'Normal' }
            [void]$dialog.Activate()
        }
    }
})
$ui.StartButton.Add_Click({ Start-NikkeCapture })
$ui.PauseButton.Add_Click({ Switch-NikkeCapturePause })
$ui.StopButton.Add_Click({ Stop-NikkeCapture })

function Start-NikkeReleaseTask {
    param([ValidateSet('Check','Install')][string]$Operation,[switch]$Manual)
    if ($script:updatePending -or $script:capturePending) { return }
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
        $ui.UpdateButton.Content = '正在更新'
        Add-NikkeActivity "正在准备更新到 v$($script:availableRelease.Version)" -Update
    }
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
        $candidate = Find-NikkeCollectorRelease $Version $Cancellation {
            param($Message)
            Write-Information -MessageData $Message -InformationAction Continue
        }
        $changes = @()
        $notesError = $null
        if ($candidate) {
            try { $changes = @(Read-NikkeReleaseChanges $Version $candidate $Cancellation) }
            catch {
                $Cancellation.ThrowIfCancellationRequested()
                $notesError = $_.Exception.GetBaseException().Message
            }
        }
        [pscustomobject]@{ Release = $candidate; Changes = $changes; NotesError = $notesError }
    }.ToString()).AddArgument($updatesScript).AddArgument($Operation).AddArgument($version).AddArgument(
        $script:availableRelease
    ).AddArgument($ProgramDirectory).AddArgument($script:updateCancellation.Token)
    $script:updatePending = $script:updateWorker.BeginInvoke()
    Update-NikkeControls
    $updateTimer.Start()
}

function Invoke-NikkeReleaseInstaller {
    param($Staged)
    $installer = if ('NikkeCollector.PackagedRuntime' -as [type]) {
        [NikkeCollector.PackagedRuntime]::PrepareInstaller($Staged.Payload,$Staged.Stage)
    } else { Join-Path $Staged.Payload 'src\InstallCollectorUpdate.ps1' }
    if (-not [IO.File]::Exists($installer)) { throw '更新包缺少安装入口。' }
    $arguments = @($installer,$Staged.Payload,$Staged.Target) | ForEach-Object { "'" + $_.Replace("'","''") + "'" }
    $command = "& $($arguments[0]) -Payload $($arguments[1]) -Target $($arguments[2]) -ParentProcess $PID -PreviousVersion '$version'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $powershell -ArgumentList @(
        '-NoLogo','-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-EncodedCommand',$encoded
    ) -WindowStyle Hidden
}

$updateTimer = [Windows.Threading.DispatcherTimer]::new()
$updateTimer.Interval = [TimeSpan]::FromMilliseconds(180)
$updateTimer.Add_Tick({
    # Record completion before draining so the last progress callbacks are also consumed.
    $completed = $script:updatePending.IsCompleted
    $entries = $script:updateWorker.Streams.Information
    while ($script:updateMessageIndex -lt $entries.Count) {
        $message = $entries[$script:updateMessageIndex].MessageData
        $script:updateMessageIndex++
        if ($message.IsDownload) { Show-NikkeDownloadStatus $message }
        else { Add-NikkeActivity $message -Update }
    }
    if (-not $completed) { return }
    $install = $null
    $upToDate = $false
    try {
        $outcome = @($script:updateWorker.EndInvoke($script:updatePending))
        if ($script:updateWorker.Streams.Error.Count) { throw $script:updateWorker.Streams.Error[0] }
        if ($script:updateOperation -eq 'Check') {
            $check = $outcome | Select-Object -First 1
            $script:availableRelease = $check.Release
            $upToDate = $script:updateManual -and -not $script:availableRelease
            if ($script:availableRelease) {
                Add-NikkeActivity "检测到新版本 v$($script:availableRelease.Version)（当前 v$version）" -Update
                foreach ($change in $check.Changes) { Add-NikkeActivity $change -Update }
                if ($check.NotesError) { Add-NikkeActivity "读取更新记录失败。$($check.NotesError)" -Update }
            } else { Add-NikkeActivity "v$version 已是最新版本" -Update }
        } else { $install = $outcome | Select-Object -First 1 }
    }
    catch {
        $message = $_.Exception.GetBaseException().Message
        $ui.UpdateButton.ToolTip = $message
        $operation = if ($script:updateOperation -eq 'Check') { '检查更新' } else { '更新' }
        if (-not $script:closeRequested) { Add-NikkeActivity "$($operation)失败。$message" -Update }
    }
    finally {
        $updateTimer.Stop()
        $script:updateWorker.Dispose()
        $script:updateCancellation.Dispose()
        $script:updatePending = $null
        $script:updateOperation = $null
        $ui.UpdateButton.Content = if ($script:availableRelease) { "更新到 v$($script:availableRelease.Version)" }
            elseif ($upToDate) { '已是最新版本' }
            else { '检查更新' }
        Update-NikkeControls
    }
    if ($script:closeRequested -and -not $script:capturePending) { $dialog.Close() }
    elseif ($install) {
        try {
            Add-NikkeActivity '程序即将重启并安装更新' -Update
            Invoke-NikkeReleaseInstaller $install
            $dialog.Close()
        }
        catch { Add-NikkeActivity "启动更新失败。$($_.Exception.GetBaseException().Message)" -Update }
    }
})
$ui.UpdateButton.Add_Click({
    if ($script:availableRelease) { Start-NikkeReleaseTask Install -Manual }
    else { Start-NikkeReleaseTask Check -Manual }
})
$dialog.Add_Closing({
    param($sender,$eventArgs)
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
        Show-NikkeFirstUse
        Show-NikkeInstalledUpdate
        Start-NikkeReleaseTask Check
    }
})
[void]$dialog.ShowDialog()
