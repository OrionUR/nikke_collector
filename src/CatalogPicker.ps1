function Read-NikkeWindow {
    param([string]$Path)
    $parser = [Windows.Markup.ParserContext]::new()
    $parser.BaseUri = [Uri]::new($Path)
    $stream = [IO.File]::OpenRead($Path)
    try { [Windows.Markup.XamlReader]::Load($stream, $parser) }
    finally { $stream.Dispose() }
}

function Initialize-NikkeCatalogArtwork {
    $artworkType = 'NikkeCollector.CatalogCard' -as [type]
    if (-not $artworkType) {
        Add-Type -Path (Join-Path $PSScriptRoot 'CatalogArtwork.cs') -ReferencedAssemblies @(
            'System.dll'
            [Windows.DependencyObject].Assembly.Location
            [Windows.Media.Imaging.BitmapImage].Assembly.Location
            [System.Xaml.XamlReader].Assembly.Location
        )
    }

    $script:nikkeFilterGroups = @(
        [pscustomobject]@{ Field = 'Elements'; Control = 'ElementFilter'; Label = '属性'; Directory = 'element'; Backed = $false; Files = [ordered]@{
            '燃烧' = 'fire'; '水冷' = 'water'; '风压' = 'wind'; '电击' = 'electric'; '铁甲' = 'iron'
        }; Images = @{} }
        [pscustomobject]@{ Field = 'Manufacturer'; Control = 'ManufacturerFilter'; Label = '企业'; Directory = 'manufacturer'; Backed = $true; Files = [ordered]@{
            '极乐净土' = 'elysion'; '米西利斯' = 'missilis'; '泰特拉' = 'tetra'; '朝圣者' = 'pilgrim'; '反常' = 'abnormal'
        }; Images = @{} }
        [pscustomobject]@{ Field = 'Weapon'; Control = 'WeaponFilter'; Label = '武器'; Directory = 'weapon'; Backed = $true; Files = [ordered]@{
            '步枪' = 'ar'; '冲锋枪' = 'smg'; '机枪' = 'mg'; '霰弹枪' = 'sg'; '狙击步枪' = 'sr'; '发射器' = 'rl'
        }; Images = @{} }
        [pscustomobject]@{ Field = 'Profession'; Control = 'ProfessionFilter'; Label = '职业'; Directory = 'class'; Backed = $true; Files = [ordered]@{
            '火力型' = 'attacker'; '防御型' = 'defender'; '辅助型' = 'supporter'
        }; Images = @{} }
        [pscustomobject]@{ Field = 'Stage'; Control = 'StageFilter'; Label = '阶段'; Directory = 'burst'; Backed = $false; Files = [ordered]@{
            '一阶' = 'burst-1'; '二阶' = 'burst-2'; '三阶' = 'burst-3'; '通用' = 'burst-all'
        }; Images = @{} }
    )
    foreach ($group in $script:nikkeFilterGroups) {
        $directory = Join-Path (Join-Path $PSScriptRoot 'catalog-icons') $group.Directory
        foreach ($entry in $group.Files.GetEnumerator()) {
            $path = Join-Path $directory ($entry.Value + '.png')
            $group.Images[$entry.Key] = [NikkeCollector.CatalogCard]::LoadIcon($path)
        }
    }
}

function New-NikkeCatalogCard {
    param([NikkeCollector.CatalogEntry]$Row)
    $badges = [NikkeCollector.CatalogBadge[]]@(foreach ($group in $script:nikkeFilterGroups) {
        $values = @($Row.($group.Field) | Where-Object { $_ })
        if (-not $values.Count) { continue }
        [NikkeCollector.CatalogBadge]@{
            Label = $group.Label + ' ' + ($values -join ' / ')
            Backed = $group.Backed
            Images = [Windows.Media.Imaging.BitmapSource[]]@(
                foreach ($name in $values) {
                    if ($group.Images.ContainsKey($name)) { $group.Images[$name] }
                }
            )
        }
    })
    [NikkeCollector.CatalogCard]::new($Row, $Row.Name, $Row.AvatarPngBase64, $badges)
}

function Get-NikkeSelectionKey {
    param([NikkeCollector.CatalogEntry]$Row)
    $id = [Guid]::Empty
    if ([Guid]::TryParse($Row.Id, [ref]$id)) { return "id:$id" }
    if ($Row.Id -and $Row.Id -notmatch '[\r\n]') { return "id:$($Row.Id)" }
    return "name:$(Get-NikkeNameKey $Row.Name)"
}

function Get-NikkeSelectionKeys {
    param([NikkeCollector.CatalogEntry[]]$Rows, [switch]$IncludeUnselected)
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $Rows) {
        if ($row.Selected -or $IncludeUnselected) { [void]$keys.Add((Get-NikkeSelectionKey $row)) }
    }
    return ,$keys
}

function Set-NikkeCatalogSelection {
    param(
        [NikkeCollector.CatalogEntry[]]$Rows,
        [Collections.Generic.HashSet[string]]$Keys,
        [Collections.Generic.HashSet[string]]$KnownKeys
    )
    foreach ($row in $Rows) {
        $key = Get-NikkeSelectionKey $row
        $nameKey = "name:$(Get-NikkeNameKey $row.Name)"
        if ($null -ne $KnownKeys -and -not ($KnownKeys.Contains($key) -or $KnownKeys.Contains($nameKey))) { continue }
        $row.Selected = $Keys.Contains($key) -or $Keys.Contains($nameKey)
    }
}

function Copy-NikkeCatalogSelection {
    param([NikkeCollector.CatalogEntry[]]$Source, [NikkeCollector.CatalogEntry[]]$Destination, [switch]$KeepUnlisted)
    $known = $null
    if ($KeepUnlisted) { $known = Get-NikkeSelectionKeys $Source -IncludeUnselected }
    Set-NikkeCatalogSelection $Destination (Get-NikkeSelectionKeys $Source) $known
}

function Read-NikkeSavedSelection {
    param([string]$Path)
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ([IO.File]::Exists($Path)) {
        foreach ($line in [IO.File]::ReadAllLines($Path, [Text.UTF8Encoding]::new($false, $true))) {
            if ($line -cmatch '^(?:id|name):.+$') { [void]$keys.Add($line) }
        }
    }
    return ,$keys
}

function Save-NikkeSelection {
    param([string]$Path, [Collections.Generic.HashSet[string]]$Keys)
    $directory = [IO.Path]::GetDirectoryName($Path)
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ('selection-{0}.tmp' -f [Guid]::NewGuid())
    try {
        [IO.File]::WriteAllLines($temporary, [string[]]@($Keys), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    }
    finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Update-NikkePickerSelection {
    $view = $script:activePicker
    $count = $view.SelectedItems.Count
    $view.DraftCount.Text = [string]$count
    $view.ClearSelection.IsEnabled = $count -gt 0
    $view.NoSelection.Visibility = if ($count) { 'Collapsed' } else { 'Visible' }
}

function Update-NikkePickerSearch {
    $view = $script:activePicker
    if (-not $view -or $view.Updating) { return }
    $terms = @($view.CatalogQuery.Text.Normalize([Text.NormalizationForm]::FormKC) -split '\s+' | Where-Object { $_ })
    $constraints = @(foreach ($group in $script:nikkeFilterGroups) {
        $value = $view[$group.Control].SelectedValue
        if ($value) { @{ Field = $group.Field; Value = $value } }
    })
    $matches = @($view.Cards.Where({
        $row = $_.Row
        foreach ($term in $terms) {
            if ($row.SearchText.IndexOf($term, [StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
        }
        foreach ($constraint in $constraints) {
            if (@($row.($constraint.Field)) -notcontains $constraint.Value) { return $false }
        }
        return $true
    }))
    $view.CatalogCards.ItemsSource = $matches
    $view.GalleryScroll.ScrollToTop()
    $view.NoMatches.Visibility = if ($matches.Count) { 'Collapsed' } else { 'Visible' }
    $view.MatchCount.Text = if ($terms.Count -or $constraints.Count) { "匹配 $($matches.Count) 名" } else { "$($matches.Count) 名" }
}

function Set-NikkePickerRows {
    param([NikkeCollector.CatalogEntry[]]$Rows, [switch]$KeepDraft)
    $view = $script:activePicker
    if (-not $view) { return }
    $draft = [NikkeCollector.CatalogEntry[]]@(foreach ($row in $Rows) { $row.Copy() })
    if ($KeepDraft) { Copy-NikkeCatalogSelection $view.Rows $draft -KeepUnlisted }

    $view.Updating = $true
    try {
        foreach ($row in $view.Rows) { $row.remove_PropertyChanged($view.SelectionChanged) }
        $view.Rows = $draft
        $view.CardByRow.Clear()
        $view.SelectedItems.Clear()
        $view.Cards = @(foreach ($row in $draft) {
            $card = New-NikkeCatalogCard $row
            $view.CardByRow[$row] = $card
            $row.add_PropertyChanged($view.SelectionChanged)
            if ($row.Selected) { $view.SelectedItems.Add($card) }
            $card
        })
        if (-not $KeepDraft) { $view.CatalogQuery.Clear() }
        foreach ($group in $script:nikkeFilterGroups) {
            $control = $view[$group.Control]
            $selected = if ($KeepDraft) { $control.SelectedValue }
            $known = @($group.Files.Keys)
            $other = @($draft | ForEach-Object { $_.($group.Field) } |
                Where-Object { $_ -and $_ -notin $known } | Sort-Object -Unique)
            $control.ItemsSource = @(foreach ($value in ($known + $other)) {
                [NikkeCollector.CatalogFilterOption]@{
                    Value = $value
                    Backed = $group.Backed
                    Icon = $group.Images[$value]
                }
            })
            $control.SelectedIndex = -1
            if ($selected) { $control.SelectedValue = $selected }
        }
    }
    finally { $view.Updating = $false }
    Update-NikkePickerSearch
    Update-NikkePickerSelection
}

function New-NikkePickerView {
    param([Windows.Window]$Owner, [Windows.Size]$PreviousSize)
    $window = Read-NikkeWindow (Join-Path $PSScriptRoot 'CatalogPicker.xaml')
    $window.Owner = $Owner
    if ($PreviousSize.Width -gt 0 -and $PreviousSize.Height -gt 0) {
        $window.Width = $PreviousSize.Width
        $window.Height = $PreviousSize.Height
    }
    $view = @{
        Window = $window
        Rows = @()
        Cards = @()
        CardByRow = @{}
        SelectedItems = [Collections.ObjectModel.ObservableCollection[NikkeCollector.CatalogCard]]::new()
        Updating = $false
    }
    $controls = @(
        'CatalogQuery', 'CatalogCards', 'SelectedCards', 'GalleryScroll', 'SelectionScroll',
        'DraftCount', 'NoSelection', 'MatchCount', 'NoMatches', 'ClearSearch', 'ClearSelection',
        'ConfirmSelection'
    ) + @($script:nikkeFilterGroups.Control)
    foreach ($name in $controls) { $view[$name] = $window.FindName($name) }
    $view.SelectedCards.ItemsSource = $view.SelectedItems
    $view.SelectionChanged = [ComponentModel.PropertyChangedEventHandler]{
        param($row, $eventArgs)
        $active = $script:activePicker
        if ($active.Updating) { return }
        $card = $active.CardByRow[$row]
        if ($row.Selected) { $active.SelectedItems.Add($card) }
        else { [void]$active.SelectedItems.Remove($card) }
        Update-NikkePickerSelection
    }
    $view.CatalogQuery.Add_TextChanged({ Update-NikkePickerSearch })
    $view.ClearSearch.Add_Click({
        $active = $script:activePicker
        $active.Updating = $true
        try {
            $active.CatalogQuery.Clear()
            foreach ($group in $script:nikkeFilterGroups) {
                $control = $active[$group.Control]
                $control.IsDropDownOpen = $false
                $control.SelectedIndex = -1
            }
        }
        finally { $active.Updating = $false }
        Update-NikkePickerSearch
        [void]$active.CatalogQuery.Focus()
    })
    $view.ClearSelection.Add_Click({
        $active = $script:activePicker
        $active.Updating = $true
        try {
            foreach ($row in $active.Rows) { $row.Selected = $false }
            $active.SelectedItems.Clear()
        }
        finally { $active.Updating = $false }
        Update-NikkePickerSelection
        [void]$active.CatalogQuery.Focus()
    })
    $view.SelectedCards.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($sender, $eventArgs)
        $button = $eventArgs.OriginalSource
        if ($button.Name -ne 'RemoveRole') { return }
        $button.Tag.Selected = $false
        $eventArgs.Handled = $true
    })
    foreach ($group in $script:nikkeFilterGroups) {
        $control = $view[$group.Control]
        $control.SelectedValuePath = 'Value'
        $control.Add_SelectionChanged({ Update-NikkePickerSearch })
        $control.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
            param($sender, $eventArgs)
            if ($eventArgs.OriginalSource.Name -ne 'ResetFilter') { return }
            $sender.IsDropDownOpen = $false
            $sender.SelectedIndex = -1
            [void]$sender.Focus()
            $eventArgs.Handled = $true
        })
    }
    $view.ConfirmSelection.Add_Click({ $script:activePicker.Window.DialogResult = $true })
    $window.Add_Closing({
        param($sender, $eventArgs)
        $script:pickerSize = $sender.RestoreBounds.Size
    })
    $window.Add_Loaded({ [void]$script:activePicker.CatalogQuery.Focus() })
    return $view
}
