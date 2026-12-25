<#
    .SYNOPSIS
        Reproduces watch-mode overflow with synthetic PRs and no Azure DevOps access.

    .DESCRIPTION
        Uses the worktree's formatter, watch loop, and toolbar writer. Run in a disposable
        interactive console to exercise overflow, continuous scrolling, and resizing without
        accessing configuration or Azure DevOps. Press the refresh key or q as usual.

        RenderOnly emits fixture output without clearing the console or entering watch mode.
        ProbeHeader reads the selected toolbar's two live console rows before and after the first toolbar
        redraw following snapshot retrieval, then exits through normal watch cleanup. Its
        result describes toolbar-row changes; it does not establish that PR rows were lost.

    .EXAMPLE
        ./Invoke-PRospectorScrollback.ps1

    .EXAMPLE
        ./Invoke-PRospectorScrollback.ps1 -ProbeHeader

    .EXAMPLE
        ./Invoke-PRospectorScrollback.ps1 -CreatedCount 20 -RequestedCount 30 -LongLines -Unicode

    .EXAMPLE
        ./Invoke-PRospectorScrollback.ps1 -RenderOnly
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 10000)]
    [int]$CreatedCount = 5,

    [ValidateRange(0, 10000)]
    [int]$RequestedCount = 6,

    [ValidateRange(1, 86400)]
    [int]$RefreshSeconds = 30,

    [string]$RefreshKey = 'r',

    [ValidateSet('Top', 'Bottom')]
    [string]$ToolbarPosition = 'Bottom',

    [ValidateSet('Mocha','QuietSlate','LualineBlocks')]
    [string]$Theme = 'Mocha',

    [switch]$LongLines,

    [switch]$Unicode,

    [switch]$RenderOnly,

    [switch]$ProbeHeader
)

function Get-PRospectorScrollbackFixture {
    param([hashtable]$Options)

    $now=[datetime]::UtcNow

    foreach ($section in 'Created','ReviewRequested') {
        $count=if ($section -eq 'Created') { $Options.CreatedCount } else { $Options.RequestedCount }

        for ($number=1; $number -le $count; $number++) {
            $id=if ($section -eq 'Created') { 10000+$number } else { 20000+$number }
            $title="Synthetic $section entry $number"
            $author='Example Contributor'
            $url="https://dev.azure.com/example-org/example-project/_git/example-repo/pullrequest/$id"

            if ($Options.LongLines) {
                $title+=' long title segment'*15
                $author+=' long author segment'*8
                $url+='?fixture='+('synthetic-'*30)
            }

            if ($Options.Unicode) {
                $title+=' café 漢字 🙂'
                $author+=' Zoë'
            }

            [pscustomobject]@{
                View=$section
                CreationDate=$now.AddHours(-$number)
                CreatedBy=$author
                ReviewStatus=if ($section -eq 'Created') { 'Draft' } else { 'Review Needed' }
                PullRequestId=$id
                Title=$title
                PRUrl=$url
            }
        }
    }
}

function Read-PRospectorProbeRows {
    param([string]$ToolbarPosition='Bottom')

    $layout=Get-AzDOWatchLayout -Height ([Console]::WindowHeight) -ToolbarPosition $ToolbarPosition
    $firstRow=[math]::Min($layout.ToolbarRow,$layout.OverflowRow)
    $lastRow=[math]::Max($layout.ToolbarRow,$layout.OverflowRow)
    $cells=$Host.UI.RawUI.GetBufferContents(
        [System.Management.Automation.Host.Rectangle]::new(0, $firstRow, [Console]::WindowWidth-1, $lastRow)
    )

    foreach ($row in 0..1) {
        -join @(for ($column=0; $column -lt $cells.GetLength(1); $column++) {
            $cells[$row,$column].Character
        })
    }
}

function Invoke-PRospectorScrollback {
    param([hashtable]$Options)

    if ($Options.RenderOnly -and $Options.ProbeHeader) {
        throw 'RenderOnly and ProbeHeader cannot be combined.'
    }

    # Keep application functions and fixture overrides inside this invocation's scope.
    . (Join-Path $PSScriptRoot '../PR-ospector.ps1')

    $fixtureRecords=@(Get-PRospectorScrollbackFixture -Options $Options)
    $probeState=[pscustomobject]@{ SnapshotReady=$false; Result=$null }

    function Get-AzDOPulls {
        param([string]$Org, [switch]$Unwrapped, [string]$Theme='Mocha')

        foreach ($section in 'Created','ReviewRequested') {
            $records=@($fixtureRecords | Where-Object View -EQ $section | Sort-Object CreationDate -Descending)

            if ($records.Count -eq 0) { continue }

            Format-AzDOOutput -Section $section -Theme $Theme

            foreach ($record in $records) {
                Format-AzDOOutput -Record $record -Unwrapped:$Unwrapped -Theme $Theme
            }
        }

        $probeState.SnapshotReady=$true
    }

    function Invoke-AzDOGet { throw 'The scrollback harness must not access Azure DevOps.' }
    function Resolve-AzDOPat { throw 'The scrollback harness must not resolve credentials.' }
    function Read-AzDOConfig { throw 'The scrollback harness must not read local configuration.' }

    if ($Options.RenderOnly) {
        Get-AzDOPulls -Org 'example-org' -Theme $Options.Theme
        return
    }

    if ($Options.ProbeHeader) {
        $originalHeader=${function:Write-AzDOWatchHeader}

        function Write-AzDOWatchHeader {
            param([datetime]$LastRefresh, [datetime]$NextRefresh, [string]$RefreshKeyDisplay, [string]$PositionText, [string]$ToolbarPosition='Bottom', [hashtable]$ToolbarZones, [string]$Theme='Mocha')

            if (-not $probeState.SnapshotReady) {
                & $originalHeader @PSBoundParameters
                return
            }

            $before=@(Read-PRospectorProbeRows -ToolbarPosition $ToolbarPosition)
            & $originalHeader @PSBoundParameters
            $after=@(Read-PRospectorProbeRows -ToolbarPosition $ToolbarPosition)
            $probeState.Result=[pscustomobject]@{
                Width=[Console]::WindowWidth
                Height=[Console]::WindowHeight
                ToolbarPosition=$ToolbarPosition
                Theme=$Theme
                CreatedCount=$Options.CreatedCount
                RequestedCount=$Options.RequestedCount
                Before=$before
                After=$after
                RowsChanged=($before -join "`n") -cne ($after -join "`n")
            }

            throw [OperationCanceledException]::new('Synthetic header probe completed.')
        }
    }

    try {
        # Force fixture strings onto the console even when the caller captures the probe result.
        Invoke-AzDOWatch -Org 'example-org' -RefreshSeconds $Options.RefreshSeconds -RefreshKey $Options.RefreshKey -ToolbarPosition $Options.ToolbarPosition -Theme $Options.Theme | Out-Host
    } catch [OperationCanceledException] {
        if ($null -eq $probeState.Result -or $_.Exception.Message -ne 'Synthetic header probe completed.') {
            throw
        }
    }

    if ($null -ne $probeState.Result) { $probeState.Result }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-PRospectorScrollback -Options @{
        CreatedCount=$CreatedCount
        RequestedCount=$RequestedCount
        RefreshSeconds=$RefreshSeconds
        RefreshKey=$RefreshKey
        ToolbarPosition=$ToolbarPosition
        Theme=$Theme
        LongLines=$LongLines
        Unicode=$Unicode
        RenderOnly=$RenderOnly
        ProbeHeader=$ProbeHeader
    }
}
