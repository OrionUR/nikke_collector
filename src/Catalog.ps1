function Get-NikkeNameKey {
    param([string]$Text)
    $key = ($Text.Normalize([Text.NormalizationForm]::FormKC) -replace '[^\p{IsCJKUnifiedIdeographs}A-Za-z0-9:]', '').ToUpperInvariant()
    return $key -replace '(?<=兵)0(?=W$)','O'
}

function Merge-NikkeCatalogPortraits {
    param($Catalog)
    # 正式资料分支可能晚于新角色入库。以 UUID 合并，已有记录和头像以资料分支为准。
    $directory = Join-Path $PSScriptRoot 'catalog-portraits'
    $local = $null
    foreach ($portrait in Get-ChildItem -LiteralPath $directory -Filter '*.png' -File) {
        $id = $portrait.BaseName
        $person = $Catalog.characters.Where({ $_.id -ceq $id },'First')[0]
        if (-not $person) {
            if (-not $local) {
                $local = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'roster-cn.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            $person = $local.characters.Where({ $_.id -ceq $id },'First')[0]
            if (-not $person) { throw "补充头像 $id 缺少对应的角色资料。" }
            $Catalog.characters += $person
        }
        if (-not $person.avatar_png_base64) {
            $avatar = [Convert]::ToBase64String([IO.File]::ReadAllBytes($portrait.FullName))
            $person | Add-Member -NotePropertyName avatar_png_base64 -NotePropertyValue $avatar -Force
        }
    }
    return $Catalog
}

function Read-NikkeCatalogData {
    param([string]$Path)
    if ([IO.Path]::GetExtension($Path) -ieq '.zip') {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($Path)
        try {
            $entries = @($archive.Entries | Where-Object Name -CEQ '妮姬人物.json')
            if ($entries.Count -ne 1) { throw '资料包必须包含一份妮姬人物.json。' }
            $reader = [IO.StreamReader]::new($entries[0].Open(), [Text.Encoding]::UTF8)
            try { $catalog = ConvertFrom-Json -InputObject $reader.ReadToEnd() }
            finally { $reader.Dispose() }
        }
        finally { $archive.Dispose() }
    }
    else {
        $catalog = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([IO.Path]::GetFileName($Path) -in 'roster-cn.json','roster-bundle.json') {
            return Merge-NikkeCatalogPortraits $catalog
        }
    }
    return $catalog
}

function ConvertTo-NikkeCatalogRows {
    param($Catalog, $ReferenceCatalog)
    if (-not ($Catalog.characters -is [Array]) -or -not $Catalog.characters.Count) {
        throw '妮姬人物.json 缺少 characters 名单。'
    }
    $knownCreationTimes = @{}
    foreach ($person in $ReferenceCatalog.characters) {
        if ($person.id -and $person.created_at) { $knownCreationTimes[$person.id] = $person.created_at }
    }
    $rarityRank = @{ SSR = 0; SR = 1; R = 2 }
    $ordered = for ($index = 0; $index -lt $Catalog.characters.Count; $index++) {
        $person = $Catalog.characters[$index]
        $rank = $rarityRank[([string]$person.rarity).Trim()]
        $created = $person.created_at
        if (-not $created -and $person.id) { $created = $KnownCreationTimes[$person.id] }
        if ($created -is [DateTime] -or $created -is [DateTimeOffset]) {
            $created = $created.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        }
        $instant = [DateTimeOffset]::MinValue
        $valid = [DateTimeOffset]::TryParse([string]$created, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$instant)
        [pscustomobject]@{
            RarityRank = if ($null -eq $rank) { $rarityRank.Count } else { $rank }
            CreationTicks = if ($valid) { $instant.UtcDateTime.Ticks } else { [long]::MinValue }
            Index = $index
            Person = $person
        }
    }
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $rows = foreach ($item in ($ordered | Sort-Object RarityRank, @{ Expression = 'CreationTicks'; Descending = $true }, Index)) {
        $person = $item.Person
        $name = ([string]$person.official_name).Trim()
        $key = Get-NikkeNameKey $name
        if (-not $key.Trim(':') -or $name -match '\p{C}' -or -not $keys.Add($key)) {
            throw "名单包含空白、无效或重复的角色名称（$name）。"
        }
        $elements = [string[]]@($person.element, $person.secondary_element | Where-Object { $_ } | Select-Object -Unique)
        $row = [NikkeCollector.CatalogEntry]::new()
        $row.Id = $person.id
        $row.Name = $name
        $row.Rarity = $person.rarity
        $row.Elements = $elements
        $row.Element = $elements -join ' / '
        $row.Manufacturer = $person.manufacturer
        $row.Stage = $person.stage
        $row.Weapon = $person.weapon
        $row.Profession = $person.profession
        $row.AvatarPngBase64 = $person.avatar_png_base64
        $row.SearchText = ((@($name) + @($person.aliases) + $elements + @(
            $row.Manufacturer, $row.Weapon, $row.Profession, $row.Stage
        )) -join ' ').Normalize([Text.NormalizationForm]::FormKC)
        $row
    }
    return $rows
}

function Read-NikkeCatalog {
    param([string]$Path, $ReferenceCatalog)
    ConvertTo-NikkeCatalogRows (Read-NikkeCatalogData $Path) $ReferenceCatalog
}

function New-NikkeCatalogBundle {
    param([string]$Directory, [string]$Revision)
    if ($Revision -cnotmatch '^[a-f0-9]{40}$') { throw '人物资料缺少有效的来源提交号。' }
    $fields = @('id','official_name','aliases','rarity','element','secondary_element','profession','manufacturer',
        'weapon','stage','created_at','updated_at','has_favorite_item','is_limited','is_overspec','avatar_png_base64')
    $records = @(foreach ($file in (Get-ChildItem -LiteralPath $Directory -File -Filter '*.json' | Sort-Object Name)) {
        $id = [Guid]::Empty
        if (-not [Guid]::TryParseExact($file.BaseName,'D',[ref]$id)) { throw "无效的角色资料文件名 $($file.Name)。" }
        $person = Read-NikkeCatalogData $file.FullName
        if ($person.id -cne $id.ToString('D')) { throw "人物 UUID 与文件名不一致（$id）。" }
        $person | Select-Object -Property $fields
    })
    return Merge-NikkeCatalogPortraits ([ordered]@{
        source = 'orionids/nikke_collector/catalog-data'; revision = $Revision
        includes_avatars = $true; includes_created_at = $true; characters = $records
    })
}
