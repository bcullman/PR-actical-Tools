BeforeAll {
    $harness=Join-Path $PSScriptRoot 'Invoke-PRospectorScrollback.ps1'

    function Get-FixtureText {
        param([hashtable]$Options=@{})

        $output=(& $harness -RenderOnly @Options) -join "`n"
        $output -replace '\x1b\[[0-9;]*m|\x1b\[0K',''
    }
}

Describe 'Credential-free PR-ospector scrollback reproducer' {
    It 'renders all five created PRs and six PRs to review using the existing formatter' {
        $text=Get-FixtureText
        $text | Should -Match '(?s)PRs CREATED BY ME.*PRs TO REVIEW'
        ([regex]::Matches($text,'\[#\d+\]')).Count | Should -Be 11

        foreach ($id in @(10001..10005)+@(20001..20006)) {
            $text | Should -Match "\[#$id\]"
            ($text -replace '\r?\n','') | Should -Match "pullrequest/$id"
        }
    }

    It 'omits empty sections and renders no records for an empty snapshot' {
        Get-FixtureText -Options @{CreatedCount=0; RequestedCount=0} | Should -BeNullOrEmpty
        $text=Get-FixtureText -Options @{CreatedCount=0; RequestedCount=1}
        $text | Should -Not -Match 'PRs CREATED BY ME'
        $text | Should -Match 'PRs TO REVIEW'
        $text | Should -Match '\[#20001\]'
    }

    It 'supports a several-screen snapshot with wrapped and Unicode fields' {
        $text=Get-FixtureText -Options @{CreatedCount=20; RequestedCount=30; LongLines=$true; Unicode=$true}
        ([regex]::Matches($text,'\[#\d+\]')).Count | Should -Be 50
        $text | Should -Match 'café 漢字 🙂'
        $text | Should -Match 'Zoë'
        $text | Should -Match 'long title segment'
        ($text -replace '\r?\n','') | Should -Match 'pullrequest/20030\?fixture=synthetic-'
    }

    It 'leaves caller functions intact after a fixture run' {
        function Get-AzDOPulls { 'caller-function' }

        $null=Get-FixtureText

        Get-AzDOPulls | Should -Be 'caller-function'
    }

    It 'rejects mutually exclusive render and interactive probe modes' {
        { & $harness -RenderOnly -ProbeHeader } | Should -Throw '*cannot be combined*'
    }
}
