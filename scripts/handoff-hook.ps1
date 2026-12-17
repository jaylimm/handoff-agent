<#
.SYNOPSIS
    Optional lifecycle hook handler for handoff-agent (Antigravity SessionStart; Claude Code PreCompact).

.DESCRIPTION
    Reads a hook JSON payload from stdin and writes a JSON response to stdout:
    - Always exits 0 and emits {} if HANDOFF_HOOKS=0, no saved note exists, or any error occurs.
    - Antigravity SessionStart: injects a zero-model-token UI reminder (systemMessage: "", metadata.user_markdown)
      only when a matching handoff note exists for the workspace.
    - Claude Code PreCompact: runs `handoff.ps1 save -AutoDraft` silently to write a safety snapshot outside the repo,
      then emits {}.
    - Never creates or modifies any file inside the user's project repository.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

function Write-EmptyAndExit {
    Write-Output '{}'
    exit 0
}

try {
    if ($env:HANDOFF_HOOKS -eq '0') { Write-EmptyAndExit }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $stdinStream = [Console]::OpenStandardInput()
    $reader = New-Object System.IO.StreamReader($stdinStream, $utf8NoBom)
    try {
        $raw = $reader.ReadToEnd()
    } finally {
        $reader.Dispose()
    }

    if ([string]::IsNullOrWhiteSpace($raw)) { Write-EmptyAndExit }

    $payload = $raw | ConvertFrom-Json
    if ($null -eq $payload) { Write-EmptyAndExit }

    $hasCamelEvent = $null -ne $payload.PSObject.Properties['hookEventName']
    $hasConvId     = $null -ne $payload.PSObject.Properties['conversationId']
    $hasSnakeEvent = $null -ne $payload.PSObject.Properties['hook_event_name']

    $isAntigravity = $hasCamelEvent -or $hasConvId
    $eventName = if ($hasCamelEvent -and $payload.hookEventName) {
        [string]$payload.hookEventName
    } elseif ($hasSnakeEvent -and $payload.hook_event_name) {
        [string]$payload.hook_event_name
    } else {
        ''
    }

    if ($eventName -notin @('SessionStart', 'PreCompact')) { Write-EmptyAndExit }
    # SessionStart reminders are Antigravity-only (0 model tokens); Claude Code would add them to model context.
    if ($eventName -eq 'SessionStart' -and -not $isAntigravity) { Write-EmptyAndExit }

    $cwd = $null
    if ($null -ne $payload.PSObject.Properties['cwd'] -and -not [string]::IsNullOrWhiteSpace([string]$payload.cwd)) {
        $cwd = [string]$payload.cwd
    } elseif ($null -ne $payload.PSObject.Properties['workspacePaths'] -and $payload.workspacePaths) {
        foreach ($wp in @($payload.workspacePaths)) {
            if (-not [string]::IsNullOrWhiteSpace([string]$wp)) {
                $cwd = [string]$wp
                break
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($cwd) -or -not (Test-Path -LiteralPath $cwd)) { Write-EmptyAndExit }

    $home_ = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
    $handoffDir = if ($env:HANDOFF_DIR) { $env:HANDOFF_DIR } else { Join-Path $home_ '.copilot\handoffs' }

    # Fast-path exit on SessionStart when no handoffs directory or saved notes exist.
    if ($eventName -eq 'SessionStart') {
        if (-not (Test-Path -LiteralPath $handoffDir)) { Write-EmptyAndExit }
        $anyNote = Get-ChildItem -LiteralPath $handoffDir -Filter '*.md' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '\.(prev(\.\d+)?|draft|auto-draft|facts|facts\.archive)\.md$' } |
            Select-Object -First 1
        if (-not $anyNote) { Write-EmptyAndExit }
    }

    $candidates = @(
        (Join-Path $PSScriptRoot 'handoff.ps1'),
        (Join-Path $PSScriptRoot '..\skills\handoff-save\scripts\handoff.ps1'),
        (Join-Path $home_ '.claude\skills\handoff-save\scripts\handoff.ps1'),
        (Join-Path $home_ '.agents\skills\handoff-save\scripts\handoff.ps1')
    )
    $handoffScript = $null
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) {
            $handoffScript = (Resolve-Path -LiteralPath $c).Path
            break
        }
    }
    if (-not $handoffScript) { Write-EmptyAndExit }

    $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell' }

    if ($eventName -eq 'PreCompact') {
        $ErrorActionPreference = 'Continue'
        & $psExe -NoProfile -ExecutionPolicy Bypass -File $handoffScript save -AutoDraft -Folder $cwd 2>$null | Out-Null
        Write-EmptyAndExit
    }

    # SessionStart: inspect current workspace handoff status.
    $ErrorActionPreference = 'Continue'
    $infoLines = @(& $psExe -NoProfile -ExecutionPolicy Bypass -File $handoffScript info -Folder $cwd 2>$null)
    $infoExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'

    if ($infoExit -ne 0 -or $infoLines.Count -eq 0) { Write-EmptyAndExit }

    $noteExistsLine = $infoLines | Where-Object { $_ -match '^Note exists:\s+yes\b' } | Select-Object -First 1
    if (-not $noteExistsLine) { Write-EmptyAndExit }

    $repoMatchLine = $infoLines | Where-Object { $_ -match '^Repo match:\s+' } | Select-Object -First 1
    if ($repoMatchLine -and $repoMatchLine -notmatch '^Repo match:\s+yes\b') { Write-EmptyAndExit }

    $savedAt = ''
    if ($noteExistsLine -match 'saved\s+([^,\)]+)') {
        $savedAt = $Matches[1].Trim()
    }

    $sinceLine     = $infoLines | Where-Object { $_ -match '^Since save:\s+' } | Select-Object -First 1
    $worktreeLine  = $infoLines | Where-Object { $_ -match '^Worktree:\s+' } | Select-Object -First 1
    $branchLine    = $infoLines | Where-Object { $_ -match '^Branch note:\s+' } | Select-Object -First 1
    $autoDraftLine = $infoLines | Where-Object { $_ -match '^Auto-draft exists:\s+yes\b' } | Select-Object -First 1

    $statusParts = New-Object System.Collections.Generic.List[string]
    if ($savedAt) { $statusParts.Add("saved $savedAt") }
    if ($sinceLine -and ($sinceLine -match 'HEAD unchanged') -and $worktreeLine -and ($worktreeLine -match 'unchanged since save')) {
        $statusParts.Add('repo unchanged')
    } elseif ($branchLine) {
        $statusParts.Add('branch changed')
    } elseif (($worktreeLine -and $worktreeLine -match 'changed since save') -or ($sinceLine -and $sinceLine -notmatch 'HEAD unchanged')) {
        $statusParts.Add('changes since save')
    }
    if ($autoDraftLine) { $statusParts.Add('newer auto-draft available') }

    $detail = if ($statusParts.Count -gt 0) { " ($($statusParts -join ', '))" } else { '' }
    $msg = "Handoff note available$detail. Run ``/handoff-resume`` to load context or ``/handoff-view`` to inspect."

    $step = [ordered]@{
        systemMessage = [ordered]@{
            systemMessage = ''
            metadata      = [ordered]@{
                user_markdown = $msg
            }
        }
    }
    $out = [ordered]@{
        injectSteps = @($step)
    }
    Write-Output ($out | ConvertTo-Json -Depth 6 -Compress)
    exit 0
} catch {
    Write-EmptyAndExit
}
