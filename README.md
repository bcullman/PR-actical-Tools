# PR-actical-Tools

`PR-actical-Tools` is a repo of PowerShell utilities for Azure DevOps pull request workflows.

The first tool in the repo is `PR-ospector.ps1`, a cross-organization pull request dashboard that helps you answer:
- What PRs did I create?
- What PRs are waiting on me?
- What PRs are waiting on one of my reviewer groups?
- Which requested reviews still need action versus ones I've already handled?
- Why is a requested-review PR still showing up?

By default, it reads `config.yml` and only scans the projects you list there.

## Who This Is For
This repo is really only useful for Azure DevOps users. If you do not actively work in Azure DevOps repos and pull requests, this repo probably will not be very helpful.

It is aimed at people who:
- work across multiple Azure DevOps organizations
- need a single view of created and requested-review PRs
- want the default requested-review list to stay focused on actionable review requests
- want the dashboard to explain whether a PR needs review, is waiting on the author, or needs re-review
- want a lightweight script instead of opening each org and project manually

## Current Tools
- `PR-ospector.ps1`: cross-org PR discovery and dashboarding for created and requested-review pull requests
- `PR-ofiler.ps1`: cross-org personal PR activity profiler for closed PRs where you created, approved, or commented

## `PR-ospector.ps1`
The rest of this README covers how to use `PR-ospector.ps1`.

## Prerequisites
- PowerShell 7 recommended
- Access to the Azure DevOps organizations you want to query
- A Personal Access Token with permission to read pull requests and project metadata
- `ConvertFrom-Yaml` available in your PowerShell session if using `.yml` or `.yaml` config files

## Config Format
Example:

```yml
theme: Mocha

watch:
  refreshSeconds: 600
  refreshKey: r
  toolbarPosition: Bottom
  toolbar:
    left: [Name, Updated, Next, Status]
    center: []
    right: [Position, Refresh, Quit]

organizations:
  - name: org1
    pat: "$env:PAT_AZDO"
    groups:
      - AD-Group
    projects:
      - ProjectA
      - ProjectB

  - name: org2
    pat: pat-as-string
    groups:
      - Another-Group
    projects:
      - SharedPlatform
```

Fields:
- `theme`: `Mocha` (default), `QuietSlate`, or `LualineBlocks`; an explicit `-Theme` overrides it
- `name`: Azure DevOps organization name
- `pat`: PAT string or environment variable reference like `"$env:PAT_AZDO"`
- `groups`: reviewer groups to match when using requested-review views
- `projects`: projects to scan in normal configured mode
- `watch.refreshSeconds`: seconds between automatic refreshes when running with `-Watch`; defaults to `600`
- `watch.refreshKey`: key that triggers an immediate refresh in watch mode; defaults to `r`
- `watch.toolbarPosition`: `Top` or `Bottom`; defaults to `Bottom`, overridden by `-ToolbarPosition`
- `watch.toolbar`: optional `left`, `center`, and `right` lists controlling toolbar items and their order

## Quick Start
1. Copy [sample-config.yml](/mnt/c/source/github/bcullman/AzDO-Multi-Org-PR-View/sample-config.yml) to `config.yml`.
2. Set your Azure DevOps PAT in an environment variable.
3. Add your organizations, PATs, and reviewer groups to `config.yml`.
4. Run the script in discover mode first. For why this is recommended, see [Performance Considerations](#performance-considerations):

```powershell
.\PR-ospector.ps1 -Mode Discover
```

5. Review the output. In YAML config mode, `Discover` also writes any newly found `projects:` entries into `config.yml` automatically.
6. After that, run the script normally:

```powershell
.\PR-ospector.ps1
```

By default, the script looks for `config.yml` in the current directory.

If you want to point at a different file:

```powershell
.\PR-ospector.ps1 -ConfigPath .\config.yml
```

## Performance Considerations
Searching all supplied Azure DevOps organizations and projects for PRs assigned to you can take time. To keep normal runs faster, `PR-ospector.ps1` only searches the projects listed in `config.yml`.

That creates a first-run problem if you are not yet sure which projects you are being called out in. `Discover` mode is meant to solve that. It performs an exhaustive project search across each configured organization, finds projects with matching PR activity, and adds those projects to `config.yml` for future configured-mode runs.

In other words, `Discover` is the slower bootstrap pass, and normal configured mode is the faster day-to-day view.

Group discovery is not exhaustive today. The script assumes you will manage the reviewer groups in `config.yml` yourself. A future version may expand discovery for groups as well, but right now `Discover` helps build your project list, not your group list.

## Usage
Set your PAT in PowerShell:

```powershell
$env:PAT_AZDO = "your-pat-here"
```

Then run:

```powershell
.\PR-ospector.ps1
```

To run the live dashboard with an automatic refresh countdown:

```powershell
.\PR-ospector.ps1 -Watch
```

Useful options:
- `-ConfigPath .\config.yml` to use a different config file
- `-Theme QuietSlate` to choose a built-in color theme for watch or one-shot output
- `-Watch` to keep the dashboard open, refresh on the configured interval, and accept the configured refresh key for an immediate refresh
- `-RefreshSeconds 300` to override `watch.refreshSeconds` for the current watch run
- `-RefreshKey F5` to override `watch.refreshKey` for the current watch run
- `-ToolbarPosition Top` to pin the watch toolbar above the PR list; `Bottom` is the default
- `-ToolbarZones @{Left=@('Name','Updated','Next','Status'); Center=@(); Right=@('Position','Refresh','Quit')}` to override toolbar groups
- `-Mode Discover` to scan all visible projects and write newly found `projects:` entries back into YAML config
- `-View Both` to show both created and requested-review sections
- `-View Created` to show only PRs created by the authenticated user
- `-View ReviewRequested` to show only PRs where review is requested from the authenticated user or configured groups
- `-ReviewState Pending` to keep requested-review results limited to actionable review requests; this is the default
- `-ReviewState All` to include all open requested-review PRs and label their current review status

Direct usage without config is also supported:

```powershell
.\PR-ospector.ps1 -Org org1 -Pat "$env:PAT_AZDO" -Groups AD-Group
```

To see every open requested-review PR instead of only actionable ones:

```powershell
.\PR-ospector.ps1 -View ReviewRequested -ReviewState All
```

When `-Org` is provided, the script uses direct parameters instead of `config.yml`.

Watch mode requires an interactive console because it reads key presses and updates the countdown in place. Press the configured refresh key, `r` by default, to refresh immediately. Press `q` to quit. `-Watch -Mode Discover` is blocked because Discover mode can update YAML config.

The **toolbar** is the pinned strip containing the `PR-ospector` name, Updated/Next times,
refresh/quit shortcuts, and line counter. It also displays Loading/Refreshing status during retrieval.
The default `Mocha` theme uses a dark violet background, soft neutral labels and values, and a
green countdown. Section headings use blue; action keys and PR URLs share the same purple.
Choose a theme with the top-level YAML `theme` setting or `-Theme`:

| Theme | Appearance |
| --- | --- |
| `Mocha` | Dark violet toolbar, green countdown, blue headings; the default. |
| `QuietSlate` | Slate toolbar, neutral countdown, muted-blue headings. |
| `LualineBlocks` | Dark toolbar with separate name/counter backgrounds, mint countdown, subdued headings. |

For example, `./PR-ospector.ps1 -Watch -Theme LualineBlocks` overrides the configured theme.
The theme applies to loading, refreshing, retained/reflowed output, and one-shot output.
Theme selection is fixed for that run. Review-status colors and the shared purple action color
stay consistent across themes, and theme changes preserve the toolbar's content and layout.

Toolbar items are assigned to left, center, and right zones. The left zone aligns left, the center
zone stays centered on the entire window, and the right zone aligns right. The default grouping
is shown under `watch.toolbar` above. Change those lists to move or reorder items; omitted items
are hidden, empty or missing zones are allowed, and each item may appear only once.

Available items are `Name`, `Updated`, `Next`, `Refresh`, `Quit`, `Position` (the line counter and
pending-results hint), and `Status` (Loading/Refreshing plus the spinner). During retrieval,
`Name`, `Status`, and `Quit` are shown in their assigned zones. The remaining items appear when
results are displayed. A `-ToolbarZones` override takes precedence over YAML settings.

Toolbar content has one space of padding inside each end of its full-width background.
Items within each zone are separated by two spaces. Space between zones grows and shrinks
with the window, with at least two spaces between adjacent
groups. The renderer calculates the width needed to preserve all three anchors. Below that width
it uses two toolbar rows, keeping whole groups aligned where possible. At smaller widths it wraps
the complete text; if two rows cannot contain everything, it shows the required column count
instead of silently truncating items. The default grouping fits one row at 80 columns with the
example's two-digit line counter. Longer counters, keys, or status messages can require more room.

Watch mode keeps the toolbar pinned below a continuously scrolling PR list by default. Use
`-Watch -ToolbarPosition Top` or YAML `watch.toolbarPosition: Top` to place it above the list.
An explicit `-ToolbarPosition` takes precedence over YAML. Loading and refreshing use the
selected position too. Use the mouse wheel in Windows Terminal, Up/Down arrows, PageUp/PageDown,
or Home/End to browse the list. Space also scrolls down one screen; Shift+Space scrolls up one
screen. PR-ospector manages this scrolling;
the terminal's history scrollbar is not used for navigating PRs. The configured refresh key takes
precedence over a scrolling key, including Space when configured as the refresh key.

At startup, `Loading...` appears immediately in the toolbar's Status zone with an animated dot
spinner while the first results are fetched. Manual and timed refreshes show `Refreshing...` in
the same zone. The dashboard replaces it when results are ready. Watch mode temporarily uses UTF-8 console output so the dots
render correctly, and restores the previous output encoding when it exits.
Press `q` during loading to cancel the fetch and quit immediately, including during refresh.

Resizing reflows the complete retained output and preserves your reading position. Automatic
refreshes keep the displayed snapshot stable while you are scrolled down; Home loads the latest
pending results, while manual refresh fetches results and returns to the top. The Updated timestamp
describes the displayed snapshot. Quitting restores the previous shell display.

## Scheduled Discover Task
To run Discover mode headless on a schedule, use the following to configure a scheduled task (update $repoPath as needed):

```powershell
$repoPath    = '<path_to_repo>\PR-actical-Tools'
$conhost     = "$env:SystemRoot\System32\conhost.exe"
$pwsh        = 'C:\Program Files\PowerShell\7\pwsh.exe'
$script      = Join-Path $repoPath 'PR-ospector.ps1'
$config      = Join-Path $repoPath 'config.yml'
$startAt     = (Get-Date).Date.AddDays(1).AddHours(7) # start tomorrow at 7:00 AM
$repeatEvery = New-TimeSpan -Hours 2
$repeatFor   = New-TimeSpan -Hours 12

$action = New-ScheduledTaskAction `
    -Execute $conhost `
    -Argument "--headless `"$pwsh`" -NoProfile -NonInteractive -File `"$script`" -ConfigPath `"$config`" -Mode Discover" `
    -WorkingDirectory $repoPath

$trigger = New-ScheduledTaskTrigger `
    -Once `
    -At $startAt `
    -RepetitionInterval $repeatEvery `
    -RepetitionDuration $repeatFor

Set-ScheduledTask `
    -TaskName 'pr-ospector refresh' `
    -Action $action `
    -Trigger $trigger
```

This updates the existing `pr-ospector refresh` task to start tomorrow at 7:00 AM and repeat every two hours for 12 hours.

Adjust the schedule variables as needed. PAT environment variables must be persistent and available to the task's account; session-only values are not inherited.

Normal output is grouped above the org level like this:

```text
── PRs CREATED BY ME ─────────────────────
...

── PRs TO REVIEW ─────────────────────────
...
```

By default, the `PRs TO REVIEW` section is an actionable review view. It keeps PRs visible when they:
- still need a review vote
- are in `Waiting for author`
- need re-review after new commits, when Azure DevOps marks the reviewer entry accordingly

Settled approvals, declines, and rejects are hidden from the default `PRs TO REVIEW` view. Use `-ReviewState All` when you want the broader open-review view instead.

Requested-review entries include a compact `Review:` label such as:
- `Draft`
- `Review Needed`
- `Waiting for author`
- `Re-review Needed`
- `Approved`
- `Approved with suggestions`
- `Rejected`
- `Declined`
