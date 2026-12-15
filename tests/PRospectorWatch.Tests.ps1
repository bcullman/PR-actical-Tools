BeforeAll {
    . (Join-Path $PSScriptRoot '../PR-ospector.ps1')

    function Remove-Style {
        param([string]$Text)
        $Text -replace '\x1b\[[0-9;]*[mK]',''
    }
}

Describe 'Scrollable watch content' {
    It 'wraps styled logical lines without losing text or counting escape sequences as cells' {
        $esc=[char]27
        $rows=@(ConvertTo-AzDOWatchLines -Output @("${esc}[31mabcdef${esc}[0m",'gh') -Width 3)
        @($rows | ForEach-Object { Remove-Style $_.Text }) -join '|' | Should -Be 'abc|def|gh'
        $rows[1].SourceLine | Should -Be 0
        $rows[1].CharacterOffset | Should -Be 3
    }

    It 'keeps wide characters, surrogate pairs, and combining sequences intact' {
        $rows=@(ConvertTo-AzDOWatchLines -Output @('A漢🙂éB') -Width 3)
        @($rows | ForEach-Object { Remove-Style $_.Text }) -join '|' | Should -Be 'A漢|🙂é|B'
        $rows[2].CharacterOffset | Should -Be 6
    }

    It 'preserves blank lines and reflows the original text after changing width' {
        $rows=@(ConvertTo-AzDOWatchLines -Output @("abcdef`n`ngh") -Width 4)
        @($rows | ForEach-Object { Remove-Style $_.Text }) -join '|' | Should -Be 'abcd|ef||gh'
        $wide=@(ConvertTo-AzDOWatchLines -Output @("abcdef`n`ngh") -Width 10)
        @($wide | ForEach-Object { Remove-Style $_.Text }) -join '|' | Should -Be 'abcdef||gh'
    }

    It 'prevents content escape sequences from moving the cursor out of its assigned rows' {
        $esc=[char]27
        $rows=@(ConvertTo-AzDOWatchLines -Output @("safe$esc[Htext$esc[2J") -Width 20)
        Remove-Style $rows[0].Text | Should -Be 'safetext'
        $rows[0].Text | Should -Not -Match '\x1b\[(H|2J)'
    }

    It 'handles an empty snapshot and undersized body without writing outside the viewport' {
        @(ConvertTo-AzDOWatchLines -Output @() -Width 80).Count | Should -Be 0
        Format-AzDOWatchBody -Rows @() -Offset 0 -Height 2 | Should -BeNullOrEmpty
        Get-AzDOWatchOffset -Offset 4 -Key DownArrow -RowCount 0 -Height 0 | Should -Be 0
    }

    It 'preserves the logical reading anchor after narrower wrapping' {
        $rows=@(ConvertTo-AzDOWatchLines -Output @('abcdefghijklmnop') -Width 3)
        Get-AzDOWatchAnchorOffset -Rows $rows -SourceLine 0 -CharacterOffset 8 | Should -Be 2
    }

    It 'moves continuously by rows and clamps navigation at both ends' {
        Get-AzDOWatchOffset -Offset 0 -Key UpArrow -RowCount 50 -Height 10 | Should -Be 0
        Get-AzDOWatchOffset -Offset 0 -Key DownArrow -RowCount 50 -Height 10 | Should -Be 1
        Get-AzDOWatchOffset -Offset 10 -Key PageDown -RowCount 50 -Height 10 | Should -Be 19
        Get-AzDOWatchOffset -Offset 10 -Key Spacebar -RowCount 50 -Height 10 | Should -Be 19
        Get-AzDOWatchOffset -Offset 10 -Key Spacebar -Modifiers Shift -RowCount 50 -Height 10 | Should -Be 1
        Get-AzDOWatchOffset -Offset 0 -Key Spacebar -Modifiers Shift -RowCount 50 -Height 10 | Should -Be 0
        Get-AzDOWatchOffset -Offset 45 -Key Spacebar -RowCount 50 -Height 10 | Should -Be 40
        Get-AzDOWatchOffset -Offset 45 -Key DownArrow -RowCount 50 -Height 10 | Should -Be 40
        Get-AzDOWatchOffset -Offset 10 -Key End -RowCount 50 -Height 10 | Should -Be 40
        Get-AzDOWatchOffset -Offset 10 -Key Home -RowCount 50 -Height 10 | Should -Be 0
    }

    It 'renders only the content rows with no newline that could scroll the toolbar' {
        $rows=@(ConvertTo-AzDOWatchLines -Output @('one','two','three','four') -Width 10)
        $frame=Remove-Style (Format-AzDOWatchBody -Rows $rows -Offset 1 -Height 6)
        $frame | Should -Not -Match '[\r\n]'
        $frame | Should -Match '\x1b\[3;1Htwo'
        $frame | Should -Match '\x1b\[5;1Hfour'
        $frame | Should -Not -Match '\x1b\[(1|2|6);1H'
    }

    It 'keeps a complete URL in the watch snapshot while preserving one-shot wrapping' {
        $record=[pscustomobject]@{CreationDate=[datetime]::UtcNow; CreatedBy='Example'; ReviewStatus='Draft'; PullRequestId=1; Title='Fixture'; PRUrl=('https://example.invalid/'+('x'*300))}
        $unwrapped=Remove-Style (Format-AzDOOutput -Record $record -Unwrapped)
        ($unwrapped -split '\r?\n')[2] | Should -Be $record.PRUrl
        $wrapped=Remove-Style (Format-AzDOOutput -Record $record)
        ($wrapped -split '\r?\n')[2].Length | Should -BeLessThan $record.PRUrl.Length
    }

    It 'captures warnings into the snapshot instead of letting them write into the display' {
        Mock Get-AzDOPulls { Write-Warning 'Synthetic warning'; 'Synthetic content' }
        $snapshot=Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'}
        $snapshot.Output -join '|' | Should -Be 'WARNING: Synthetic warning|Synthetic content'
        Should -Invoke Get-AzDOPulls -Times 1 -ParameterFilter { $Unwrapped }
    }

    It 'preserves terminating retrieval errors for watch cleanup' {
        Mock Get-AzDOPulls { throw 'Synthetic fetch failure' }
        { Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'} } | Should -Throw '*Synthetic fetch failure*'
    }

    It 'starts loading feedback before fetching and stops it after success' {
        $script:spinnerEvents=[Collections.Generic.List[string]]::new()
        function Start-AzDOWatchSpinner {
            $script:spinnerEvents.Add('start')
            [pscustomobject]@{Name='synthetic-spinner'}
        }
        function Stop-AzDOWatchSpinner { param($Spinner); $script:spinnerEvents.Add('stop') }
        Mock Get-AzDOPulls { $script:spinnerEvents.Add('fetch'); 'Synthetic content' }
        $snapshot=Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'} -ShowProgress
        $snapshot.Output | Should -Be 'Synthetic content'
        $script:spinnerEvents -join ',' | Should -Be 'start,fetch,stop'
    }

    It 'stops loading feedback when fetching fails' {
        $script:spinnerEvents=[Collections.Generic.List[string]]::new()
        function Start-AzDOWatchSpinner {
            $script:spinnerEvents.Add('start')
            [pscustomobject]@{Name='synthetic-spinner'}
        }
        function Stop-AzDOWatchSpinner { param($Spinner); $script:spinnerEvents.Add('stop') }
        Mock Get-AzDOPulls { $script:spinnerEvents.Add('fetch'); throw 'Synthetic fetch failure' }
        { Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'} -ShowProgress } | Should -Throw '*Synthetic fetch failure*'
        $script:spinnerEvents -join ',' | Should -Be 'start,fetch,stop'
    }

    It 'hides routine organization-skip information while retaining actionable messages and PR text' {
        Mock Get-AzDOPulls {
            Write-Information "Skipping organization 'example-org' because Mode is 'Configured' and no projects were configured." -InformationAction Continue
            Write-Information "Skipping organization 'example-disabled' because it is disabled in config." -InformationAction Continue
            Write-Information "Skipping organization 'example-missing' because none of the configured projects were found." -InformationAction Continue
            Write-Information "Configured project 'ExampleProject' was not found." -InformationAction Continue
            Write-Warning 'Synthetic warning'
            "Skipping organization 'text inside a PR title'"
            'Synthetic PR content'
        }
        $snapshot=Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'}
        $snapshot.Output -join '|' | Should -Be "Configured project 'ExampleProject' was not found.|WARNING: Synthetic warning|Skipping organization 'text inside a PR title'|Synthetic PR content"
    }

    It 'cancels an in-flight fetch without returning partial results (visible loading: <Progress>, HTTP: <Http>)' -ForEach @(
        @{Progress=$true;Http=$false}
        @{Progress=$false;Http=$false}
        @{Progress=$true;Http=$true}
    ) {
        $script:fetchFinished=$false
        $callerValue='caller runspace retained'
        $listener=$null
        if ($Http) {
            # A local endpoint that never responds reproduces an outstanding HTTP request.
            $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
            $listener.Start()
            $httpUri="http://127.0.0.1:$($listener.LocalEndpoint.Port)/"
        }
        Mock Get-AzDOPulls {
            $callerValue
            if ($Http) { Invoke-RestMethod -Uri $httpUri -TimeoutSec 10 }
            else { Start-Sleep -Seconds 10 }
            $script:fetchFinished=$true
        }
        function Start-AzDOWatchSpinner {
            param($Fetch,$QuitSignal,[switch]$Quiet)
            if ($null -eq $Fetch) { throw 'Loading has no cancellable fetch.' }
            $script:cancelledFetch=$Fetch
            $runner=[PowerShell]::Create()
            $stopSignal=[Threading.ManualResetEventSlim]::new($false)
            [void]$runner.AddScript({
                param($Fetch,$QuitSignal,$StopSignal)
                while ($Fetch.InvocationStateInfo.State -ne 'Running') {
                    if ($StopSignal.Wait(10)) { return }
                }
                Start-Sleep -Milliseconds 200
                $QuitSignal.Set()
                $null=$Fetch.BeginStop($null,$null)
            }).AddArgument($Fetch).AddArgument($QuitSignal).AddArgument($stopSignal)
            [pscustomobject]@{Runner=$runner;Handle=$runner.BeginInvoke();StopSignal=$stopSignal}
        }
        $elapsed=[Diagnostics.Stopwatch]::StartNew()
        try {
            $snapshot=Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'} -ShowProgress:$Progress
        } finally {
            if ($null -ne $listener) { $listener.Stop() }
        }
        $snapshot | Should -BeNullOrEmpty
        $elapsed.Elapsed.TotalSeconds | Should -BeLessThan 3
        $script:cancelledFetch.InvocationStateInfo.State | Should -Be 'Stopped'
        $script:fetchFinished | Should -BeFalse
        Should -Invoke Get-AzDOPulls -Times 1
    }

    It 'does not start retrieval when quit arrives before the fetch starts' {
        Mock Get-AzDOPulls { throw 'Retrieval must not start after quit.' }
        function Start-AzDOWatchSpinner {
            param($Fetch,$QuitSignal,[switch]$Quiet)
            $QuitSignal.Set()
        }
        Get-AzDOWatchSnapshot -PullParameters @{Org='example-org'} -ShowProgress | Should -BeNullOrEmpty
        Should -Invoke Get-AzDOPulls -Times 0
    }

    It 'keeps the existing interactive-console and Discover restrictions' {
        { Invoke-AzDOWatch -Org 'example-org' -Mode Discover } | Should -Throw '*does not support*Discover*'
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
            { Invoke-AzDOWatch -Org 'example-org' } | Should -Throw '*interactive console*'
        }
    }

    It 'uses UTF-8 while watching and restores legacy encoding (fetch failure: <Fails>)' -ForEach @(
        @{Fails=$false}
        @{Fails=$true}
    ) -Skip:([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        $script:watchCodePage=$null
        Mock Start-AzDOWatchSpinner {}
        Mock Get-AzDOPulls {
            $script:watchCodePage=[Console]::OutputEncoding.CodePage
            if ($Fails) { throw 'Synthetic encoding cleanup failure' }
            'Synthetic content'
        }
        Mock Read-AzDOWatchKey { [ConsoleKeyInfo]::new('q',[ConsoleKey]::Q,$false,$false,$false) }
        $encodingBefore=[Console]::OutputEncoding
        try {
            [Console]::OutputEncoding=[Text.Encoding]::GetEncoding(437)
            if ($Fails) {
                { Invoke-AzDOWatch -Org 'example-org' } | Should -Throw '*Synthetic encoding cleanup failure*'
            } else {
                Invoke-AzDOWatch -Org 'example-org'
            }
            $script:watchCodePage | Should -Be 65001
            [Console]::OutputEncoding.CodePage | Should -Be 437
        } finally {
            [Console]::OutputEncoding=$encodingBefore
        }
    }
}
