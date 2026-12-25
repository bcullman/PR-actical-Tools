BeforeAll {
    . (Join-Path $PSScriptRoot '../PR-ospector.ps1')

    function Remove-ThemeStyle {
        param([string]$Text)
        $Text -replace '\x1b\[[0-9;]*[mK]',''
    }
}

Describe 'Named themes' {
    It 'keeps the selected green-countdown Mocha palette as the default without leaking later choices' {
        (Get-AzDOTheme).Name | Should -BeExactly 'Mocha'
        (Get-AzDOTheme).Colors.HeaderCountdown | Should -Be '#A6E3A1'
        $default=Get-AzDOStyle
        $null=Get-AzDOStyle -Theme QuietSlate
        $null=Get-AzDOStyle -Theme LualineBlocks
        (Get-AzDOStyle).HeaderBackground | Should -BeExactly $default.HeaderBackground
        (Get-AzDOStyle).HeaderCountdown | Should -BeExactly $default.HeaderCountdown
    }

    It 'has complete palettes and consistent action/status meanings (<Choice>)' -ForEach @(
        @{Choice='Mocha'}
        @{Choice='QuietSlate'}
        @{Choice='LualineBlocks'}
    ) {
        $theme=Get-AzDOTheme -Name $Choice.ToLowerInvariant()
        $theme.Name | Should -BeExactly $Choice
        $theme.Colors.Count | Should -Be (Get-AzDOTheme).Colors.Count
        foreach ($role in (Get-AzDOTheme).Colors.Keys) { $theme.Colors[$role] | Should -Match '^#[0-9A-F]{6}$' }
        foreach ($role in @('Purple','Green','Orange','Red','Blue','White')) {
            $theme.Colors[$role] | Should -BeExactly (Get-AzDOTheme).Colors[$role]
        }
    }

    It 'changes colors without changing content, widths, margins, or wrapping (<Choice>)' -ForEach @(
        @{Choice='Mocha'}
        @{Choice='QuietSlate'}
        @{Choice='LualineBlocks'}
    ) {
        $parameters=@{ToolbarZones=(Resolve-AzDOToolbarZones);LastRefresh=[datetime]'2026-12-24T14:35:32';RemainingSeconds=504;PositionText='01-35/52'}
        $style=Get-AzDOStyle -Theme $Choice
        foreach ($width in @(119,79,70,40)) {
            $baseline=Format-AzDOWatchToolbar -Width $width @parameters
            $frame=Format-AzDOWatchToolbar -Width $width -Theme $Choice @parameters
            $frame.RowCount | Should -Be $baseline.RowCount
            $frame.MinimumWidth | Should -Be $baseline.MinimumWidth
            ($frame.Lines | ForEach-Object { Remove-ThemeStyle $_ }) -join '|' |
                Should -BeExactly (($baseline.Lines | ForEach-Object { Remove-ThemeStyle $_ }) -join '|')
            ($frame.Lines -join '') | Should -Match ([regex]::Escape($style.HeaderBackground))
        }
        $wide=Format-AzDOWatchToolbar -Width 119 -Theme $Choice @parameters
        $wide.Lines[0] | Should -Match ([regex]::Escape($style.HeaderNameBackground+$style.HeaderName+'PR-ospector'))
        $wide.Lines[0] | Should -Match ([regex]::Escape($style.HeaderPositionBackground+$style.HeaderValue+'01-35/52'))
        $wide.Lines[0] | Should -Match ([regex]::Escape($style.HeaderCountdown+'08:24'))
        if ($Choice -eq 'LualineBlocks') {
            $style.HeaderNameBackground | Should -Not -Be $style.HeaderBackground
            $style.HeaderPositionBackground | Should -Not -Be $style.HeaderBackground
        }
    }

    It 'keeps themed section headings when retained output is resized (<Choice>)' -ForEach @(
        @{Choice='Mocha'}
        @{Choice='QuietSlate'}
        @{Choice='LualineBlocks'}
    ) {
        $style=Get-AzDOStyle -Theme $Choice
        $heading=Format-AzDOOutput -Section Created -SectionWidth 119 -Theme $Choice
        foreach ($width in @(39,119)) {
            $rows=@(ConvertTo-AzDOWatchLines -Output @($heading) -Width $width -Theme $Choice)
            $rows.Count | Should -Be 2
            $rows[1].Text | Should -Match ([regex]::Escape($style.SectionHeading+'PRs CREATED BY ME'))
            (Remove-ThemeStyle $rows[1].Text).Length | Should -Be $width
        }
    }

    It 'uses the same theme for fetch output and loading feedback without mutating caller parameters (<Choice>)' -ForEach @(
        @{Choice='Mocha'}
        @{Choice='QuietSlate'}
        @{Choice='LualineBlocks'}
    ) {
        Mock Get-AzDOPulls { Format-AzDOOutput -Section Created -Theme $Theme }
        Mock Start-AzDOWatchSpinner {}
        $pullParameters=@{Org='example-org'}
        $snapshot=Get-AzDOWatchSnapshot -PullParameters $pullParameters -ShowProgress -Theme $Choice
        $pullParameters.ContainsKey('Theme') | Should -BeFalse
        ($snapshot.Output -join '') | Should -Match ([regex]::Escape((Get-AzDOStyle -Theme $Choice).SectionHeading))
        Should -Invoke Get-AzDOPulls -Times 1 -ParameterFilter { $Theme -eq $Choice }
        Should -Invoke Start-AzDOWatchSpinner -Times 1 -ParameterFilter { $Theme -eq $Choice }
    }

    It 'selects YAML themes or command-line overrides for one-shot output (<Override>)' -ForEach @(
        @{Override=$false}
        @{Override=$true}
    ) {
        Mock Read-AzDOConfig { @{theme='QuietSlate';organizations=@()} }
        Mock Get-AzDOConfigCollection { [pscustomobject]@{Name='example-org';Enabled=$true;FromConfig=$false;Pat='synthetic';Groups=@()} }
        Mock Resolve-AzDOPat { 'synthetic' }
        Mock Invoke-AzDOGet {
            if ($Uri -match 'connectionData') { return @{authenticatedUser=@{id='fixture';customDisplayName='Example'}} }
            @{value=@(@{id='fixture-project';name='ExampleProject'})}
        }
        Mock Resolve-AzDOReviewerGroups {}
        Mock Get-AzDOProjectResult {
            $now=Get-Date
            [pscustomobject]@{ErrorMessage=$null;StartTime=$now;EndTime=$now;DurationSeconds=0;Records=@(
                [pscustomobject]@{View='Created';CreationDate=$now;CreatedBy='Example';ReviewStatus='Review Needed';PullRequestId=1;Title='Fixture';PRUrl='https://example.invalid/pr/1'}
            )}
        }
        $parameters=@{ConfigPath='unused.yml'}
        if ($Override) { $parameters.Theme='LualineBlocks' }
        $output=(Get-AzDOPulls @parameters) -join "`n"
        $expected=if ($Override) { 'LualineBlocks' } else { 'QuietSlate' }
        $output | Should -Match ([regex]::Escape((Get-AzDOStyle -Theme $expected).SectionHeading))
        Should -Invoke Read-AzDOConfig -Times 1
        Should -Invoke Get-AzDOConfigCollection -Times 1 -ParameterFilter { $Configuration.theme -eq 'QuietSlate' }
    }

    It 'selects YAML themes or command-line overrides for the watch display (<Override>)' -ForEach @(
        @{Override=$false}
        @{Override=$true}
    ) -Skip:([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Mock Read-AzDOConfig { @{theme='QuietSlate';watch=@{}} }
        Mock Get-AzDOPulls { 'Synthetic content' }
        Mock Start-AzDOWatchSpinner {}
        Mock Write-AzDOWatchHeader {}
        Mock Read-AzDOWatchKey { [ConsoleKeyInfo]::new('q',[ConsoleKey]::Q,$false,$false,$false) }
        $parameters=@{ConfigPath='unused.yml'}
        if ($Override) { $parameters.Theme='LualineBlocks' }
        Invoke-AzDOWatch @parameters
        $expected=if ($Override) { 'LualineBlocks' } else { 'QuietSlate' }
        Should -Invoke Get-AzDOPulls -Times 1 -ParameterFilter { $Theme -eq $expected }
        Should -Invoke Start-AzDOWatchSpinner -Times 1 -ParameterFilter { $Theme -eq $expected }
        Should -Invoke Write-AzDOWatchHeader -Times 1 -ParameterFilter { $Theme -eq $expected }
    }

    It 'rejects unknown themes before retrieving any PRs and permits an explicit override of invalid YAML' {
        { Get-AzDOTheme -Name Unknown } | Should -Throw '*Theme*'
        Mock Read-AzDOConfig { @{theme='Unknown';organizations=@()} }
        Mock Get-AzDOConfigCollection { @() }
        Mock Invoke-AzDOGet { throw 'Unexpected API access' }
        { Get-AzDOPulls -ConfigPath 'unused.yml' } | Should -Throw '*Theme*'
        { Get-AzDOPulls -ConfigPath 'unused.yml' -Theme Mocha } | Should -Not -Throw
        { & (Join-Path $PSScriptRoot '../PR-ospector.ps1') -Theme Unknown } | Should -Throw '*Theme*'
        Should -Invoke Invoke-AzDOGet -Times 0
    }
}
