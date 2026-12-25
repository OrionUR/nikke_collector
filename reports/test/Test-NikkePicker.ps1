[CmdletBinding()]
param([string]$AvatarDirectory, [string]$FrameDirectory, [string]$PackageRoot)

$ErrorActionPreference = 'Stop'
$project = if ($PackageRoot) { $PackageRoot } else { Split-Path (Split-Path $PSScriptRoot) }
Add-Type -AssemblyName PresentationFramework
Add-Type -Path (Join-Path $project 'src\CatalogEntry.cs')
. (Join-Path $project 'src\Catalog.ps1')
. (Join-Path $project 'src\CatalogPicker.ps1')
Initialize-NikkeCatalogArtwork

function Assert-NikkePicker {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Update-Layout {
    param($Window)
    $Window.Dispatcher.Invoke([Action]{ $Window.UpdateLayout() }, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
}
function Invoke-Click {
    param($Button)
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent, $Button))
}
function Find-Visual {
    param($Element, [type]$Type)
    if ($Type.IsInstanceOfType($Element)) { return $Element }
    for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($Element); $i++) {
        $found = Find-Visual ([Windows.Media.VisualTreeHelper]::GetChild($Element, $i)) $Type
        if ($found) { return $found }
    }
}
function Save-Frame {
    param($Window, [string]$Name)
    if (-not $FrameDirectory) { return }
    $visual = $Window.Content
    $size = $visual.RenderSize
    $frame = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int][Math]::Ceiling($size.Width), [int][Math]::Ceiling($size.Height), 96, 96,
        [Windows.Media.PixelFormats]::Pbgra32
    )
    $frame.Render($visual)
    $png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($frame))
    $output = [IO.File]::Create((Join-Path $FrameDirectory $Name))
    try { $png.Save($output) }
    finally { $output.Dispose() }
}

$file = if ($PackageRoot) { 'src\roster-bundle.json' } else { 'src\roster-cn.json' }
$catalog = Read-NikkeCatalogData (Join-Path $project $file)
if ($AvatarDirectory) {
    foreach ($person in $catalog.characters) {
        $path = Join-Path $AvatarDirectory ($person.id + '.json')
        if ($person.avatar_png_base64 -and -not [IO.File]::Exists($path)) { continue }
        $online = Read-NikkeCatalogData $path
        Assert-NikkePicker ($online.id -ceq $person.id) '头像 ID 与名单不一致。'
        $person | Add-Member -NotePropertyName avatar_png_base64 -NotePropertyValue $online.avatar_png_base64 -Force
    }
}
if ($FrameDirectory) { [void][IO.Directory]::CreateDirectory($FrameDirectory) }
$rows = @(ConvertTo-NikkeCatalogRows $catalog)
$firstNames = @('白雪公主：重型武装', '蕾贝儿', '阿尔卡娜', '索拉', '吉萝婷：寒冬杀手')
Assert-NikkePicker (($rows[0..4].Name -join '|') -ceq ($firstNames -join '|')) '内置名单未按录入时间排列。'
Assert-NikkePicker ($rows.Count -eq 168 -and $rows[144].Name -ceq '胡桃' -and $rows[159].Name -ceq '产品12') '稀有度分组或组内顺序错误。'
Assert-NikkePicker ($rows[5].SearchText.Contains('冰梅') -and -not @($rows[0..5] | Where-Object { -not $_.AvatarPngBase64 }).Count) '新增角色的头像或别名未加载。'
$orderingCases = [pscustomobject]@{ characters = @(
    [pscustomobject]@{ official_name = '缺时间甲'; rarity = 'SSR' }
    [pscustomobject]@{ official_name = '普通角色'; rarity = 'R'; created_at = '2026-12-01T00:00:00Z' }
    [pscustomobject]@{ official_name = '同刻甲'; rarity = 'SSR'; created_at = '2026-10-06T16:00:00+08:00' }
    [pscustomobject]@{ official_name = '晚录入'; rarity = 'SSR'; created_at = '2026-10-08T07:00:00Z'; updated_at = '2026-10-08T07:00:00Z' }
    [pscustomobject]@{ official_name = '同刻乙'; rarity = 'SSR'; created_at = '2026-10-06T08:00:00Z' }
    [pscustomobject]@{ official_name = '中间档'; rarity = 'SR'; created_at = '2026-11-01T00:00:00Z' }
    [pscustomobject]@{ official_name = '先录入'; rarity = 'SSR'; created_at = '2026-10-06T07:59:59Z'; updated_at = '2026-12-07T08:00:00Z' }
    [pscustomobject]@{ official_name = '缺时间乙'; rarity = 'SSR'; created_at = 'not-a-date' }
) }
$orderedNames = @(ConvertTo-NikkeCatalogRows $orderingCases).Name -join '|'
Assert-NikkePicker ($orderedNames -ceq '晚录入|同刻甲|同刻乙|先录入|缺时间甲|缺时间乙|中间档|普通角色') '稀有度或录入时间排序错误。'
$portraitCount = 0
$initial = @('灰姑娘', '白鹤', '爱丽丝', '红莲：暗影')
foreach ($row in $rows) { $row.Selected = $row.Name -in $initial }
$selectionPath = Join-Path $PSScriptRoot ('frames\picker-selection-{0}.txt' -f [Guid]::NewGuid())
$main = Read-NikkeWindow (Join-Path $project 'src\NikkeCollector.xaml')
$main.WindowStartupLocation = 'Manual'
$main.Left = -4000
$main.Top = -4000
$main.FindName('CatalogSource').Text = "本地人物资料 · $($rows.Count) 名妮姬"
$main.FindName('SelectedCount').Text = "已选 $($initial.Count) 名"
$main.FindName('ConfirmedPortraits').ItemsSource = @($rows.Where({ $_.Selected }) | ForEach-Object { New-NikkeCatalogCard $_ })
$main.FindName('StartButton').IsEnabled = $true

try {
    $newRows = @(ConvertTo-NikkeCatalogRows $catalog)
    foreach ($row in $newRows[0..3]) { $row.Selected = $true }
    Save-NikkeSelection $selectionPath (Get-NikkeSelectionKeys $newRows)
    $restored = @(ConvertTo-NikkeCatalogRows $catalog)
    Set-NikkeCatalogSelection $restored (Read-NikkeSavedSelection $selectionPath)
    Assert-NikkePicker (($restored.Where({ $_.Selected }).Name -join '|') -ceq ($firstNames[0..3] -join '|')) '新增角色选择恢复错误。'
    Save-NikkeSelection $selectionPath (Get-NikkeSelectionKeys $rows)
    $reopened = @(ConvertTo-NikkeCatalogRows $catalog)
    Set-NikkeCatalogSelection $reopened (Read-NikkeSavedSelection $selectionPath)
    Assert-NikkePicker ($reopened.Where({ $_.Selected }).Count -eq $initial.Count -and
        $reopened.Where({ $_.Selected -ne ($_.Name -in $initial) }).Count -eq 0) '重开后未恢复先前勾选的角色。'

    $draft = $rows.Where({ $_.Name -ceq '白鹤' })[0].Copy()
    $draft.Selected = $false
    $renamed = $draft.Copy()
    $renamed.Name = '同步后的角色名'
    $renamed.Id = $renamed.Id.ToUpperInvariant()
    $recent = $rows.Where({ $_.Name -ceq '爱丽丝' })[0].Copy()
    Set-NikkeCatalogSelection @($renamed,$recent) (Read-NikkeSavedSelection $selectionPath)
    Assert-NikkePicker ($renamed.Selected) '同步改名后没有按 ID 恢复勾选。'
    Copy-NikkeCatalogSelection @($draft) @($renamed,$recent) -KeepUnlisted
    Assert-NikkePicker (-not $renamed.Selected -and $recent.Selected) '同步时未保留草稿或新出现的已选角色。'

    $main.Show()
    Update-Layout $main
    Save-Frame $main 'main.png'

    $script:activePicker = New-NikkePickerView $main ([Windows.Size]::new(0,0))
    $view = $script:activePicker
    Set-NikkePickerRows $rows
    $view.Window.Show()
    Update-Layout $view.Window
    Assert-NikkePicker (($view.CatalogCards.Items[0..4].Name -join '|') -ceq ($firstNames -join '|')) '图鉴未保留默认录入顺序。'
    Save-Frame $view.Window 'picker-default.png'
    $startHeight = $view.Window.ActualHeight
    $startWidth = $view.Window.ActualWidth
    $filterTop = $view.ElementFilter.TranslatePoint([Windows.Point]::new(0,0), $view.Window).Y
    foreach ($group in $script:nikkeFilterGroups) {
        $control = $view[$group.Control]
        Assert-NikkePicker ($control.ActualWidth -ge 120 -and
            $control.TranslatePoint([Windows.Point]::new(0,0), $view.Window).Y -eq $filterTop) '筛选控件宽度或行位置错误。'
        Assert-NikkePicker (@($control.Items.Where({ $null -ne $_.Icon })).Count -eq $group.Files.Count) '分类图标缺失。'
    }
    Assert-NikkePicker ($view.GalleryScroll.ScrollableHeight -gt 0) '角色图鉴没有产生内部滚动。'
    $first = $view.CatalogCards.ItemContainerGenerator.ContainerFromIndex(0)
    $sixth = $view.CatalogCards.ItemContainerGenerator.ContainerFromIndex(5)
    $card = Find-Visual $first ([Windows.Controls.Primitives.ToggleButton])
    $size = $card.RenderSize
    $origin = [Windows.Point]::new(0,0)
    Assert-NikkePicker ($sixth.TranslatePoint($origin,$view.CatalogCards).Y -gt
        $first.TranslatePoint($origin,$view.CatalogCards).Y) '默认宽度没有在第五张卡片后换行。'
    $view.Window.Width = 1510
    Update-Layout $view.Window
    $eighth = $view.CatalogCards.ItemContainerGenerator.ContainerFromIndex(7)
    Assert-NikkePicker ($eighth.TranslatePoint($origin,$view.CatalogCards).Y -eq
        $first.TranslatePoint($origin,$view.CatalogCards).Y -and $card.RenderSize -eq $size) '拉宽窗口没有保持原卡片尺寸并增加列数。'
    $view.Window.Width = $startWidth
    Update-Layout $view.Window

    $tileIndex = 0
    while ($rows[$tileIndex].Selected) { $tileIndex++ }
    $tileContainer = $view.CatalogCards.ItemContainerGenerator.ContainerFromIndex($tileIndex)
    $tile = Find-Visual $tileContainer ([Windows.Controls.Primitives.ToggleButton])
    Assert-NikkePicker ($null -ne $tile -and $tile.IsChecked -eq $false) '未勾选的卡片无法操作。'
    $tile.SetCurrentValue([Windows.Controls.Primitives.ToggleButton]::IsCheckedProperty, $true)
    Assert-NikkePicker ($view.SelectedItems.Count -eq 5 -and -not $rows[$tileIndex].Selected) '头像切换没有更新草稿，或提前修改已确认名单。'
    $tile.SetCurrentValue([Windows.Controls.Primitives.ToggleButton]::IsCheckedProperty, $false)
    Assert-NikkePicker ($view.SelectedItems.Count -eq 4) '再次点击头像没有移除选择。'

    foreach ($lookup in @(@('重白',0),@('蕾贝儿',1),@('阿卡',2),@('索拉',3))) {
        $view.CatalogQuery.Text = $lookup[0]
        Update-Layout $view.Window
        Assert-NikkePicker ($view.CatalogCards.Items.Count -eq 1 -and $view.CatalogCards.Items[0].Name -ceq $firstNames[$lookup[1]]) "检索 $($lookup[0]) 错误。"
    }
    $view.CatalogQuery.Text = '白雪公主'
    Update-Layout $view.Window
    Assert-NikkePicker ($view.CatalogCards.Items.Count -eq 3) '白雪公主三个版本未同时列出。'
    $view.CatalogQuery.Text = '白鹤'
    $view.ElementFilter.SelectedValue = '水冷'
    $view.ManufacturerFilter.SelectedValue = '米西利斯'
    $view.WeaponFilter.SelectedValue = '狙击步枪'
    $view.ProfessionFilter.SelectedValue = '防御型'
    $view.StageFilter.SelectedValue = '二阶'
    Update-Layout $view.Window
    Assert-NikkePicker ($view.CatalogCards.Items.Count -eq 1 -and $view.CatalogCards.Items[0].Name -eq '白鹤') '组合筛选错误。'
    $reset = $view.ElementFilter.Template.FindName('ResetFilter', $view.ElementFilter)
    Assert-NikkePicker ($reset.IsVisible) '已选筛选标签缺少复位按钮。'
    Invoke-Click $reset
    Assert-NikkePicker ($view.ElementFilter.SelectedIndex -eq -1 -and $view.StageFilter.SelectedValue -eq '二阶' -and
        $view.CatalogQuery.Text -eq '白鹤') '单项复位影响了其他条件。'
    Invoke-Click $view.ClearSearch
    Assert-NikkePicker ($view.CatalogCards.Items.Count -eq $rows.Count -and -not $view.CatalogQuery.Text -and
        $view.SelectedItems.Count -eq $initial.Count) '清除没有复位关键词和全部筛选，或影响了勾选。'

    if ($AvatarDirectory -or $PackageRoot) {
        $portraitCount = @($view.Cards.Where({ $null -ne $_.Avatar })).Count
        Assert-NikkePicker ($portraitCount -eq $rows.Count) '存在无法显示的目录头像。'
    }

    foreach ($row in $view.Rows) { $row.Selected = $true }
    Update-Layout $view.Window
    Assert-NikkePicker ($view.SelectedItems.Count -eq $rows.Count -and $view.SelectionScroll.ScrollableHeight -gt 0) '长的已选列表没有内部滚动。'
    $view.GalleryScroll.ScrollToVerticalOffset(150)
    $view.SelectionScroll.ScrollToBottom()
    Update-Layout $view.Window
    Assert-NikkePicker ($view.GalleryScroll.VerticalOffset -gt 0 -and $view.SelectionScroll.VerticalOffset -eq
        $view.SelectionScroll.ScrollableHeight) '两侧未能独立滚动。'
    $last = $view.SelectedCards.ItemContainerGenerator.ContainerFromIndex($view.SelectedItems.Count - 1)
    $remove = Find-Visual $last ([Windows.Controls.Button])
    Invoke-Click $remove
    Update-Layout $view.Window
    Assert-NikkePicker ($view.SelectedItems.Count -eq $rows.Count - 1 -and $view.GalleryScroll.VerticalOffset -gt 0) '移除后滚动或草稿状态错误。'
    Assert-NikkePicker ($view.Window.ActualWidth -eq $startWidth -and $view.Window.ActualHeight -eq $startHeight) '名单变化改变了窗口尺寸。'

    $view.GalleryScroll.ScrollToTop()
    Update-Layout $view.Window
    Save-Frame $view.Window 'picker-overflow.png'
    $view.Window.Width = 966
    $view.Window.Height = 555
    Update-Layout $view.Window
    Assert-NikkePicker ($view.Window.ActualWidth -lt $startWidth -and $view.Window.ActualHeight -lt $startHeight) '窗口不能改变尺寸。'
    $resizedHeight = $view.Window.ActualHeight
    $view.CatalogQuery.Text = '不存在的角色'
    Update-Layout $view.Window
    Assert-NikkePicker ($view.NoMatches.IsVisible -and $view.Window.ActualHeight -eq $resizedHeight) '空结果改变了窗口尺寸。'
    Invoke-Click $view.ClearSelection
    Assert-NikkePicker (-not $view.SelectedItems.Count -and $rows.Where({ $_.Selected }).Count -eq $initial.Count) '清空草稿影响了已确认名单。'
    Assert-NikkePicker ((Read-NikkeSavedSelection $selectionPath).Count -eq $initial.Count) '未确认的清空被写入了本地名单。'
    Save-NikkeSelection $selectionPath (Get-NikkeSelectionKeys $view.Rows)
    Set-NikkeCatalogSelection $rows (Read-NikkeSavedSelection $selectionPath)
    Assert-NikkePicker (-not $rows.Where({ $_.Selected }).Count) '确认空名单时未清除采集名单。'
    Write-Output "已验证 $($rows.Count) 名角色，$portraitCount 张实图，勾选保存与恢复、分组排序、组合筛选、双栏滚动和窗口尺寸。"
}
finally {
    if ($script:activePicker) { $script:activePicker.Window.Close() }
    $main.Close()
    if ([IO.File]::Exists($selectionPath)) { [IO.File]::Delete($selectionPath) }
}
