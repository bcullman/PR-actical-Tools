[CmdletBinding(DefaultParameterSetName = 'ConfigPath')]
param(
    [Parameter(ParameterSetName = 'ConfigPath')]
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.yml'),

    [Parameter(Mandatory = $true, ParameterSetName = 'Direct')]
    [string]$Org,

    [Parameter(ParameterSetName = 'Direct')]
    [string]$Pat,

    [ValidateSet('Created', 'ReviewRequested', 'Both')]
    [string]$View = 'Both',

    [ValidateSet('active', 'completed', 'abandoned', 'all')]
    [string]$Status = 'active',

    [ValidateSet('Pending', 'All')]
    [string]$ReviewState = 'Pending',

    [ValidateSet('Configured', 'Discover')]
    [string]$Mode = 'Configured',

    [switch]$Watch,

    [int]$RefreshSeconds,

    [string]$RefreshKey,

    [ValidateSet('Top', 'Bottom')]
    [string]$ToolbarPosition = 'Bottom',

    [hashtable]$ToolbarZones,

    [ValidateSet('Mocha', 'QuietSlate', 'LualineBlocks')]
    [string]$Theme = 'Mocha',

    [Parameter(ParameterSetName = 'Direct')]
    [object[]]$Groups = @()
)

function ConvertTo-AzDOLocalDateTime {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value) { return $null }

    $date=[datetime]$Value

    if ($date.Kind -eq [DateTimeKind]::Local) { return $date }
    if ($date.Kind -eq [DateTimeKind]::Utc) { return $date.ToLocalTime() }

    [DateTime]::SpecifyKind($date, [DateTimeKind]::Utc).ToLocalTime()
}

function Format-RelativeTime {
    param([datetime]$DateTime)

    if (-not $DateTime) { return 'unknown' }

    $DateTime=ConvertTo-AzDOLocalDateTime $DateTime
    $now=Get-Date
    $span=$now-$DateTime

    if ($span.TotalSeconds -lt 0) {
        $span=$DateTime-$now

        if ($span.TotalMinutes -lt 1) { return 'in moments' }

        if ($span.TotalHours -lt 1) { return "in $([math]::Max(1,[math]::Floor($span.TotalMinutes)))m" }

        if ($span.TotalDays -lt 1) { return "in $([math]::Max(1,[math]::Floor($span.TotalHours)))h" }

        return "in $([math]::Max(1,[math]::Floor($span.TotalDays)))d"
    }

    if ($span.TotalMinutes -lt 1) { return 'just now' }

    if ($span.TotalHours -lt 1) { return "$([math]::Floor($span.TotalMinutes))m ago" }

    if ($span.TotalDays -lt 1) { return "$([math]::Floor($span.TotalHours))h ago" }

    if ($span.TotalDays -lt 30) { return "$([math]::Floor($span.TotalDays))d ago" }

    if ($span.TotalDays -lt 365) { return "$([math]::Floor($span.TotalDays/30))mo ago" }

    "$([math]::Floor($span.TotalDays/365))y ago"
}

function Get-AzDOTheme {
    param([string]$Name='Mocha')

    $palettes=@{
        Mocha=@{
            HeaderBackground='#1E1E2E'; HeaderLabel='#A6ADC8'; HeaderName='#CDD6F4'
            HeaderValue='#BAC2DE'; HeaderCountdown='#A6E3A1'; SectionHeading='#89B4FA'
        }
        QuietSlate=@{
            HeaderBackground='#202A36'; HeaderLabel='#A7B0BE'; HeaderName='#E2E8F0'
            HeaderValue='#CBD5E1'; HeaderCountdown='#E2E8F0'; SectionHeading='#8FADC8'
        }
        LualineBlocks=@{
            HeaderBackground='#1B2430'; HeaderLabel='#A7B0BE'; HeaderName='#E2E8F0'
            HeaderValue='#CBD5E1'; HeaderCountdown='#A8D5CB'; SectionHeading='#A8B5C4'
            HeaderNameBackground='#334155'; HeaderPositionBackground='#2C394B'
        }
    }
    if (-not $palettes.ContainsKey($Name)) { throw 'Theme must be Mocha, QuietSlate, or LualineBlocks.' }

    # Status meanings and the shared purple action color stay consistent across themes.
    $colors=@{
        Cyan='#00FFFF'; Purple='#B39DDB'; White='#FFFFFF'; Green='#55A362'
        Orange='#D67628'; Blue='#005A9C'; Red='#CD4A45'
    }
    foreach ($entry in $palettes[$Name].GetEnumerator()) { $colors[$entry.Key]=$entry.Value }
    foreach ($role in @('HeaderNameBackground','HeaderPositionBackground')) {
        if (-not $colors.ContainsKey($role)) { $colors[$role]=$colors.HeaderBackground }
    }
    $canonical=@($palettes.Keys | Where-Object { $_ -eq $Name })[0]
    [pscustomobject]@{Name=$canonical;Colors=$colors}
}

function Get-AzDOStyle {
    param([string]$Theme='Mocha')

    $esc=[char]27
    $palette=Get-AzDOTheme -Name $Theme
    $style=[ordered]@{Reset="$esc[0m";Dim="$esc[2m";ClearLine="$esc[0K"}
    foreach ($entry in $palette.Colors.GetEnumerator()) {
        $red=[Convert]::ToInt32($entry.Value.Substring(1,2),16)
        $green=[Convert]::ToInt32($entry.Value.Substring(3,2),16)
        $blue=[Convert]::ToInt32($entry.Value.Substring(5,2),16)
        $channel=if ($entry.Key.EndsWith('Background',[StringComparison]::Ordinal)) { 48 } else { 38 }
        $style[$entry.Key]="$esc[$channel;2;$red;$green;${blue}m"
    }
    [pscustomobject]$style
}
function Format-AzDOReviewStatus {
    param([AllowNull()][string]$Status, [string]$Theme='Mocha')

    if ([string]::IsNullOrWhiteSpace($Status)) { return $Status }

    $style=Get-AzDOStyle -Theme $Theme
    $color=switch ($Status) {
        'Approved'                  { $style.Green; break }
        'Approved with suggestions' { $style.Green; break }
        'Review Needed'             { $style.White; break }
        'Re-review Needed'          { $style.White; break }
        'Waiting for author'        { $style.Orange; break }
        'Draft'                     { $style.Blue; break }
        'Rejected'                  { $style.Red; break }
        'Declined'                  { $style.Red; break }
        default { $null }
    }

    if ($null -eq $color) { return $Status }

    "$color$Status$($style.Reset)"
}

function Format-AzDOOutput {
    param(
        [string]$Section,
        [object]$Record,
        [switch]$Unwrapped,
        [int]$SectionWidth,
        [string]$Theme='Mocha'
    )

    if ($Section) {
        $title=switch($Section) {
            'Created' { 'PRs CREATED BY ME' }
            'ReviewRequested' { 'PRs TO REVIEW' }
            default { $Section.ToUpperInvariant() }
        }

        $style=Get-AzDOStyle -Theme $Theme
        if ($SectionWidth -le 0) { $SectionWidth=[math]::Max(1,(Get-AzDOConsoleWidth)-1) }
        $rule='─' * [math]::Max(0,$SectionWidth-$title.Length-4)

        return @(
            ''
            "$($style.Dim)── $($style.Reset)$($style.SectionHeading)$title$($style.Reset)$($style.Dim) $rule$($style.Reset)"
        ) -join [Environment]::NewLine
    }

    $style=Get-AzDOStyle -Theme $Theme
    $width=if ($Unwrapped) { [math]::Max(1,$Record.PRUrl.Length) } else { [math]::Max(1,(Get-AzDOConsoleWidth)-1) }
    $urlLines=@(
        for ($i=0; $i -lt $Record.PRUrl.Length; $i+=$width) {
            $length=[math]::Min($width, $Record.PRUrl.Length-$i)
            "$($style.Purple)$($Record.PRUrl.Substring($i, $length))$($style.Reset)$($style.ClearLine)"
        }
    )

    (@(
        "$($style.Dim)$(Format-RelativeTime $Record.CreationDate) by $($Record.CreatedBy)$($style.Reset) | $(Format-AzDOReviewStatus -Status $Record.ReviewStatus -Theme $Theme)$($style.Reset)$($style.ClearLine)"
        "[#$($Record.PullRequestId)] $($Record.Title)$($style.Reset)$($style.ClearLine)"
        $urlLines
        ''
    ) | ForEach-Object { $_ }) -join [Environment]::NewLine
}

function Get-AzDOComparable {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value) { return $null }

    $text=[string]$Value

    if ([string]::IsNullOrWhiteSpace($text)) { return $null }

    $text.Trim().ToLowerInvariant()
}

function Get-AzDOIdentityPropertyValue {
    param(
        [object]$Identity,
        [string]$PropertyName
    )

    if ($null -eq $Identity) { return $null }

    $propertiesProperty=$Identity.PSObject.Properties['properties']

    if ($null -eq $propertiesProperty -or $null -eq $propertiesProperty.Value) { return $null }

    $identityProperties=$propertiesProperty.Value
    $requestedProperty=$identityProperties.PSObject.Properties[$PropertyName]

    if ($null -eq $requestedProperty -or $null -eq $requestedProperty.Value) { return $null }

    $requestedValueProperty=$requestedProperty.Value.PSObject.Properties['value']

    if ($null -eq $requestedValueProperty) { return $null }

    $requestedValueProperty.Value
}

function Read-AzDOConfig {
    param([string]$ConfigPath)

    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "Config file '$ConfigPath' does not exist." }

    $ext=[IO.Path]::GetExtension($ConfigPath).ToLowerInvariant()

    if ($ext -notin '.yml','.yaml') {
        throw "Unsupported config file extension '$ext'. Supported extensions are .yml and .yaml."
    }

    if (-not (Get-Command ConvertFrom-Yaml -ErrorAction SilentlyContinue)) {
        throw "YAML config requires ConvertFrom-Yaml to be available in this PowerShell session."
    }

    Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Yaml
}

function Get-AzDOObjectPropertyValue {
    param(
        [AllowNull()][object]$InputObject,
        [string]$PropertyName
    )

    if ($null -eq $InputObject) { return $null }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($PropertyName)) {
            return $InputObject[$PropertyName]
        }

        return $null
    }

    $property=$InputObject.PSObject.Properties[$PropertyName]

    if ($null -eq $property) { return $null }

    $property.Value
}

function Get-AzDOConfigCollection {
    param(
        [string]$ConfigPath,
        [string]$Org,
        [string]$Pat,
        [object[]]$Groups,
        [bool]$IsDirect,
        [object]$Configuration
    )

    if ($IsDirect) {
        return @(
            [pscustomobject]@{
                Name = $Org;
                Pat = $Pat;
                Enabled = $true;
                Groups = @(@($Groups) | Where-Object {-not [string]::IsNullOrWhiteSpace([string]$_)});
                Projects = @();
                FromConfig = $false
            }
        )
    }

    $parsed=if ($PSBoundParameters.ContainsKey('Configuration')) { $Configuration } else { Read-AzDOConfig -ConfigPath $ConfigPath }

    $orgs=if ($parsed.organizations) {
        @($parsed.organizations)
    } elseif ($parsed -is [System.Collections.IEnumerable] -and $parsed -isnot [string]) {
        @($parsed)
    } else {
        @($parsed)
    }

    @(
        $orgs | ForEach-Object {
            [pscustomobject]@{
                Name = if ($_.name) { $_.name } else { $_.org };
                Pat = $_.pat;
                Enabled = if ($null -ne $_.enabled) { [bool]$_.enabled } else { $true };
                Groups = @(@($_.groups) | Where-Object {-not [string]::IsNullOrWhiteSpace([string]$_)});
                Projects = @(@($_.projects) | Where-Object {-not [string]::IsNullOrWhiteSpace([string]$_)});
                FromConfig = $true
            }
        }
    )
}

function Resolve-AzDOConsoleKey {
    param(
        [object]$KeySpec,
        [string]$SettingName
    )

    $text=[string]$KeySpec

    if ([string]::IsNullOrWhiteSpace($text)) {
        throw "$SettingName must be a non-empty key name or single character."
    }

    $text=$text.Trim()

    if ($text.Length -eq 1) {
        $char=[char]$text

        if ([char]::IsLetter($char)) { return [System.ConsoleKey](([string]$char).ToUpperInvariant()) }
        if ([char]::IsDigit($char)) { return [System.ConsoleKey]("D$char") }
        if ($char -eq ' ') { return [System.ConsoleKey]::Spacebar }
    }

    try {
        return [System.ConsoleKey][Enum]::Parse([System.ConsoleKey], $text, $true)
    } catch {
        throw "$SettingName value '$text' is not a supported console key. Use a single letter, digit, or ConsoleKey name such as F5 or Spacebar."
    }
}

function Get-AzDOConsoleWidth {
    try {
        if ([Console]::WindowWidth -gt 0) {
            return [Console]::WindowWidth
        }
    } catch {
    }

    120
}

function Get-AzDOTextElementWidth {
    param([string]$Text)

    # Grapheme enumeration preserves combined characters; CJK and emoji use two cells.
    $code=[char]::ConvertToUtf32($Text,0)
    $category=[Globalization.CharUnicodeInfo]::GetUnicodeCategory($Text,0)
    if ($category -in 'NonSpacingMark','EnclosingMark','Format') { return 0 }
    if ($Text.Contains([char]0xfe0f) -or
        $code -ge 0x1100 -and ($code -le 0x115f -or $code -in 0x2329,0x232a -or
        $code -ge 0x2e80 -and $code -le 0xa4cf -and $code -ne 0x303f -or
        $code -ge 0xac00 -and $code -le 0xd7a3 -or $code -ge 0xf900 -and $code -le 0xfaff -or
        $code -ge 0xfe10 -and $code -le 0xfe19 -or $code -ge 0xfe30 -and $code -le 0xfe6f -or
        $code -ge 0xff00 -and $code -le 0xff60 -or $code -ge 0xffe0 -and $code -le 0xffe6 -or
        $code -ge 0x1f000 -and $code -le 0x1faff -or $code -ge 0x20000 -and $code -le 0x3fffd)) { return 2 }
    1
}

function ConvertTo-AzDOWatchLines {
    param([AllowEmptyCollection()][string[]]$Output, [int]$Width, [string]$Theme='Mocha')

    $width=[math]::Max(1,$Width)
    $esc=[char]27
    $sourceLine=0
    foreach ($item in $Output) {
        foreach ($original in ($item.Replace("`r",'') -split "`n")) {
            # Content may carry colors, but never cursor movement or terminal commands.
            $line=$original -replace '\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)',''
            $line=$line -replace '\x1b\[(?![0-9;]*m)[0-?]*[ -/]*[@-~]',''
            $line=$line -replace '[\x00-\x08\x0b-\x1a\x1c-\x1f\x7f]',''
            $line=$line.Replace("`t",'    ')
            $headingText=$line -replace '\x1b\[[0-9;]*m',''
            if ($headingText -cmatch '^── (?<Title>PRs CREATED BY ME|PRs TO REVIEW) ─*$') {
                # Rebuild the rule at the current width instead of wrapping a retained wider rule.
                $section=if ($Matches.Title -ceq 'PRs CREATED BY ME') { 'Created' } else { 'ReviewRequested' }
                $line=(Format-AzDOOutput -Section $section -SectionWidth $width -Theme $Theme).TrimStart([char[]]"`r`n")
            }
            $builder=[Text.StringBuilder]::new()
            $style=''
            $cells=0
            $characterOffset=0
            $rowStart=0
            foreach ($token in [regex]::Matches($line,'\x1b\[[0-9;]*m|[^\x1b]+')) {
                # Culture-sensitive comparisons can treat ESC as an ignorable character.
                if ($token.Value.StartsWith([string]$esc,[StringComparison]::Ordinal)) {
                    if ($token.Value -in "$esc[0m","$esc[m") { $style='' } else { $style+=$token.Value }
                    [void]$builder.Append($token.Value)
                    continue
                }
                $elements=[Globalization.StringInfo]::GetTextElementEnumerator($token.Value)
                while ($elements.MoveNext()) {
                    $element=$elements.GetTextElement()
                    $elementWidth=if ($element.Length -eq 1 -and [int][char]$element[0] -lt 128) { 1 } else { Get-AzDOTextElementWidth $element }
                    if ($cells -gt 0 -and $cells+$elementWidth -gt $width) {
                        [pscustomobject]@{Text="$builder$esc[0m"; SourceLine=$sourceLine; CharacterOffset=$rowStart}
                        [void]$builder.Clear()
                        [void]$builder.Append($style)
                        $rowStart=$characterOffset
                        $cells=0
                    }
                    if ($elementWidth -le $width) { [void]$builder.Append($element) }
                    $cells+=$elementWidth
                    $characterOffset+=$element.Length
                }
            }
            [pscustomobject]@{Text="$builder$esc[0m"; SourceLine=$sourceLine; CharacterOffset=$rowStart}
            $sourceLine++
        }
    }
}

function Get-AzDOWatchAnchorOffset {
    param([object[]]$Rows, [int]$SourceLine, [int]$CharacterOffset)

    $offset=0
    for ($index=0; $index -lt $Rows.Count; $index++) {
        if ($Rows[$index].SourceLine -gt $SourceLine) { break }
        if ($Rows[$index].SourceLine -eq $SourceLine -and $Rows[$index].CharacterOffset -le $CharacterOffset) {
            $offset=$index
        }
    }
    $offset
}

function Get-AzDOWatchOffset {
    param([int]$Offset, [ConsoleKey]$Key, [int]$RowCount, [int]$Height, [ConsoleModifiers]$Modifiers=0)

    $step=[math]::Max(1,$Height-1)
    $next=switch ($Key) {
        'UpArrow' { $Offset-1 }
        'DownArrow' { $Offset+1 }
        'PageUp' { $Offset-$step }
        'PageDown' { $Offset+$step }
        'Spacebar' { if ($Modifiers -band [ConsoleModifiers]::Shift) { $Offset-$step } else { $Offset+$step } }
        'Home' { 0 }
        'End' { $RowCount }
        default { $Offset }
    }
    [math]::Clamp($next,0,[math]::Max(0,$RowCount-[math]::Max(1,$Height)))
}

function Resolve-AzDOToolbarZones {
    param([object]$InputObject)

    if ($null -eq $InputObject) {
        return @{
            Left=@('Name','Updated','Next','Status')
            Center=@()
            Right=@('Position','Refresh','Quit')
        }
    }

    $zoneNames=@('Left','Center','Right')
    $itemNames=@('Name','Updated','Next','Refresh','Quit','Position','Status')
    $keys=if ($InputObject -is [Collections.IDictionary]) { @($InputObject.Keys) } else { @($InputObject.PSObject.Properties.Name) }
    if (@($keys | Where-Object { $_ -notin $zoneNames }).Count -gt 0) {
        throw 'Toolbar zones must be named left, center, or right.'
    }
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $zones=@{}
    foreach ($zone in $zoneNames) {
        $items=[Collections.Generic.List[string]]::new()
        foreach ($item in @(Get-AzDOObjectPropertyValue -InputObject $InputObject -PropertyName $zone)) {
            if ($null -eq $item) { continue }
            if ($item -isnot [string] -or $item -notin $itemNames) {
                throw 'Toolbar items must be Name, Updated, Next, Refresh, Quit, Position, or Status.'
            }
            if (-not $seen.Add($item)) { throw 'Each toolbar item may appear in only one zone, once.' }
            $items.Add($item)
        }
        $zones[$zone]=$items.ToArray()
    }
    if ($seen.Count -eq 0) { throw 'Assign at least one toolbar item to a zone.' }
    $zones
}

function Get-AzDOToolbarMinimumWidth {
    param([int]$LeftWidth, [int]$CenterWidth, [int]$RightWidth)

    $gap=2
    if ($CenterWidth -eq 0) {
        $minimum=$LeftWidth+$RightWidth
        if ($LeftWidth -gt 0 -and $RightWidth -gt 0) { $minimum+=$gap }
        return $minimum
    }
    $minimum=$CenterWidth
    if ($LeftWidth -gt 0) { $minimum=[math]::Max($minimum,$CenterWidth+2*($LeftWidth+$gap)) }
    if ($RightWidth -gt 0) { $minimum=[math]::Max($minimum,$CenterWidth+2*($RightWidth+$gap)-1) }
    $minimum
}

function Format-AzDOToolbarLine {
    param([object[]]$Segments, [int]$Width, [int]$Padding=1, [string]$Theme='Mocha')

    $style=Get-AzDOStyle -Theme $Theme
    $line=[Text.StringBuilder]::new($style.Reset)
    [void]$line.Append($style.HeaderBackground+(' '*$Padding))
    $length=0
    foreach ($segment in $Segments) {
        $background=if ($segment.Background) { $segment.Background } else { $style.HeaderBackground }
        [void]$line.Append($background+$segment.Color+$segment.Text+$style.Reset)
        $length+=$segment.Text.Length
    }
    [void]$line.Append($style.HeaderBackground+(' '*([math]::Max(0,$Width-$length)+$Padding))+$style.Reset+$style.ClearLine)
    $line.ToString()
}

function Format-AzDOWatchToolbar {
    param(
        [int]$Width,
        [Parameter(Mandatory)][hashtable]$ToolbarZones,
        [datetime]$LastRefresh,
        [int]$RemainingSeconds,
        [string]$RefreshKeyDisplay='r',
        [string]$PositionText,
        [string]$StatusText,
        [string]$SpinnerFrame='⠋',
        [string]$Theme='Mocha'
    )

    $outerWidth=[math]::Max(1,$Width)
    $padding=if ($outerWidth -ge 3) { 1 } else { 0 }
    $width=$outerWidth-2*$padding
    $style=Get-AzDOStyle -Theme $Theme
    $items=@{
        Name=@(@{Text='PR-ospector';Color=$style.HeaderName;Background=$style.HeaderNameBackground})
        Quit=@(@{Text='[';Color=$style.HeaderLabel},@{Text='q';Color=$style.Purple},@{Text=']uit';Color=$style.HeaderLabel})
    }
    if (-not [string]::IsNullOrEmpty($StatusText)) {
        $items.Status=@(@{Text="$StatusText ";Color=$style.HeaderLabel},@{Text=$SpinnerFrame;Color=$style.HeaderValue})
    } else {
        $remaining=[TimeSpan]::FromSeconds([math]::Max(0,$RemainingSeconds))
        $remainingText=if ($remaining.TotalHours -ge 1) { $remaining.ToString('hh\:mm\:ss') } else { $remaining.ToString('mm\:ss') }
        $items.Updated=@(@{Text='Updated: ';Color=$style.HeaderLabel},@{Text=$LastRefresh.ToString('hh:mm:ss tt');Color=$style.HeaderValue})
        $items.Next=@(@{Text='Next: ';Color=$style.HeaderLabel},@{Text=$remainingText;Color=$style.HeaderCountdown})
        $items.Refresh=@(@{Text='[';Color=$style.HeaderLabel},@{Text=$RefreshKeyDisplay;Color=$style.Purple},@{Text=']efresh';Color=$style.HeaderLabel})
        $items.Position=@(@{Text=$PositionText;Color=$style.HeaderValue;Background=$style.HeaderPositionBackground})
    }

    $zoneNames=@('Left','Center','Right')
    $blocks=@{}
    foreach ($zone in $zoneNames) {
        $segments=[Collections.Generic.List[object]]::new()
        $length=0
        foreach ($item in $ToolbarZones[$zone]) {
            if (-not $items.ContainsKey($item)) { continue }
            if ($segments.Count -gt 0) {
                $segments.Add(@{Text='  ';Color=$style.HeaderLabel})
                $length+=2
            }
            foreach ($part in $items[$item]) { $segments.Add($part); $length+=$part.Text.Length }
        }
        $blocks[$zone]=[pscustomobject]@{Segments=$segments.ToArray();Length=$length}
    }
    $minimumWidth=Get-AzDOToolbarMinimumWidth -LeftWidth $blocks.Left.Length -CenterWidth $blocks.Center.Length -RightWidth $blocks.Right.Length
    $partitions=[Collections.Generic.List[object]]::new()
    if ($width -ge $minimumWidth) {
        $partitions.Add($zoneNames)
    } else {
        foreach ($split in @(
            @{First=@('Left','Center');Second=@('Right')}
            @{First=@('Left');Second=@('Center','Right')}
            @{First=@('Left','Right');Second=@('Center')}
        )) {
            $fits=$true
            foreach ($zones in @($split.First,$split.Second)) {
                $lengths=@{}
                foreach ($zone in $zoneNames) { $lengths[$zone]=if ($zone -in $zones) { $blocks[$zone].Length } else { 0 } }
                $needed=Get-AzDOToolbarMinimumWidth -LeftWidth $lengths.Left -CenterWidth $lengths.Center -RightWidth $lengths.Right
                if ($needed -gt $width) { $fits=$false; break }
            }
            if ($fits) { $partitions.Add($split.First); $partitions.Add($split.Second); break }
        }
    }

    $lines=[Collections.Generic.List[string]]::new()
    if ($partitions.Count -gt 0) {
        foreach ($zones in $partitions) {
            $segments=[Collections.Generic.List[object]]::new()
            $column=0
            foreach ($zone in $zoneNames) {
                if ($zone -notin $zones -or $blocks[$zone].Length -eq 0) { continue }
                $start=switch ($zone) {
                    Left { 0 }
                    Center { [int][math]::Floor(($width-$blocks.Center.Length)/2) }
                    Right { $width-$blocks.Right.Length }
                }
                if ($start -gt $column) { $segments.Add(@{Text=(' '*($start-$column));Color=$style.HeaderLabel}) }
                foreach ($part in $blocks[$zone].Segments) { $segments.Add($part) }
                $column=$start+$blocks[$zone].Length
            }
            $lines.Add((Format-AzDOToolbarLine -Segments $segments.ToArray() -Width $width -Padding $padding -Theme $Theme))
        }
    }

    # If individual zones cannot fit, retain every item in compact reading order across two rows.
    $compact=[Collections.Generic.List[object]]::new()
    $compactLength=0
    foreach ($zone in $zoneNames) {
        if ($blocks[$zone].Length -eq 0) { continue }
        if ($compact.Count -gt 0) { $compact.Add(@{Text=' | ';Color=$style.HeaderLabel}); $compactLength+=3 }
        foreach ($part in $blocks[$zone].Segments) { $compact.Add($part); $compactLength+=$part.Text.Length }
    }
    $minimumWrappedWidth=[int][math]::Ceiling($compactLength/2)
    $notice=$false
    if ($lines.Count -eq 0) {
        if ($compactLength -gt 2*$width) {
            $notice=$true
            $text="Need $($minimumWrappedWidth+2*$padding+1) cols"
            $compact.Clear()
            $compact.Add(@{Text=$text.Substring(0,[math]::Min($text.Length,2*$width));Color=$style.HeaderLabel})
        }
        $segments=[Collections.Generic.List[object]]::new()
        $column=0
        foreach ($part in $compact) {
            $offset=0
            while ($offset -lt $part.Text.Length) {
                if ($column -eq $width) {
                    $lines.Add((Format-AzDOToolbarLine -Segments $segments.ToArray() -Width $width -Padding $padding -Theme $Theme))
                    $segments.Clear(); $column=0
                }
                $length=[math]::Min($width-$column,$part.Text.Length-$offset)
                $segments.Add(@{Text=$part.Text.Substring($offset,$length);Color=$part.Color;Background=$part.Background})
                $offset+=$length; $column+=$length
            }
        }
        $lines.Add((Format-AzDOToolbarLine -Segments $segments.ToArray() -Width $width -Padding $padding -Theme $Theme))
    }
    $rowCount=$lines.Count
    if ($rowCount -eq 1) { $lines.Add("$($style.Reset)$($style.ClearLine)") }
    [pscustomobject]@{
        Lines=$lines.ToArray();RowCount=$rowCount;MinimumWidth=($minimumWidth+2*$padding)
        MinimumWrappedWidth=($minimumWrappedWidth+2*$padding);IsNotice=$notice
    }
}

function Format-AzDOWatchToolbarDisplay {
    param([object]$Frame, [int]$Height, [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom')

    $layout=Get-AzDOWatchLayout -Height $Height -ToolbarPosition $ToolbarPosition
    $firstRow=$layout.ToolbarRow
    $secondRow=$layout.OverflowRow
    if ($ToolbarPosition -eq 'Bottom' -and $Frame.RowCount -gt 1) {
        $firstRow=$layout.OverflowRow; $secondRow=$layout.ToolbarRow
    }
    $esc=[char]27
    $display="${esc}7$esc[$($firstRow+1);1H$($Frame.Lines[0])"
    if ($secondRow -ne $firstRow) { $display+="$esc[$($secondRow+1);1H$($Frame.Lines[1])" }
    "$display${esc}8"
}

function Get-AzDOWatchLayout {
    param([int]$Height, [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom')

    $height=[math]::Max(1,$Height)
    $bottom=$ToolbarPosition -eq 'Bottom'
    $reservedRows=if ($bottom) { 2 } else { 3 }
    [pscustomobject]@{
        BodyTop=$(if ($bottom) { 0 } else { 2 })
        BodyHeight=[math]::Max(0,$height-$reservedRows)
        ToolbarRow=$(if ($bottom) { $height-1 } else { 0 })
        OverflowRow=$(if ($bottom) { [math]::Max(0,$height-2) } else { [math]::Min(1,[math]::Max(0,$height-2)) })
    }
}

function Format-AzDOWatchBody {
    param([object[]]$Rows, [int]$Offset, [int]$Height, [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom')

    $esc=[char]27
    $body=[Text.StringBuilder]::new()
    $layout=Get-AzDOWatchLayout -Height $Height -ToolbarPosition $ToolbarPosition
    # Keep content out of the toolbar rows; all rendered lines leave the final column unused.
    for ($bodyRow=0; $bodyRow -lt $layout.BodyHeight; $bodyRow++) {
        $row=$layout.BodyTop+$bodyRow
        $index=$Offset+$bodyRow
        $text=if ($index -lt $Rows.Count) { $Rows[$index].Text } else { '' }
        [void]$body.Append("$esc[$($row+1);1H$esc[0m$text$esc[0K")
    }
    $body.ToString()
}

function Start-AzDOWatchSpinner {
    param(
        [PowerShell]$Fetch,
        [Threading.ManualResetEventSlim]$QuitSignal,
        [switch]$Quiet,
        [string]$StatusText='Refreshing...',
        [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom',
        [hashtable]$ToolbarZones,
        [string]$Theme='Mocha'
    )

    $zones=Resolve-AzDOToolbarZones -InputObject $ToolbarZones
    $Theme=(Get-AzDOTheme -Name $Theme).Name
    $paint={
        param($StopSignal,[bool]$SingleFrame,$Fetch,$QuitSignal,[bool]$Quiet,$StatusText,$ToolbarPosition,$ToolbarZones,$Theme)
        $frames=@('⠋','⠙','⠹','⠸','⠼','⠴','⠦','⠧','⠇','⠏')
        $index=0
        do {
            # The caller can be blocked in an HTTP request, so loading owns console input.
            if (-not $SingleFrame -and $null -ne $Fetch) {
                if (-not [Console]::IsInputRedirected) {
                    while ([Console]::KeyAvailable) {
                        if ([Console]::ReadKey($true).Key -eq [ConsoleKey]::Q) {
                            $QuitSignal.Set()
                            break
                        }
                    }
                }
                if ($QuitSignal.IsSet -and $Fetch.InvocationStateInfo.State -eq 'Running') {
                    $stopping=$Fetch.BeginStop($null,$null)
                    $Fetch.EndStop($stopping)
                    break
                }
            }
            try {
                if (-not $Quiet) {
                    $frame=Format-AzDOWatchToolbar -Width ([math]::Max(1,[Console]::WindowWidth-1)) -ToolbarZones $ToolbarZones -StatusText $StatusText -SpinnerFrame $frames[$index] -Theme $Theme
                    [Console]::Write((Format-AzDOWatchToolbarDisplay -Frame $frame -Height ([Console]::WindowHeight) -ToolbarPosition $ToolbarPosition))
                }
            } catch { $Quiet=$true }
            $index=($index+1)%$frames.Count
            if ($SingleFrame) { break }
        } while (-not $StopSignal.Wait(80))
    }
    if (-not $Quiet) { & $paint $null $true $null $null $false $StatusText $ToolbarPosition $zones $Theme }

    $stopSignal=[Threading.ManualResetEventSlim]::new($false)
    $sessionState=[Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($name in @('Get-AzDOTheme','Get-AzDOStyle','Get-AzDOWatchLayout','Get-AzDOToolbarMinimumWidth','Format-AzDOToolbarLine','Format-AzDOWatchToolbar','Format-AzDOWatchToolbarDisplay')) {
        $definition=(Get-Item -LiteralPath "Function:\$name").Definition
        $sessionState.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new($name,$definition))
    }
    $runner=[PowerShell]::Create($sessionState)
    # Share the same formatter with animation without moving retrieval out of the caller's runspace.
    [void]$runner.AddScript($paint.ToString()).AddArgument($stopSignal).AddArgument($false).
        AddArgument($Fetch).AddArgument($QuitSignal).AddArgument([bool]$Quiet).
        AddArgument($StatusText).AddArgument($ToolbarPosition).AddArgument($zones).AddArgument($Theme)
    try {
        $handle=$runner.BeginInvoke()
        [pscustomobject]@{
            Runner=$runner; Handle=$handle; StopSignal=$stopSignal
            ToolbarPosition=$ToolbarPosition; Visible=(-not $Quiet)
        }
    } catch {
        $runner.Dispose()
        $stopSignal.Dispose()
        # The initial loading message remains useful if animation cannot start.
    }
}
function Stop-AzDOWatchSpinner {
    param([object]$Spinner)

    if ($null -eq $Spinner) { return }
    try {
        $Spinner.StopSignal.Set()
        $null=$Spinner.Runner.EndInvoke($Spinner.Handle)
    } catch [Management.Automation.PipelineStoppedException] {
    } finally {
        try {
            if ($Spinner.Visible) {
                # Clear both reserved rows only after the worker can no longer repaint them.
                $style=Get-AzDOStyle
                $blank=[pscustomobject]@{Lines=@("$($style.Reset)$($style.ClearLine)","$($style.Reset)$($style.ClearLine)");RowCount=1}
                [Console]::Write((Format-AzDOWatchToolbarDisplay -Frame $blank -Height ([Console]::WindowHeight) -ToolbarPosition $Spinner.ToolbarPosition))
            }
        } catch {
        }
        $Spinner.Runner.Dispose()
        $Spinner.StopSignal.Dispose()
    }
}

function Get-AzDOWatchSnapshot {
    param(
        [hashtable]$PullParameters,
        [switch]$ShowProgress,
        [string]$StatusText='Refreshing...',
        [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom',
        [hashtable]$ToolbarZones,
        [string]$Theme='Mocha'
    )

    $spinner=$null
    $quitSignal=[Threading.ManualResetEventSlim]::new($false)
    # A stoppable nested invocation preserves caller-scoped modules, functions, and credentials.
    $fetch=[PowerShell]::Create([Management.Automation.RunspaceMode]::CurrentRunspace)
    try {
        $fetchParameters=$PullParameters.Clone()
        $fetchParameters.Theme=$Theme
        [void]$fetch.AddScript({ param($PullParameters) Get-AzDOPulls @PullParameters -Unwrapped *>&1 }).AddArgument($fetchParameters)
        $spinner=Start-AzDOWatchSpinner -Fetch $fetch -QuitSignal $quitSignal -Quiet:(!$ShowProgress) -StatusText $StatusText -ToolbarPosition $ToolbarPosition -ToolbarZones $ToolbarZones -Theme $Theme
        if (-not $quitSignal.IsSet) { $records=$fetch.Invoke() }
    } catch {
        if (-not $quitSignal.IsSet) { throw }
    } finally {
        try {
            if ($null -ne $spinner) { Stop-AzDOWatchSpinner -Spinner $spinner }
        } finally {
            $fetch.Dispose()
            $quitRequested=$quitSignal.IsSet
            $quitSignal.Dispose()
        }
    }
    if ($quitRequested) { return }
    $output=@($records | ForEach-Object {
        if ($_ -is [Management.Automation.InformationRecord] -and
            ([string]$_.MessageData).StartsWith("Skipping organization '",[StringComparison]::Ordinal)) { return }
        if ($_ -is [Management.Automation.WarningRecord]) { "WARNING: $_" }
        elseif ($_ -is [Management.Automation.ErrorRecord]) { "ERROR: $_" }
        else { [string]$_ }
    })
    [pscustomobject]@{Output=[string[]]$output; LastRefresh=Get-Date}
}

function Read-AzDOWatchKey {
    if ([Console]::KeyAvailable) { [Console]::ReadKey($true) }
}

function Write-AzDOWatchHeader {
    param(
        [datetime]$LastRefresh,
        [datetime]$NextRefresh,
        [string]$RefreshKeyDisplay,
        [string]$PositionText,
        [ValidateSet('Top','Bottom')][string]$ToolbarPosition='Bottom',
        [hashtable]$ToolbarZones,
        [string]$Theme='Mocha'
    )

    $width=Get-AzDOConsoleWidth
    $height=[Console]::WindowHeight
    $remaining=[int][math]::Ceiling(($NextRefresh-(Get-Date)).TotalSeconds)
    $zones=Resolve-AzDOToolbarZones -InputObject $ToolbarZones
    $frame=Format-AzDOWatchToolbar -Width ([math]::Max(1,$width-1)) -ToolbarZones $zones -LastRefresh $LastRefresh -RemainingSeconds $remaining -RefreshKeyDisplay $RefreshKeyDisplay -PositionText $PositionText -Theme $Theme
    try {
        [Console]::Write((Format-AzDOWatchToolbarDisplay -Frame $frame -Height $height -ToolbarPosition $ToolbarPosition))
    } catch {
        if ($width -ne (Get-AzDOConsoleWidth) -or $height -ne [Console]::WindowHeight) { return }
        throw "Unable to update the watch toolbar: $($_.Exception.Message)"
    }
}
function Invoke-AzDOWatch {
    [CmdletBinding(DefaultParameterSetName='ConfigPath')]
    param(
        [Parameter(ParameterSetName='ConfigPath')]
        [string]$ConfigPath,

        [Parameter(Mandatory=$true,ParameterSetName='Direct')]
        [string]$Org,

        [Parameter(ParameterSetName='Direct')]
        [string]$Pat,

        [ValidateSet('Created','ReviewRequested','Both')]
        [string]$View='Both',

        [ValidateSet('active','completed','abandoned','all')]
        [string]$Status='active',

        [ValidateSet('Pending','All')]
        [string]$ReviewState='Pending',

        [ValidateSet('Configured','Discover')]
        [string]$Mode='Configured',

        [int]$RefreshSeconds,

        [string]$RefreshKey,

        [ValidateSet('Top','Bottom')]
        [string]$ToolbarPosition='Bottom',

        [hashtable]$ToolbarZones,

        [ValidateSet('Mocha','QuietSlate','LualineBlocks')]
        [string]$Theme='Mocha',

        [Parameter(ParameterSetName='Direct')]
        [object[]]$Groups=@()
    )

    if ($Mode -eq 'Discover') {
        throw "Watch mode does not support -Mode Discover because Discover can update YAML config. Run Discover as a one-shot command first."
    }

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw "Watch mode requires an interactive console because it reads keys and updates the countdown in place."
    }

    if ($PSCmdlet.ParameterSetName -eq 'ConfigPath' -and [string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = $script:ConfigPath
    }

    if ($PSBoundParameters.ContainsKey('RefreshSeconds') -and $RefreshSeconds -le 0) {
        throw "-RefreshSeconds must be a positive integer."
    }

    if ($PSBoundParameters.ContainsKey('RefreshKey') -and [string]::IsNullOrWhiteSpace($RefreshKey)) {
        throw "-RefreshKey must be a non-empty key name or single character."
    }

    $refreshSecondsValue=600
    $refreshKeyValue='r'
    $toolbarZonesValue=$null

    if ($PSCmdlet.ParameterSetName -ne 'Direct') {
        $configuration=Read-AzDOConfig -ConfigPath $ConfigPath
        $watchConfig=Get-AzDOObjectPropertyValue -InputObject $configuration -PropertyName 'watch'
        if (-not $PSBoundParameters.ContainsKey('Theme')) {
            $configuredTheme=Get-AzDOObjectPropertyValue -InputObject $configuration -PropertyName 'theme'
            if ($null -ne $configuredTheme) {
                if ($configuredTheme -isnot [string]) { throw 'theme must be Mocha, QuietSlate, or LualineBlocks.' }
                $Theme=(Get-AzDOTheme -Name $configuredTheme).Name
            }
        }

        if ($null -ne $watchConfig) {
            $configuredSeconds=Get-AzDOObjectPropertyValue -InputObject $watchConfig -PropertyName 'refreshSeconds'
            $configuredKey=Get-AzDOObjectPropertyValue -InputObject $watchConfig -PropertyName 'refreshKey'
            $configuredPosition=Get-AzDOObjectPropertyValue -InputObject $watchConfig -PropertyName 'toolbarPosition'
            $toolbarZonesValue=Get-AzDOObjectPropertyValue -InputObject $watchConfig -PropertyName 'toolbar'

            if ($null -ne $configuredSeconds) {
                try { $refreshSecondsValue=[int]$configuredSeconds } catch { throw "watch.refreshSeconds must be a positive integer." }
            }

            if ($null -ne $configuredKey) { $refreshKeyValue=[string]$configuredKey }
            if ($null -ne $configuredPosition -and -not $PSBoundParameters.ContainsKey('ToolbarPosition')) {
                if ($configuredPosition -isnot [string] -or $configuredPosition -notin 'Top','Bottom') {
                    throw 'watch.toolbarPosition must be Top or Bottom.'
                }
                $ToolbarPosition=$configuredPosition
            }
        }
    }

    if ($RefreshSeconds -gt 0) { $refreshSecondsValue=$RefreshSeconds }
    if ($PSBoundParameters.ContainsKey('ToolbarZones')) { $toolbarZonesValue=$ToolbarZones }
    $toolbarZonesValue=Resolve-AzDOToolbarZones -InputObject $toolbarZonesValue
    if (-not [string]::IsNullOrWhiteSpace($RefreshKey)) { $refreshKeyValue=$RefreshKey }
    if ($refreshSecondsValue -le 0) { throw "watch.refreshSeconds must be a positive integer." }

    $refreshKeyValue=[string]$refreshKeyValue
    $refreshKeyResolved=Resolve-AzDOConsoleKey -KeySpec $refreshKeyValue -SettingName 'watch.refreshKey'

    $pullParameters=@{}

    foreach ($entry in $PSBoundParameters.GetEnumerator()) {
        if ($entry.Key -notin 'RefreshSeconds','RefreshKey','ToolbarPosition','ToolbarZones') { $pullParameters[$entry.Key]=$entry.Value }
    }
    $pullParameters.Theme=$Theme

    if ($PSCmdlet.ParameterSetName -eq 'ConfigPath') { $pullParameters.ConfigPath=$ConfigPath }

    $cursorVisibility=$null
    $windowTitle=$null
    $alternateScreen=$false
    $consoleOutputEncoding=$null
    $esc=[char]27

    try {
        $consoleOutputEncoding=[Console]::OutputEncoding
        if ($consoleOutputEncoding.CodePage -ne 65001) {
            [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
        }
        try {
            $cursorVisibility=[Console]::CursorVisible
            [Console]::CursorVisible=$false
        } catch {
        }

        try {
            $windowTitle=$Host.UI.RawUI.WindowTitle
            $Host.UI.RawUI.WindowTitle='PR-ospector'
        } catch {
        }

        [Console]::Write("$esc[?1049h$esc[2J$esc[H")
        $alternateScreen=$true
        $snapshot=Get-AzDOWatchSnapshot -PullParameters $pullParameters -ShowProgress -StatusText 'Loading...' -ToolbarPosition $ToolbarPosition -ToolbarZones $toolbarZonesValue -Theme $Theme
        if ($null -eq $snapshot) { return }
        $nextRefresh=$snapshot.LastRefresh.AddSeconds($refreshSecondsValue)
        $pending=$null
        $rows=@()
        $offset=0
        $previousWidth=0
        $previousHeight=0
        $redraw=$true
        $manualRefresh=$false

        while ($true) {
            if ($manualRefresh -or (Get-Date) -ge $nextRefresh) {
                $incoming=Get-AzDOWatchSnapshot -PullParameters $pullParameters -ShowProgress -ToolbarPosition $ToolbarPosition -ToolbarZones $toolbarZonesValue -Theme $Theme
                if ($null -eq $incoming) { return }
                $nextRefresh=$incoming.LastRefresh.AddSeconds($refreshSecondsValue)
                if ($manualRefresh -or $offset -eq 0) {
                    $snapshot=$incoming
                    $pending=$null
                    $offset=0
                    $previousWidth=0
                } else { $pending=$incoming }
                $manualRefresh=$false
            }

            $width=Get-AzDOConsoleWidth
            $height=[math]::Max(1,[Console]::WindowHeight)
            $layout=Get-AzDOWatchLayout -Height $height -ToolbarPosition $ToolbarPosition
            $bodyHeight=$layout.BodyHeight
            if ($width -ne $previousWidth -or $height -ne $previousHeight) {
                if ($width -ne $previousWidth) {
                    $anchor=if ($rows.Count -gt 0) { $rows[$offset] } else { $null }
                    $rows=@(ConvertTo-AzDOWatchLines -Output $snapshot.Output -Width ([math]::Max(1,$width-1)) -Theme $Theme)
                    if ($null -ne $anchor) {
                        $offset=Get-AzDOWatchAnchorOffset -Rows $rows -SourceLine $anchor.SourceLine -CharacterOffset $anchor.CharacterOffset
                    }
                }
                $offset=Get-AzDOWatchOffset -Offset $offset -Key NoName -RowCount $rows.Count -Height $bodyHeight
                $previousWidth=$width
                $previousHeight=$height
                $redraw=$true
            }

            if ($redraw) {
                [Console]::Write("$esc[2J$esc[H")
                [Console]::Write((Format-AzDOWatchBody -Rows $rows -Offset $offset -Height $height -ToolbarPosition $ToolbarPosition))
                $redraw=$false
            }
            $position=if ($bodyHeight -eq 0 -or $width -lt 3) { 'Enlarge window to view PRs' } else {
                $lineDigits=$rows.Count.ToString().Length
                $firstLineNumber=([math]::Min($rows.Count,$offset+1)).ToString("D$lineDigits")
                $lastLineNumber=([math]::Min($rows.Count,$offset+$bodyHeight)).ToString("D$lineDigits")
                "$firstLineNumber-$lastLineNumber/$($rows.Count)"
            }
            if ($null -ne $pending) { $position+=' | new results: Home or refresh' }
            if ($height -lt 4 -or $width -lt 12) {
                $notice=@(ConvertTo-AzDOWatchLines -Output @('Enlarge window to view PRs; q: quit') -Width ([math]::Max(1,$width-1)))
                [Console]::Write("$esc[$($layout.ToolbarRow+1);1H$($notice[0].Text)$esc[0K")
            } else {
                Write-AzDOWatchHeader -LastRefresh $snapshot.LastRefresh -NextRefresh $nextRefresh -RefreshKeyDisplay $refreshKeyValue -PositionText $position -ToolbarPosition $ToolbarPosition -ToolbarZones $toolbarZonesValue -Theme $Theme
            }

            while ($null -ne ($key=Read-AzDOWatchKey)) {
                if ($key.Key -eq [ConsoleKey]::Q) { return }
                if ($key.Key -eq $refreshKeyResolved) { $manualRefresh=$true; break }
                $nextOffset=Get-AzDOWatchOffset -Offset $offset -Key $key.Key -Modifiers $key.Modifiers -RowCount $rows.Count -Height $bodyHeight
                if ($nextOffset -ne $offset) { $offset=$nextOffset; $redraw=$true }
                if ($offset -eq 0 -and $null -ne $pending) {
                    $snapshot=$pending
                    $pending=$null
                    $previousWidth=0
                    $rows=@()
                    $redraw=$true
                    break
                }
            }
            Start-Sleep -Milliseconds 100
        }
    } finally {
        if ($alternateScreen) { [Console]::Write("$esc[0m$esc[?1049l") }
        if ($null -ne $cursorVisibility) {
            try {
                [Console]::CursorVisible=$cursorVisibility
            } catch {
            }
        }

        if ($null -ne $windowTitle) {
            try {
                $Host.UI.RawUI.WindowTitle=$windowTitle
            } catch {
            }
        }
        if ($null -ne $consoleOutputEncoding) { [Console]::OutputEncoding=$consoleOutputEncoding }
    }
}

function Resolve-AzDOPat {
    param(
        [object]$PatSpec,
        [string]$OrganizationName
    )

    if ($PatSpec -is [string] -and -not [string]::IsNullOrWhiteSpace($PatSpec)) {
        if ($PatSpec -match '^(?:\$env:|env:)(.+)$') {
            $PatSpec=[pscustomobject]@{ env = $Matches[1] }
        } else {
            return $PatSpec
        }
    }

    if ($PatSpec.value) { return $PatSpec.value }

    if ($PatSpec.env) {
        $token=[Environment]::GetEnvironmentVariable($PatSpec.env)

        if ([string]::IsNullOrWhiteSpace($token)) {
            throw "PAT environment variable '$($PatSpec.env)' was not found or was empty for organization '$OrganizationName'."
        }

        return $token
    }

    throw "No PAT was provided for organization '$OrganizationName'. Supply -Pat or configure pat."
}

function Invoke-AzDOGet {
    param(
        [string]$Uri,
        [hashtable]$Headers
    )

    Invoke-RestMethod -Uri $Uri -Headers $Headers -Method Get
}

function Resolve-AzDOReviewerGroups {
    param(
        [string]$OrganizationName,
        [hashtable]$Headers,
        [object[]]$ConfiguredGroups
    )

    $resolved=[System.Collections.Generic.List[object]]::new()

    foreach ($group in @($ConfiguredGroups)) {
        $groupName=[string]$group

        if ([string]::IsNullOrWhiteSpace($groupName)) { continue }

        $identityMatches=@(
            (Invoke-AzDOGet -Uri "https://vssps.dev.azure.com/$OrganizationName/_apis/identities?searchFilter=General&filterValue=$([Uri]::EscapeDataString($groupName))&queryMembership=None&api-version=7.1-preview.1" -Headers $Headers).value
        )

        $needle=Get-AzDOComparable $groupName
        $best=$null

        foreach ($match in $identityMatches) {
            $candidates=@(
                Get-AzDOComparable $match.providerDisplayName
                Get-AzDOComparable $match.customDisplayName
                Get-AzDOComparable (Get-AzDOIdentityPropertyValue $match 'Account')
                Get-AzDOComparable (Get-AzDOIdentityPropertyValue $match 'Mail')
            ) | Where-Object {$_}

            if ($candidates -contains $needle) {
                $best=$match
                break
            }
        }

        if ($null -eq $best -and $identityMatches.Count -gt 0) {
            $best=$identityMatches[0]
        }

        if ($null -eq $best) {
            Write-Information "Configured group '$groupName' could not be resolved in organization '$OrganizationName'. Group review matching will fall back to generic reviewer data only."
            $resolved.Add([pscustomobject]@{
                Name = $groupName;
                Id = $null
            }) | Out-Null
            continue
        }

        $resolved.Add([pscustomobject]@{
            Name = $groupName;
            Id = $best.id
        }) | Out-Null
    }

    $resolved.ToArray()
}

function New-AzDORecord {
    param(
        [string]$OrganizationName,
        [string]$ProjectName,
        [object]$PullRequest,
        [string]$View
    )

    $repo=[Uri]::EscapeDataString($PullRequest.repository.name)
    $projectPath=[Uri]::EscapeDataString($ProjectName)
    $url="https://dev.azure.com/$OrganizationName/$projectPath/_git/$repo/pullrequest/$($PullRequest.pullRequestId)"

    [pscustomobject]@{
        PullRequestId=$PullRequest.pullRequestId;
        Title=$PullRequest.title;
        CreatedBy=$PullRequest.createdBy.displayName;
        CreationDate=ConvertTo-AzDOLocalDateTime $PullRequest.creationDate;
        PRUrl=$url;
        View=$View;
        ReviewStatus=$null;
        ReviewerVote=$null
    }
}

function Get-AzDOReviewerVote {
    param([object]$Reviewer)

    if ($null -eq $Reviewer) { return $null }

    $voteProperty=$Reviewer.PSObject.Properties['vote']

    if ($null -ne $voteProperty -and $null -ne $voteProperty.Value) {
        return [int]$voteProperty.Value
    }

    $votes=@(
        @($Reviewer.votedFor) |
            ForEach-Object {
                $memberVoteProperty=$_.PSObject.Properties['vote']

                if ($null -ne $memberVoteProperty -and $null -ne $memberVoteProperty.Value) {
                    [int]$memberVoteProperty.Value
                }
            } |
            Where-Object { $null -ne $_ }
    )

    if ($votes.Count -eq 0) { return $null }

    $nonZeroVote=@($votes | Where-Object { $_ -ne 0 } | Select-Object -First 1)

    if ($nonZeroVote.Count -gt 0) { return [int]$nonZeroVote[0] }

    if ($votes -contains 0) { return 0 }

    $votes[0]
}

function Get-AzDOReviewerStatus {
    param([object]$Reviewer)

    if ($null -eq $Reviewer) {
        return [pscustomobject]@{
            Status = 'Unknown';
            Vote = $null;
            IsActionable = $false
        }
    }

    $vote=Get-AzDOReviewerVote -Reviewer $Reviewer
    $candidates=@($Reviewer) + @($Reviewer.votedFor)
    $hasDeclined=$false
    $isFlagged=$false
    $isReapprove=$false

    foreach ($candidate in @($candidates | Where-Object { $null -ne $_ })) {
        if ($candidate.hasDeclined -eq $true) { $hasDeclined=$true }
        if ($candidate.isFlagged -eq $true) { $isFlagged=$true }
        if ($candidate.isReapprove -eq $true) { $isReapprove=$true }
    }

    $status=switch ($vote) {
        { $hasDeclined } { 'Declined'; break }
        { $_ -eq $null -or $_ -eq 0 } { 'Review Needed'; break }
        -5 { 'Waiting for author'; break }
        -10 { 'Rejected'; break }
        5 {
            if ($isReapprove -or $isFlagged) { 'Re-review Needed' } else { 'Approved with suggestions' }
            break
        }
        10 {
            if ($isReapprove -or $isFlagged) { 'Re-review Needed' } else { 'Approved' }
            break
        }
        default { "Vote $vote" }
    }

    [pscustomobject]@{
        Status = $status;
        Vote = $vote;
        IsActionable = $status -in @('Review Needed','Waiting for author','Re-review Needed')
    }
}

function Get-AzDOPullRequestReviewStatus {
    param(
        [object]$PullRequest,
        [object]$AuthenticatedUser
    )

    if ($PullRequest.isDraft -eq $true) {
        return [pscustomobject]@{
            Status = 'Draft';
            Vote = $null
        }
    }

    $reviewers=@(
        @($PullRequest.reviewers) |
            Where-Object {
                $_ -and
                $_.id -and
                (-not $AuthenticatedUser.Id -or [string]$_.id -ne [string]$AuthenticatedUser.Id)
            }
    )

    if ($reviewers.Count -eq 0) {
        return [pscustomobject]@{
            Status = 'No reviewers';
            Vote = $null
        }
    }

    $statusNames=@($reviewers | ForEach-Object { (Get-AzDOReviewerStatus -Reviewer $_).Status })

    $aggregate=switch ($true) {
        { $statusNames -contains 'Rejected' } { 'Rejected'; break }
        { $statusNames -contains 'Re-review Needed' } { 'Re-review Needed'; break }
        { $statusNames -contains 'Waiting for author' } { 'Waiting for author'; break }
        { $statusNames -contains 'Review Needed' } { 'Review Needed'; break }
        { $statusNames -contains 'Approved with suggestions' } { 'Approved with suggestions'; break }
        { $statusNames -contains 'Approved' } { 'Approved'; break }
        { $statusNames -contains 'Declined' } { 'Declined'; break }
        default { ($statusNames | Select-Object -First 1) }
    }

    [pscustomobject]@{
        Status = $aggregate;
        Vote = $null
    }
}

function Get-AzDOCreatedRecords {
    param(
        [string]$OrganizationName,
        [string]$ProjectName,
        [hashtable]$Headers,
        [object]$AuthenticatedUser,
        [string]$Status
    )

    $results=[System.Collections.Generic.List[object]]::new()
    $uri="https://dev.azure.com/$OrganizationName/$([Uri]::EscapeDataString($ProjectName))/_apis/git/pullrequests?searchCriteria.status=$([Uri]::EscapeDataString($Status))&api-version=7.1&searchCriteria.creatorId=$([Uri]::EscapeDataString($AuthenticatedUser.Id))"

    foreach ($pr in @((Invoke-AzDOGet -Uri $uri -Headers $Headers).value)) {
        $record=New-AzDORecord -OrganizationName $OrganizationName -ProjectName $ProjectName -PullRequest $pr -View 'Created'
        $reviewStatus=Get-AzDOPullRequestReviewStatus -PullRequest $pr -AuthenticatedUser $AuthenticatedUser
        $record.ReviewStatus=$reviewStatus.Status
        $record.ReviewerVote=$reviewStatus.Vote
        $results.Add($record) | Out-Null
    }

    $results.ToArray()
}

function Get-AzDORequestedReviewRecords {
    param(
        [string]$OrganizationName,
        [string]$ProjectName,
        [hashtable]$Headers,
        [object]$AuthenticatedUser,
        [string]$Status,
        [object[]]$ResolvedGroups,
        [string]$ReviewState
    )

    $results=@{}
    $me=Get-AzDOComparable $AuthenticatedUser.Name

    $targets=@(
        if ($AuthenticatedUser.Id) {
            [pscustomobject]@{
                Id=$AuthenticatedUser.Id;
                Name=$AuthenticatedUser.Name;
                Kind='User'
            }
        }

        @($ResolvedGroups) | Where-Object Id | ForEach-Object {
            [pscustomobject]@{
                Id=$_.Id;
                Name=$_.Name;
                Kind='Group'
            }
        }
    )

    foreach ($target in $targets) {
        $uri="https://dev.azure.com/$OrganizationName/$([Uri]::EscapeDataString($ProjectName))/_apis/git/pullrequests?searchCriteria.status=$([Uri]::EscapeDataString($Status))&api-version=7.1&searchCriteria.reviewerId=$([Uri]::EscapeDataString($target.Id))"

        foreach ($pr in @((Invoke-AzDOGet -Uri $uri -Headers $Headers).value)) {
            $creatorId=[string]$pr.createdBy.id
            $creatorName=Get-AzDOComparable $pr.createdBy.displayName

            if (($AuthenticatedUser.Id -and $creatorId -eq $AuthenticatedUser.Id) -or ($me -and $creatorName -eq $me)) {
                continue
            }

            $matched=@($pr.reviewers) | Where-Object {$_.id -eq $target.Id} | Select-Object -First 1

            if (-not $matched) { continue }

            $reviewStatus=Get-AzDOReviewerStatus -Reviewer $matched

            if ($pr.isDraft -eq $true) {
                $reviewStatus=[pscustomobject]@{
                    Status = 'Draft';
                    Vote = $null;
                    IsActionable = $true
                }
            }

            if ($ReviewState -eq 'Pending' -and -not $reviewStatus.IsActionable) {
                continue
            }

            if ($results.ContainsKey($pr.pullRequestId)) { continue }

            $record=New-AzDORecord `
                -OrganizationName $OrganizationName `
                -ProjectName $ProjectName `
                -PullRequest $pr `
                -View 'ReviewRequested'

            $record.ReviewStatus=$reviewStatus.Status
            $record.ReviewerVote=$reviewStatus.Vote
            $results[$pr.pullRequestId]=$record
        }
    }

    @($results.Values | Sort-Object CreationDate -Descending)
}

function Get-AzDOProjectViewRecords {
    param(
        [string]$OrganizationName,
        [string]$ProjectName,
        [hashtable]$Headers,
        [object]$AuthenticatedUser,
        [string]$View,
        [string]$Status,
        [object[]]$ResolvedGroups,
        [string]$ReviewState
    )

    switch($View) {
        'Created' {
            @(Get-AzDOCreatedRecords -OrganizationName $OrganizationName -ProjectName $ProjectName -Headers $Headers -AuthenticatedUser $AuthenticatedUser -Status $Status)
        }

        'ReviewRequested' {
            @(Get-AzDORequestedReviewRecords -OrganizationName $OrganizationName -ProjectName $ProjectName -Headers $Headers -AuthenticatedUser $AuthenticatedUser -Status $Status -ResolvedGroups $ResolvedGroups -ReviewState $ReviewState)
        }

        'Both' {
            @(
                @(Get-AzDOCreatedRecords -OrganizationName $OrganizationName -ProjectName $ProjectName -Headers $Headers -AuthenticatedUser $AuthenticatedUser -Status $Status) +
                @(Get-AzDORequestedReviewRecords -OrganizationName $OrganizationName -ProjectName $ProjectName -Headers $Headers -AuthenticatedUser $AuthenticatedUser -Status $Status -ResolvedGroups $ResolvedGroups -ReviewState $ReviewState)
            )
        }
    }
}

function Get-AzDOProjectResult {
    param(
        [string]$OrganizationName,
        [object]$Project,
        [hashtable]$Headers,
        [object]$AuthenticatedUser,
        [string]$View,
        [string]$Status,
        [object[]]$ResolvedGroups,
        [string]$ReviewState
    )

    $start=Get-Date

    try{
        $records=@(
            Get-AzDOProjectViewRecords -OrganizationName $OrganizationName -ProjectName $Project.name -Headers $Headers -AuthenticatedUser $AuthenticatedUser -View $View -Status $Status -ResolvedGroups $ResolvedGroups -ReviewState $ReviewState
        )

        $end=Get-Date

        [pscustomobject]@{
            OrganizationName=$OrganizationName;
            ProjectName=$Project.name;
            Records=$records;
            ErrorMessage=$null;
            StartTime=$start;
            EndTime=$end;
            DurationSeconds=($end-$start).TotalSeconds
        }
    }catch{
        $end=Get-Date

        [pscustomobject]@{
            OrganizationName=$OrganizationName;
            ProjectName=$Project.name;
            Records=@();
            ErrorMessage=$_.Exception.Message;
            StartTime=$start;
            EndTime=$end;
            DurationSeconds=($end-$start).TotalSeconds
        }
    }
}

function Update-AzDOConfigFromDiscover {
    param(
        [string]$ConfigPath,
        [hashtable]$DiscoveredProjectsByOrganization
    )

    if ($DiscoveredProjectsByOrganization.Count -eq 0) { return $false }

    if (-not (Get-Command ConvertTo-Yaml -ErrorAction SilentlyContinue)) {
        throw "Discover mode YAML updates require ConvertTo-Yaml to be available in this PowerShell session."
    }

    $parsed=Read-AzDOConfig -ConfigPath $ConfigPath
    $orgs=if ($parsed.organizations) {@($parsed.organizations)} else {@($parsed)}
    $updated=$false

    foreach ($org in $orgs) {
        $name=if ($org.name) {[string]$org.name} else {[string]$org.org}

        if ([string]::IsNullOrWhiteSpace($name) -or -not $DiscoveredProjectsByOrganization.ContainsKey($name)) {
            continue
        }

        if ($null -ne $org.enabled -and -not [bool]$org.enabled) { continue }

        $existing=[string[]]@(@($org.projects) | Where-Object {-not [string]::IsNullOrWhiteSpace([string]$_)} | ForEach-Object {[string]$_})
        $incoming=[string[]]@(@($DiscoveredProjectsByOrganization[$name]) | Where-Object {-not [string]::IsNullOrWhiteSpace([string]$_)} | ForEach-Object {[string]$_})
        $merged=[string[]]@(@($existing+$incoming) | Sort-Object -Unique)

        if ((@($existing)-join "`n") -eq (@($merged)-join "`n")) { continue }

        $org.projects=$merged
        $updated=$true
    }

    if (-not $updated) { return $false }

    $ordered=@(
        foreach ($org in $orgs) {
            $o=[ordered]@{ name=if ($org.name) {$org.name} else {$org.org} }

            if ($null -ne $org.enabled) { $o.enabled=[bool]$org.enabled }

            if ($null -ne $org.pat) { $o.pat=$org.pat }

            if ($null -ne $org.groups) { $o.groups=[string[]]@(@($org.groups) | ForEach-Object {[string]$_}) }

            if ($null -ne $org.projects) {
                $o.projects=[string[]]@(@($org.projects) | ForEach-Object {[string]$_})
            }

            foreach ($k in $org.Keys | Where-Object {$_ -notin 'name','org','enabled','pat','groups','projects'}) {
                $o[$k]=$org[$k]
            }

            [pscustomobject]$o
        }
    )

    Set-Content -LiteralPath $ConfigPath -Value ([pscustomobject]@{ organizations=$ordered } | ConvertTo-Yaml)
    $true
}

function Get-AzDOPulls {
    [CmdletBinding(DefaultParameterSetName='ConfigPath')]
    param(
        [Parameter(ParameterSetName='ConfigPath')]
        [string]$ConfigPath,

        [Parameter(Mandatory=$true,ParameterSetName='Direct')]
        [string]$Org,

        [Parameter(ParameterSetName='Direct')]
        [string]$Pat,

        [ValidateSet('Created','ReviewRequested','Both')]
        [string]$View='Both',

        [ValidateSet('active','completed','abandoned','all')]
        [string]$Status='active',

        [ValidateSet('Pending','All')]
        [string]$ReviewState='Pending',

        [ValidateSet('Configured','Discover')]
        [string]$Mode='Configured',

        [Parameter(ParameterSetName='Direct')]
        [object[]]$Groups=@(),

        [switch]$Unwrapped,

        [ValidateSet('Mocha','QuietSlate','LualineBlocks')]
        [string]$Theme='Mocha'
    )

    if ($PSCmdlet.ParameterSetName -eq 'ConfigPath' -and [string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = $script:ConfigPath
    }

    $configParameters=@{ConfigPath=$ConfigPath;Org=$Org;Pat=$Pat;Groups=$Groups;IsDirect=($PSCmdlet.ParameterSetName -eq 'Direct')}
    if ($PSCmdlet.ParameterSetName -eq 'ConfigPath') {
        $configuration=Read-AzDOConfig -ConfigPath $ConfigPath
        $configParameters.Configuration=$configuration
        if (-not $PSBoundParameters.ContainsKey('Theme')) {
            $configuredTheme=Get-AzDOObjectPropertyValue -InputObject $configuration -PropertyName 'theme'
            if ($null -ne $configuredTheme) {
                if ($configuredTheme -isnot [string]) { throw 'theme must be Mocha, QuietSlate, or LualineBlocks.' }
                $Theme=(Get-AzDOTheme -Name $configuredTheme).Name
            }
        }
    }
    $configs=Get-AzDOConfigCollection @configParameters
    $allResults=[System.Collections.Generic.List[object]]::new()
    $discovered=@{}
    $discoverLabel=if ($PSCmdlet.ParameterSetName -eq 'ConfigPath') {'Projects added to config'} else {'Projects discovered for config'}

    foreach ($config in $configs) {
        $orgStart=Get-Date
        Write-Verbose "$($orgStart.ToString('o')) Org $($config.Name) started"

        try{
            if (-not $config.Enabled) {
                Write-Information "Skipping organization '$($config.Name)' because it is disabled in config."
                continue
            }

            $token=Resolve-AzDOPat -PatSpec $(if ($Pat) {$Pat} else {$config.Pat}) -OrganizationName $config.Name
            $headers=@{
                Authorization="Basic $([Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$token")))"
            }

            $me=(Invoke-AzDOGet -Uri "https://dev.azure.com/$($config.Name)/_apis/connectionData?api-version=7.1-preview.1&connectOptions=1" -Headers $headers).authenticatedUser
            $me=[pscustomobject]@{
                Id=$me.id;
                Name=if ($me.customDisplayName) {$me.customDisplayName} else {$me.providerDisplayName}
            }

            $resolved=@(Resolve-AzDOReviewerGroups -OrganizationName $config.Name -Headers $headers -ConfiguredGroups $config.Groups)
            $allProjects=@((Invoke-AzDOGet -Uri "https://dev.azure.com/$($config.Name)/_apis/projects?api-version=7.1-preview.4" -Headers $headers).value)
            $projects=$allProjects

            if ($Mode -eq 'Configured' -and $config.FromConfig) {
                if (@($config.Projects).Count -eq 0) {
                    Write-Information "Skipping organization '$($config.Name)' because Mode is 'Configured' and no projects were configured."
                    continue
                }

                $lookup=@{}
                $allProjects | ForEach-Object {$lookup[$_.name.ToLowerInvariant()]=$_}

                $seen=@{}
                $missing=[System.Collections.Generic.List[string]]::new()
                $selected=[System.Collections.Generic.List[object]]::new()

                foreach ($p in @($config.Projects)) {
                    $name=[string]$p

                    if ([string]::IsNullOrWhiteSpace($name)) { continue }

                    $key=$name.ToLowerInvariant()

                    if ($seen[$key]) { continue }

                    $seen[$key]=$true

                    if ($lookup.ContainsKey($key)) {
                        $selected.Add($lookup[$key]) | Out-Null
                    } else {
                        $missing.Add($name) | Out-Null
                    }
                }

                foreach ($m in $missing) {
                    Write-Information "Configured project '$m' was not found in organization '$($config.Name)'."
                }

                $projects=$selected.ToArray()

                if ($projects.Count -eq 0) {
                    Write-Information "Skipping organization '$($config.Name)' because none of the configured projects were found."
                    continue
                }
            }

            if ($allProjects.Count -eq 0) {
                continue
            }

            $projectResults=[System.Collections.Generic.List[object]]::new()

            foreach ($project in $projects) {
                $r=Get-AzDOProjectResult -OrganizationName $config.Name -Project $project -Headers $headers -AuthenticatedUser $me -View $View -Status $Status -ResolvedGroups $resolved -ReviewState $ReviewState
                $projectResults.Add($r) | Out-Null

                if ($r.ErrorMessage) {
                    Write-Warning "Failed to inspect project '$($r.ProjectName)' in organization '$($r.OrganizationName)': $($r.ErrorMessage)"
                    continue
                }

                Write-Verbose "$($r.StartTime.ToString('o')) Project $($r.OrganizationName)/$($r.ProjectName) started"
                Write-Verbose "$($r.EndTime.ToString('o')) Project $($r.OrganizationName)/$($r.ProjectName) ended"
                Write-Verbose "$($r.EndTime.ToString('o')) Project $($r.OrganizationName)/$($r.ProjectName) processed in $([math]::Round($r.DurationSeconds,2))s"

                if ($Mode -ne 'Discover') {
                    foreach ($record in @($r.Records)) {
                        $allResults.Add($record) | Out-Null
                    }
                }
            }

            if ($Mode -eq 'Discover') {
                $configured=@{}

                foreach ($p in @($config.Projects)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$p)) {
                        $configured[[string]$p.ToLowerInvariant()]=[string]$p
                    }
                }

                $matching=@(@($projectResults.ToArray()) | Where-Object {-not $_.ErrorMessage -and @($_.Records).Count -gt 0} | Sort-Object ProjectName)
                $toAdd=@($matching | Where-Object {-not $configured.ContainsKey($_.ProjectName.ToLowerInvariant())} | Select-Object -ExpandProperty ProjectName)

                if ($toAdd.Count -gt 0) { $discovered[$config.Name]=$toAdd }

                Write-Output (@(
                    "Organization: $($config.Name)"
                    "Configured projects: $(if (@($config.Projects).Count -gt 0) {(@($config.Projects) | Sort-Object) -join ', '} else {'(none)'})"
                    "Projects with matching PRs: $(if ($matching.Count -gt 0) {@($matching | ForEach-Object {"$($_.ProjectName) ($(@($_.Records).Count))"}) -join ', '} else {'(none)'})"
                    "${discoverLabel}: $(if ($toAdd.Count -gt 0) {$toAdd -join ', '} else {'(none)'})"
                    ''
                ) -join [Environment]::NewLine)
            }
        }catch{
            $message="Failed to inspect Azure DevOps organization '$($config.Name)': $($_.Exception.Message)"

            if ($ErrorActionPreference -eq 'Stop') {
                throw $message
            }

            Write-Warning $message
        }finally{
            $orgEnd=Get-Date
            Write-Verbose "$($orgEnd.ToString('o')) Org $($config.Name) ended"
            Write-Verbose "$($orgEnd.ToString('o')) Org $($config.Name) processed in $([math]::Round(($orgEnd-$orgStart).TotalSeconds,2))s"
        }
    }

    if ($Mode -eq 'Discover') {
        if ($PSCmdlet.ParameterSetName -ne 'ConfigPath') {
            if ($discovered.Count -gt 0) {
                Write-Information "Discover mode found projects, but direct parameter-based runs do not update a config file automatically."
            }

            return
        }

        if (Update-AzDOConfigFromDiscover -ConfigPath $ConfigPath -DiscoveredProjectsByOrganization $discovered) {
            Write-Information "Discover mode updated '$ConfigPath' with newly discovered projects."
        }

        return
    }

    foreach ($section in $(if ($View -eq 'Both') {'Created','ReviewRequested'} else {$View})) {
        $sectionRecords=@(@($allResults.ToArray()) | Where-Object {$_.View -eq $section} | Sort-Object CreationDate -Descending)

        if ($sectionRecords.Count -eq 0) { continue }

        Write-Output (Format-AzDOOutput -Section $section -Theme $Theme)

        foreach ($record in $sectionRecords) {
            Write-Output (Format-AzDOOutput -Record $record -Unwrapped:$Unwrapped -Theme $Theme)
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $runParameters=@{}
    $excluded=if ($Watch) { @('Watch') } else { @('Watch','RefreshSeconds','RefreshKey','ToolbarPosition','ToolbarZones') }

    foreach ($entry in $PSBoundParameters.GetEnumerator()) {
        if ($entry.Key -notin $excluded) { $runParameters[$entry.Key]=$entry.Value }
    }

    if ($Watch) { Invoke-AzDOWatch @runParameters } else { Get-AzDOPulls @runParameters }
}
