BeforeAll {
    . (Join-Path $PSScriptRoot '../PR-ospector.ps1')

    function Get-PlainToolbarLine {
        param([string]$Text)
        $Text -replace '\x1b\[[0-9;]*[mK]',''
    }

    $script:toolbarFixture=@{
        LastRefresh=[datetime]'2026-12-24T14:35:32'
        RemainingSeconds=504
        PositionText='01-35/52'
    }
}

Describe 'Toolbar zones' {
    It 'uses the left/right defaults and supports a centered group when configured' {
        $defaults=Resolve-AzDOToolbarZones
        $defaults.Center.Count | Should -Be 0
        $defaultFrame=Format-AzDOWatchToolbar -Width 79 -ToolbarZones $defaults @toolbarFixture
        $defaultFrame.RowCount | Should -Be 1
        $defaultFrame.MinimumWidth | Should -Be 77
        $defaultLine=Get-PlainToolbarLine $defaultFrame.Lines[0]
        $defaultLine.StartsWith(' PR-ospector  Updated: 02:35:32 PM  Next: 08:24',[StringComparison]::Ordinal) | Should -BeTrue
        $defaultLine.EndsWith('01-35/52  [r]efresh  [q]uit ',[StringComparison]::Ordinal) | Should -BeTrue
        $zones=Resolve-AzDOToolbarZones -InputObject @{Left=@('Name','Position');Center=@('Updated','Next','Status');Right=@('Refresh','Quit')}
        foreach ($width in 81..125) {
            $frame=Format-AzDOWatchToolbar -Width $width -ToolbarZones $zones @toolbarFixture
            $frame.RowCount | Should -Be 1
            $line=Get-PlainToolbarLine $frame.Lines[0]
            $line.Length | Should -Be $width
            $line.IndexOf('PR-ospector',[StringComparison]::Ordinal) | Should -Be 1
            $line.IndexOf('Updated: 02:35:32 PM  Next: 08:24',[StringComparison]::Ordinal) | Should -Be ([int][math]::Floor(($width-33)/2))
            $line.StartsWith(' PR-ospector  01-35/52',[StringComparison]::Ordinal) | Should -BeTrue
            $line.EndsWith('[r]efresh  [q]uit ',[StringComparison]::Ordinal) | Should -BeTrue
            $frame.Lines[0] | Should -Match '\x1b\[0m\x1b\[0K$'
        }
        $frame.MinimumWidth | Should -Be 81
    }

    It 'can put <Item> in the <Zone> zone' -ForEach @(
        foreach ($zone in @('Left','Center','Right')) {
            foreach ($item in @(
                @{Name='Name';Text='PR-ospector'}
                @{Name='Updated';Text='Updated: 02:35:32 PM'}
                @{Name='Next';Text='Next: 08:24'}
                @{Name='Refresh';Text='[r]efresh'}
                @{Name='Quit';Text='[q]uit'}
                @{Name='Position';Text='01-35/52'}
                @{Name='Status';Text='Loading... ⠋'}
            )) { @{Zone=$zone;Item=$item.Name;Text=$item.Text} }
        }
    ) {
        $assignment=@{Left=@();Center=@();Right=@()}
        $assignment[$Zone]=@($Item)
        $zones=Resolve-AzDOToolbarZones -InputObject $assignment
        $status=if ($Item -eq 'Status') { 'Loading...' } else { '' }
        $frame=Format-AzDOWatchToolbar -Width 119 -ToolbarZones $zones -StatusText $status @toolbarFixture
        $line=Get-PlainToolbarLine $frame.Lines[0]
        $expected=switch ($Zone) { Left { 1 }; Center { [int][math]::Floor((119-$Text.Length)/2) }; Right { 118-$Text.Length } }
        $line.IndexOf($Text,[StringComparison]::Ordinal) | Should -Be $expected
        $frame.RowCount | Should -Be 1
    }

    It 'preserves configured ordering and accepts object settings and empty zones' {
        $zones=Resolve-AzDOToolbarZones -InputObject ('{"left":[],"center":[],"right":["Position","Quit","Name"]}' | ConvertFrom-Json)
        $frame=Format-AzDOWatchToolbar -Width 79 -ToolbarZones $zones @toolbarFixture
        (Get-PlainToolbarLine $frame.Lines[0]).Trim() | Should -BeExactly '01-35/52  [q]uit  PR-ospector'
    }

    It 'uses two aligned rows below the single-row minimum without losing any items' {
        $zones=Resolve-AzDOToolbarZones -InputObject @{Left=@('Name','Position');Center=@('Updated','Next','Status');Right=@('Refresh','Quit')}
        foreach ($width in @(75,59,42)) {
            $frame=Format-AzDOWatchToolbar -Width $width -ToolbarZones $zones @toolbarFixture
            $frame.RowCount | Should -Be 2
            $frame.IsNotice | Should -BeFalse
            $plain=@($frame.Lines | ForEach-Object { Get-PlainToolbarLine $_ })
            foreach ($line in $plain) { $line.Length | Should -Be $width }
            $all=$plain -join "`n"
            foreach ($text in @('PR-ospector','Updated: 02:35:32 PM','Next: 08:24','[r]efresh','[q]uit','01-35/52')) {
                ([regex]::Matches($all,[regex]::Escape($text))).Count | Should -Be 1
            }
            $centerLine=@($plain | Where-Object { $_.Contains('Updated:') })[0]
            $centerLine.IndexOf('Updated:',[StringComparison]::Ordinal) | Should -Be ([int][math]::Floor(($width-33)/2))
        }
    }

    It 'wraps compact text without truncation when whole zones cannot fit on either row' {
        $zones=Resolve-AzDOToolbarZones -InputObject @{Left=@('Name','Position');Center=@('Updated','Next','Status');Right=@('Refresh','Quit')}
        $frame=Format-AzDOWatchToolbar -Width 41 -ToolbarZones $zones @toolbarFixture
        $frame.RowCount | Should -Be 2
        $frame.IsNotice | Should -BeFalse
        $text=($frame.Lines | ForEach-Object { $plain=Get-PlainToolbarLine $_; $plain.Substring(1,$plain.Length-2) }) -join ''
        $text.TrimEnd() | Should -BeExactly 'PR-ospector  01-35/52 | Updated: 02:35:32 PM  Next: 08:24 | [r]efresh  [q]uit'
    }

    It 'requests more width instead of silently dropping data that cannot fit in two rows' {
        $zones=Resolve-AzDOToolbarZones -InputObject @{Left=@('Name','Position');Center=@('Updated','Next','Status');Right=@('Refresh','Quit')}
        $frame=Format-AzDOWatchToolbar -Width 40 -ToolbarZones $zones @toolbarFixture
        $frame.IsNotice | Should -BeTrue
        $frame.MinimumWrappedWidth | Should -Be 41
        (Get-PlainToolbarLine $frame.Lines[0]).Trim() | Should -Be 'Need 42 cols'
    }

    It 'recalculates width for longer keys, hour countdowns, larger counters, and pending-result hints' {
        $position='001-035/100 | new results: Home or refresh'
        $frame=Format-AzDOWatchToolbar -Width 79 -ToolbarZones (Resolve-AzDOToolbarZones) -LastRefresh $toolbarFixture.LastRefresh -RemainingSeconds 3600 -RefreshKeyDisplay 'F5' -PositionText $position
        $frame.RowCount | Should -Be 2
        $frame.IsNotice | Should -BeFalse
        $frame.MinimumWidth | Should -BeGreaterThan 76
        $text=($frame.Lines | ForEach-Object { Get-PlainToolbarLine $_ }) -join "`n"
        $text | Should -Match ([regex]::Escape($position))
        $text | Should -Match '\[F5\]efresh'
        $text | Should -Match 'Next: 01:00:00'
    }

    It 'keeps loading and refreshing in their assigned zones without displaying stale values (<Status>)' -ForEach @(
        @{Status='Loading...'}
        @{Status='Refreshing...'}
    ) {
        $zones=Resolve-AzDOToolbarZones -InputObject @{Left=@('Status','Updated');Center=@('Quit');Right=@('Name','Next','Refresh','Position')}
        $frame=Format-AzDOWatchToolbar -Width 119 -ToolbarZones $zones -StatusText $Status @toolbarFixture
        $line=Get-PlainToolbarLine $frame.Lines[0]
        $line.StartsWith(" $Status ⠋",[StringComparison]::Ordinal) | Should -BeTrue
        $line.EndsWith('PR-ospector ',[StringComparison]::Ordinal) | Should -BeTrue
        $line.IndexOf('[q]uit',[StringComparison]::Ordinal) | Should -Be 56
        $line | Should -Not -Match 'Updated:|Next:|efresh\s|01-35/52'
    }

    It 'renders both rows inside the selected toolbar area and preserves the cursor (<Position>)' -ForEach @(
        @{Position='Top'}
        @{Position='Bottom'}
    ) {
        foreach ($width in @(119,70)) {
            $frame=Format-AzDOWatchToolbar -Width $width -ToolbarZones (Resolve-AzDOToolbarZones) @toolbarFixture
            $display=Format-AzDOWatchToolbarDisplay -Frame $frame -Height 30 -ToolbarPosition $Position
            $rows=@([regex]::Matches($display,'\x1b\[(\d+);1H') | ForEach-Object { [int]$_.Groups[1].Value })
            ($rows | Sort-Object) -join ',' | Should -Be $(if ($Position -eq 'Top') { '1,2' } else { '29,30' })
            $display.StartsWith("$([char]27)7",[StringComparison]::Ordinal) | Should -BeTrue
            $display.EndsWith("$([char]27)8",[StringComparison]::Ordinal) | Should -BeTrue
        }
    }

    It 'rejects unknown zones, unknown items, duplicates, and empty assignments' {
        { Resolve-AzDOToolbarZones -InputObject @{Other=@('Name')} } | Should -Throw '*zones*'
        { Resolve-AzDOToolbarZones -InputObject @{Left=@('Unknown')} } | Should -Throw '*items*'
        { Resolve-AzDOToolbarZones -InputObject @{Left=@('Name');Right=@('name')} } | Should -Throw '*once*'
        { Resolve-AzDOToolbarZones -InputObject @{Left=@('Name','Name')} } | Should -Throw '*once*'
        { Resolve-AzDOToolbarZones -InputObject @{Left=@();Center=@();Right=@()} } | Should -Throw '*at least one*'
    }

    It 'reads configured zones and position and allows command-line overrides (<Override>)' -ForEach @(
        @{Override=$false}
        @{Override=$true}
    ) -Skip:([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Mock Read-AzDOConfig { [pscustomobject]@{watch=[pscustomobject]@{toolbarPosition='Top';toolbar=[pscustomobject]@{left=@('Quit');center=@('Status');right=@('Name')}}} }
        Mock Get-AzDOPulls { 'Synthetic content' }
        Mock Start-AzDOWatchSpinner {}
        Mock Write-AzDOWatchHeader {}
        Mock Read-AzDOWatchKey { [ConsoleKeyInfo]::new('q',[ConsoleKey]::Q,$false,$false,$false) }
        $parameters=@{ConfigPath='unused.yml'}
        if ($Override) {
            $parameters.ToolbarZones=@{Left=@('Name');Center=@('Status');Right=@('Quit')}
            $parameters.ToolbarPosition='Bottom'
        }
        Invoke-AzDOWatch @parameters
        Should -Invoke Start-AzDOWatchSpinner -Times 1 -ParameterFilter {
            $ToolbarZones.Left[0] -eq $(if ($Override) { 'Name' } else { 'Quit' }) -and
            $ToolbarPosition -eq $(if ($Override) { 'Bottom' } else { 'Top' })
        }
        Should -Invoke Write-AzDOWatchHeader -Times 1 -ParameterFilter {
            $ToolbarZones.Right[0] -eq $(if ($Override) { 'Quit' } else { 'Name' }) -and
            $ToolbarPosition -eq $(if ($Override) { 'Bottom' } else { 'Top' })
        }
        Should -Invoke Get-AzDOPulls -Times 1
    }

    It 'rejects invalid configured positions before display or retrieval (<ConfiguredPosition>)' -ForEach @(
        @{ConfiguredPosition='Side'}
        @{ConfiguredPosition=1}
        @{ConfiguredPosition=''}
    ) -Skip:([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Mock Read-AzDOConfig { [pscustomobject]@{watch=[pscustomobject]@{toolbarPosition=$ConfiguredPosition}} }
        Mock Start-AzDOWatchSpinner {}
        Mock Get-AzDOPulls { throw 'Unexpected fetch' }
        { Invoke-AzDOWatch -ConfigPath 'unused.yml' } | Should -Throw '*watch.toolbarPosition*'
        Should -Invoke Start-AzDOWatchSpinner -Times 0
        Should -Invoke Get-AzDOPulls -Times 0
    }

    It 'lets an explicit toolbar position override invalid YAML' -Skip:([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Mock Read-AzDOConfig { [pscustomobject]@{watch=[pscustomobject]@{toolbarPosition='Side'}} }
        Mock Get-AzDOPulls { 'Synthetic content' }
        Mock Start-AzDOWatchSpinner {}
        Mock Write-AzDOWatchHeader {}
        Mock Read-AzDOWatchKey { [ConsoleKeyInfo]::new('q',[ConsoleKey]::Q,$false,$false,$false) }
        Invoke-AzDOWatch -ConfigPath 'unused.yml' -ToolbarPosition Bottom
        Should -Invoke Start-AzDOWatchSpinner -Times 1 -ParameterFilter { $ToolbarPosition -eq 'Bottom' }
        Should -Invoke Write-AzDOWatchHeader -Times 1 -ParameterFilter { $ToolbarPosition -eq 'Bottom' }
    }
}
