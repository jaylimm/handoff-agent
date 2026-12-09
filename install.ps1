<#
.SYNOPSIS
    Installs, updates, diagnoses, or uninstalls handoff-agent skills, agents, plugin bundles, and optional hooks for
    VS Code, VS Code Insiders, Copilot CLI, Codex, Claude Code, and Antigravity. Works in Windows PowerShell 5.1 and PowerShell 7.

.DESCRIPTION
    Copies standalone handoff-* skill folders (each with its own scripts\handoff.ps1) and agents/plugins only for
    tools found on this PC (or selected via -Tools). Saved notes and project facts are never touched, and no files
    are ever written into user project repositories.

      %USERPROFILE%\.agents\skills\handoff-*                 VS Code, VS Code Insiders, Copilot CLI, Codex
      %USERPROFILE%\.claude\skills\handoff-*                 Claude Code (optional hooks in ~/.claude/settings.json)
      %USERPROFILE%\.gemini\config\plugins\handoff-agent\    Antigravity plugin bundle (skills, agent, optional hook)
      %APPDATA%\Code\User\prompts\handoff.agent.md           @Handoff agent for VS Code
      %APPDATA%\Code - Insiders\User\prompts\handoff.agent.md @Handoff agent for VS Code Insiders

    Legacy copies in %USERPROFILE%\.copilot\skills\handoff-* and loose Antigravity copies in
    %USERPROFILE%\.gemini\config\skills\handoff-* and %USERPROFILE%\.gemini\config\agents\handoff.md are cleaned up
    automatically to prevent duplicate commands.

.PARAMETER Uninstall
    Remove installed handoff skills, agents, plugin bundles, and wired hooks. Saved notes and facts are kept.

.PARAMETER Tools
    Limit installation or uninstallation to specific tools (e.g. 'Antigravity', 'Claude Code', 'VS Code',
    'VS Code Insiders', 'Copilot CLI', 'Codex'). Case-insensitive aliases like 'agy', 'claude', 'vscode',
    'vscode-insiders', 'copilot', 'codex' are accepted.

.PARAMETER WithHooks
    Opt in to lifecycle hooks: enables hooks.json in the Antigravity plugin bundle (0-token SessionStart UI reminder)
    and wires a PreCompact safety-snapshot hook in %USERPROFILE%\.claude\settings.json. Once wired, later updates
    without -WithHooks keep hooks enabled; pass -WithoutHooks to disable them or -Uninstall to remove everything.

.PARAMETER WithoutHooks
    Disable previously enabled lifecycle hooks (sets Antigravity hooks.json enabled=false and unwires Claude Code
    settings.json hooks) while keeping skills, agents, and the Antigravity plugin bundle installed. Cannot be combined
    with -WithHooks.

.PARAMETER Doctor
    Run read-only diagnostics checking PowerShell, git, HANDOFF_DIR, detected tools, installed files, hook status,
    stale copies, and duplicate/legacy installations.

.EXAMPLE
    .\install.ps1
.EXAMPLE
    .\install.ps1 -Tools Antigravity, 'Claude Code' -WithHooks
.EXAMPLE
    .\install.ps1 -WhatIf
.EXAMPLE
    .\install.ps1 -Doctor
.EXAMPLE
    .\install.ps1 -Uninstall
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Uninstall,
    [string[]]$Tools,
    [switch]$WithHooks,
    [switch]$WithoutHooks,
    [switch]$Doctor
)

$ErrorActionPreference = 'Stop'
if ($WithHooks -and $WithoutHooks) {
    throw 'Cannot combine -WithHooks and -WithoutHooks.'
}
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$repo = $PSScriptRoot
$home_ = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$appData = $env:APPDATA
$handoffDir = if ($env:HANDOFF_DIR) { $env:HANDOFF_DIR } else { Join-Path $home_ '.copilot\handoffs' }

$skills = @(Get-ChildItem -LiteralPath (Join-Path $repo 'skills') -Directory | Where-Object { $_.Name -like 'handoff-*' } | Sort-Object Name)
if (-not $skills) { throw "No handoff-* skills found in $repo\skills." }

$coreScriptSource = Join-Path $repo 'skills\handoff-save\scripts\handoff.ps1'
if (-not (Test-Path -LiteralPath $coreScriptSource)) { throw "Core helper script not found: $coreScriptSource" }
$hookScriptSource = Join-Path $repo 'scripts\handoff-hook.ps1'
$hooksJsonSource  = Join-Path $repo 'hooks.json'
$agyManifestSource = Join-Path $repo '.antigravity-plugin\plugin.json'
$agyAgentSource    = Join-Path $repo 'agents\handoff.md'
$vscAgentSource    = Join-Path $repo 'com.github.copilot\agents\handoff.agent.md'

function Test-Tool([string[]]$Paths, [string[]]$Commands) {
    foreach ($p in $Paths) {
        if (-not [string]::IsNullOrWhiteSpace($p) -and (Test-Path -LiteralPath $p)) { return $true }
    }
    foreach ($c in $Commands) {
        if ($c -and (Get-Command $c -ErrorAction SilentlyContinue)) { return $true }
    }
    return $false
}

function Resolve-ToolName([string]$InputName) {
    $norm = ($InputName -replace '[_-]+', ' ').Trim().ToLowerInvariant()
    switch ($norm) {
        'vs code'          { return 'VS Code' }
        'vscode'           { return 'VS Code' }
        'code'             { return 'VS Code' }
        'vs code insiders' { return 'VS Code Insiders' }
        'vscode insiders'  { return 'VS Code Insiders' }
        'insiders'         { return 'VS Code Insiders' }
        'copilot cli'      { return 'Copilot CLI' }
        'copilot'          { return 'Copilot CLI' }
        'codex'            { return 'Codex' }
        'claude code'      { return 'Claude Code' }
        'claude'           { return 'Claude Code' }
        'antigravity'      { return 'Antigravity' }
        'agy'              { return 'Antigravity' }
        default {
            throw "Unknown tool '$InputName'. Valid tools: VS Code, VS Code Insiders, Copilot CLI, Codex, Claude Code, Antigravity."
        }
    }
}

$allToolNames = @('VS Code', 'VS Code Insiders', 'Copilot CLI', 'Codex', 'Claude Code', 'Antigravity')
$detected = [ordered]@{
    'VS Code'          = Test-Tool @(if ($appData) { Join-Path $appData 'Code' }) @()
    'VS Code Insiders' = Test-Tool @(if ($appData) { Join-Path $appData 'Code - Insiders' }) @()
    # Never check bare ~/.copilot: handoff.ps1 creates ~/.copilot/handoffs for every tool.
    'Copilot CLI'      = Test-Tool @(
        (Join-Path $home_ '.copilot\config.json'),
        (Join-Path $home_ '.copilot\lsp-config.json'),
        (Join-Path $home_ '.copilot\mcp-config.json'),
        (Join-Path $home_ '.copilot\logs'),
        (Join-Path $home_ '.copilot\command-history-state.json')
    ) @('copilot')
    'Codex'            = Test-Tool @((Join-Path $home_ '.codex')) @('codex')
    'Claude Code'      = Test-Tool @((Join-Path $home_ '.claude')) @('claude')
    # Require Antigravity-specific folders so a Gemini CLI-only ~/.gemini folder is not misdetected.
    'Antigravity'      = Test-Tool @((Join-Path $home_ '.gemini\antigravity'), (Join-Path $home_ '.gemini\config')) @()
}

$requestedTools = @()
if ($Tools) {
    $seen = @{}
    foreach ($entry in $Tools) {
        foreach ($piece in ($entry -split ',')) {
            $trimmed = $piece.Trim()
            if (-not $trimmed) { continue }
            $resolved = Resolve-ToolName $trimmed
            if (-not $seen.ContainsKey($resolved)) {
                $seen[$resolved] = $true
                $requestedTools += $resolved
            }
        }
    }
}

$activeTools = [ordered]@{}
foreach ($k in $allToolNames) {
    if ($requestedTools.Count -gt 0) {
        $activeTools[$k] = ($requestedTools -contains $k)
    } elseif ($Uninstall) {
        $activeTools[$k] = $true
    } else {
        $activeTools[$k] = $detected[$k]
    }
}

$agentsSkillsDir    = Join-Path $home_ '.agents\skills'
$claudeSkillsDir    = Join-Path $home_ '.claude\skills'
$claudeSettingsPath = Join-Path $home_ '.claude\settings.json'
$claudeHookDest     = Join-Path $claudeSkillsDir 'handoff-save\scripts\handoff-hook.ps1'
$agyPluginDir       = Join-Path $home_ '.gemini\config\plugins\handoff-agent'
$agyLegacySkillsDir = Join-Path $home_ '.gemini\config\skills'
$agyLegacyAgentPath = Join-Path $home_ '.gemini\config\agents\handoff.md'
$legacyCopilotDir   = Join-Path $home_ '.copilot\skills'

$vscAgentTargets = @()
if ($appData) {
    $vscAgentTargets += [pscustomobject]@{ Tool = 'VS Code';          Path = Join-Path $appData 'Code\User\prompts\handoff.agent.md' }
    $vscAgentTargets += [pscustomobject]@{ Tool = 'VS Code Insiders'; Path = Join-Path $appData 'Code - Insiders\User\prompts\handoff.agent.md' }
}

function Test-EntryExists([string]$Path) {
    # GetAttributes detects broken junctions/symlinks where Test-Path returns false.
    try {
        $null = [IO.File]::GetAttributes($Path)
        return $true
    } catch {
        return $false
    }
}

function Remove-Installed([string]$Path) {
    try { $attr = [IO.File]::GetAttributes($Path) } catch { return $false }
    if ($attr -band [IO.FileAttributes]::ReparsePoint) {
        # Delete only the junction/symlink itself, never what it points to.
        if ($attr -band [IO.FileAttributes]::Directory) { [IO.Directory]::Delete($Path) } else { [IO.File]::Delete($Path) }
    } elseif ($attr -band [IO.FileAttributes]::Directory) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    } else {
        Remove-Item -LiteralPath $Path -Force
    }
    return $true
}

function Remove-SkillsInDir {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Uses the script-level $PSCmdlet so -WhatIf on install.ps1 applies.')]
    param([string]$Dir, [string]$Reason)
    $n = 0
    foreach ($s in $skills) {
        $p = Join-Path $Dir $s.Name
        if (-not (Test-EntryExists $p)) { continue }
        if ($PSCmdlet.ShouldProcess($p, $Reason)) {
            if (Remove-Installed $p) { $n++ }
        }
    }
    return $n
}

function Install-SkillSetRaw([string]$TargetDir) {
    New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null
    foreach ($s in $skills) {
        $dest = Join-Path $TargetDir $s.Name
        $null = Remove-Installed $dest
        Copy-Item -LiteralPath $s.FullName -Destination $dest -Recurse
        # Copy the full core script into EVERY skill so each installed skill is standalone (no .. traversal).
        $scriptsDir = Join-Path $dest 'scripts'
        New-Item -ItemType Directory -Force -Path $scriptsDir | Out-Null
        Copy-Item -LiteralPath $coreScriptSource -Destination (Join-Path $scriptsDir 'handoff.ps1') -Force
        Get-ChildItem -LiteralPath $dest -Recurse -Filter '*.ps1' -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue
    }
}

function Get-FileSha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return -join ($sha.ComputeHash([IO.File]::ReadAllBytes($Path)) | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

function Get-JsonMember($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $null
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $null
}

function Test-IsHandoffHookGroup($Group) {
    if ($null -eq $Group) { return $false }
    $inner = Get-JsonMember $Group 'hooks'
    if ($inner) {
        foreach ($h in @($inner)) {
            if ([string](Get-JsonMember $h 'command') -match 'handoff-hook\.ps1') { return $true }
        }
    }
    return ([string](Get-JsonMember $Group 'command') -match 'handoff-hook\.ps1')
}

function ConvertTo-OrderedMap($Obj) {
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        $m = [ordered]@{}
        foreach ($k in $Obj.Keys) { $m[$k] = ConvertTo-OrderedMap $Obj[$k] }
        return $m
    }
    if ($Obj -is [PSCustomObject]) {
        $m = [ordered]@{}
        foreach ($p in $Obj.PSObject.Properties) { $m[$p.Name] = ConvertTo-OrderedMap $p.Value }
        return $m
    }
    if (($Obj -is [System.Collections.IEnumerable]) -and -not ($Obj -is [string])) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Obj) { $null = $list.Add((ConvertTo-OrderedMap $item)) }
        return , $list.ToArray()
    }
    return $Obj
}

function Update-ClaudeSettingsHooks {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Uses the script-level $PSCmdlet so -WhatIf on install.ps1 applies.')]
    param([string]$SettingsPath, [string]$HookScriptPath, [bool]$InstallMode)
    $exists = Test-Path -LiteralPath $SettingsPath
    if (-not $InstallMode -and -not $exists) { return $false }

    $rootObj = [ordered]@{}
    if ($exists) {
        $rawText = [IO.File]::ReadAllText($SettingsPath, $Utf8NoBom)
        if (-not [string]::IsNullOrWhiteSpace($rawText)) {
            $parsed = $rawText | ConvertFrom-Json
            $rootObj = ConvertTo-OrderedMap $parsed
            if (-not ($rootObj -is [System.Collections.IDictionary])) {
                throw "Existing Claude settings file is not a JSON object: $SettingsPath"
            }
        }
    }

    $hooksMap = if ($rootObj.Contains('hooks') -and ($rootObj['hooks'] -is [System.Collections.IDictionary])) {
        $rootObj['hooks']
    } else {
        [ordered]@{}
    }

    # Claude Code only gets PreCompact; SessionStart is listed so stale v0.3.0-pre entries are always removed.
    $events = @(
        @{ Name = 'SessionStart'; Timeout = 10; Wire = $false },
        @{ Name = 'PreCompact';   Timeout = 15; Wire = $true }
    )
    $hookCmd = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$HookScriptPath`""
    $changed = $false

    foreach ($ev in $events) {
        $evName = $ev.Name
        $existingGroups = if ($hooksMap.Contains($evName) -and $null -ne $hooksMap[$evName]) { @($hooksMap[$evName]) } else { @() }
        $kept = New-Object System.Collections.ArrayList
        $removedAny = $false
        foreach ($g in $existingGroups) {
            if (Test-IsHandoffHookGroup $g) {
                $removedAny = $true
            } else {
                $null = $kept.Add($g)
            }
        }

        if ($InstallMode -and $ev.Wire) {
            $newGroup = [ordered]@{
                hooks = @(
                    [ordered]@{
                        type    = 'command'
                        command = $hookCmd
                        timeout = $ev.Timeout
                    }
                )
            }
            $null = $kept.Add($newGroup)
            $hooksMap[$evName] = $kept.ToArray()
            $changed = $true
        } else {
            if ($removedAny) {
                $changed = $true
                if ($kept.Count -gt 0) {
                    $hooksMap[$evName] = $kept.ToArray()
                } else {
                    $hooksMap.Remove($evName)
                }
            }
        }
    }

    if (-not $changed) { return $false }

    if ($hooksMap.Count -gt 0) {
        $rootObj['hooks'] = $hooksMap
    } else {
        $rootObj.Remove('hooks')
    }

    $action = if ($InstallMode) { 'Wire handoff-agent PreCompact hook' } else { 'Unwire handoff-agent hooks' }
    if ($PSCmdlet.ShouldProcess($SettingsPath, $action)) {
        New-Item -ItemType Directory -Force -Path (Split-Path $SettingsPath) | Out-Null
        $json = $rootObj | ConvertTo-Json -Depth 12
        [IO.File]::WriteAllText($SettingsPath, $json + "`n", $Utf8NoBom)
        return $true
    }
    return $false
}

function Test-DirectoryWritable([string]$Dir) {
    $probeDir = $Dir
    while ($probeDir -and -not (Test-Path -LiteralPath $probeDir -PathType Container)) {
        $parent = Split-Path -Path $probeDir -Parent
        if ($parent -eq $probeDir) { $probeDir = $null; break }
        $probeDir = $parent
    }
    if (-not $probeDir) { return $false }
    $probeFile = Join-Path $probeDir (".handoff-doctor-$PID-" + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp')
    try {
        $fs = [IO.File]::Open($probeFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $fs.Dispose()
        return $true
    } catch {
        return $false
    } finally {
        if (Test-Path -LiteralPath $probeFile) {
            Remove-Item -LiteralPath $probeFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-Doctor {
    $warnings = 0
    $coreHash = Get-FileSha256 $coreScriptSource
    $hookHash = Get-FileSha256 $hookScriptSource

    Write-Host '=== handoff-agent Doctor ==='
    Write-Host "PowerShell:   $($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"
    $ep = Get-ExecutionPolicy
    if ($ep -in 'Restricted', 'AllSigned') {
        Write-Host "Exec policy:  $ep (WARNING: skills pass -ExecutionPolicy Bypass, which works unless GPO blocks it)"
        $warnings++
    } else {
        Write-Host "Exec policy:  $ep"
    }

    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $ErrorActionPreference = 'Continue'
        $gitVer = (& git --version 2>$null) | Select-Object -First 1
        $ErrorActionPreference = 'Stop'
        Write-Host "Git:          $gitVer"
    } else {
        Write-Host 'Git:          NOT FOUND (WARNING: repo/branch drift checks require git)'
        $warnings++
    }

    $handoffWritable = Test-DirectoryWritable $handoffDir
    if (Test-Path -LiteralPath $handoffDir) {
        $noteFiles = @(Get-ChildItem -LiteralPath $handoffDir -Filter '*.md' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '\.(prev(\.\d+)?|draft|auto-draft|facts|facts\.archive)\.md$' })
        $factFiles = @(Get-ChildItem -LiteralPath $handoffDir -Filter '*.facts.md' -ErrorAction SilentlyContinue)
        $writeNote = if ($handoffWritable) { 'writable' } else { 'WARNING: NOT WRITABLE' }
        if (-not $handoffWritable) { $warnings++ }
        Write-Host "Handoff dir:  $handoffDir (exists, $writeNote; $($noteFiles.Count) note(s), $($factFiles.Count) facts file(s))"
    } else {
        $writeNote = if ($handoffWritable) { 'parent writable; will be created on first save' } else { 'WARNING: parent directory is NOT WRITABLE' }
        if (-not $handoffWritable) { $warnings++ }
        Write-Host "Handoff dir:  $handoffDir ($writeNote)"
    }

    # In-repo 4-way handoff.ps1 byte parity check
    $repoDrift = @()
    foreach ($s in $skills) {
        $repoCopy = Join-Path $s.FullName 'scripts\handoff.ps1'
        if (-not (Test-Path -LiteralPath $repoCopy) -or (Get-FileSha256 $repoCopy) -ne $coreHash) {
            $repoDrift += $s.Name
        }
    }
    if ($repoDrift.Count -gt 0) {
        Write-Host "Repo scripts: WARNING: skills/*/scripts/handoff.ps1 copies differ from handoff-save ($($repoDrift -join ', '))"
        $warnings++
    } else {
        Write-Host "Repo scripts: OK ($($skills.Count)/$($skills.Count) in-repo handoff.ps1 copies identical)"
    }

    Write-Host ''
    Write-Host 'Tools detected:'
    foreach ($k in $allToolNames) {
        Write-Host ("  {0,-18} {1}" -f $k, $(if ($detected[$k]) { 'yes' } else { 'no' }))
    }

    Write-Host ''
    Write-Host 'Installations:'
    # 1. Shared ~/.agents/skills
    $agentsInstalled = @($skills | Where-Object { Test-Path -LiteralPath (Join-Path $agentsSkillsDir $_.Name) })
    if ($agentsInstalled.Count -gt 0) {
        $stale = @()
        $missingScript = @()
        foreach ($s in $agentsInstalled) {
            $sp = Join-Path (Join-Path $agentsSkillsDir $s.Name) 'scripts\handoff.ps1'
            if (-not (Test-Path -LiteralPath $sp)) { $missingScript += $s.Name }
            elseif ((Get-FileSha256 $sp) -ne $coreHash) { $stale += $s.Name }
        }
        $status = "$($agentsInstalled.Count)/$($skills.Count) skills"
        if ($missingScript.Count -gt 0) { $status += " [WARNING: missing standalone script in $($missingScript -join ', ')]"; $warnings++ }
        if ($stale.Count -gt 0) { $status += " [WARNING: outdated script in $($stale -join ', ') - re-run install.ps1]"; $warnings++ }
        Write-Host "  $agentsSkillsDir : $status"
    } else {
        Write-Host "  $agentsSkillsDir : not installed"
    }

    # 2. Claude Code (always inspect settings.json for dangling hooks even if skills are absent)
    $claudeHasStart = $false
    $claudeHasCompact = $false
    $claudeSettingsUnreadable = $false
    if (Test-Path -LiteralPath $claudeSettingsPath) {
        try {
            $cs = [IO.File]::ReadAllText($claudeSettingsPath, $Utf8NoBom) | ConvertFrom-Json
            foreach ($g in @(Get-JsonMember (Get-JsonMember $cs 'hooks') 'SessionStart')) {
                if (Test-IsHandoffHookGroup $g) { $claudeHasStart = $true }
            }
            foreach ($g in @(Get-JsonMember (Get-JsonMember $cs 'hooks') 'PreCompact')) {
                if (Test-IsHandoffHookGroup $g) { $claudeHasCompact = $true }
            }
        } catch {
            $claudeSettingsUnreadable = $true
        }
    }

    $claudeInstalled = @($skills | Where-Object { Test-Path -LiteralPath (Join-Path $claudeSkillsDir $_.Name) })
    if ($claudeInstalled.Count -gt 0) {
        $stale = @()
        foreach ($s in $claudeInstalled) {
            $sp = Join-Path (Join-Path $claudeSkillsDir $s.Name) 'scripts\handoff.ps1'
            if (-not (Test-Path -LiteralPath $sp) -or (Get-FileSha256 $sp) -ne $coreHash) { $stale += $s.Name }
        }
        $hookState = 'hooks off'
        if ($claudeSettingsUnreadable) {
            $hookState = 'WARNING: unreadable settings.json'
            $warnings++
        } else {
            if ($claudeHasCompact) {
                $hookState = 'PreCompact hook wired'
                if (-not (Test-Path -LiteralPath $claudeHookDest)) {
                    $hookState += ' [WARNING: missing installed handoff-hook.ps1 - re-run install.ps1 -WithHooks]'
                    $warnings++
                } elseif ($hookHash -and (Get-FileSha256 $claudeHookDest) -ne $hookHash) {
                    $hookState += ' [WARNING: outdated installed handoff-hook.ps1 - re-run install.ps1]'
                    $warnings++
                }
            }
            if ($claudeHasStart) { $hookState += ' [WARNING: legacy SessionStart hook present; re-run install to remove it]'; $warnings++ }
        }
        $status = "$($claudeInstalled.Count)/$($skills.Count) skills ($hookState)"
        if ($stale.Count -gt 0) { $status += " [WARNING: outdated/missing script in $($stale -join ', ')]"; $warnings++ }
        Write-Host "  $claudeSkillsDir : $status"
    } else {
        $danglingNote = ''
        if ($claudeSettingsUnreadable) {
            $danglingNote = " [WARNING: unreadable $claudeSettingsPath]"
            $warnings++
        } elseif ($claudeHasCompact -or $claudeHasStart) {
            $danglingNote = " [WARNING: dangling handoff-hook.ps1 entry in $claudeSettingsPath while Claude skills are not installed - run install.ps1 -Uninstall -Tools 'Claude Code']"
            $warnings++
        }
        Write-Host "  $claudeSkillsDir : not installed$danglingNote"
    }

    # 3. Antigravity plugin bundle
    if (Test-Path -LiteralPath $agyPluginDir) {
        $pJsonPath = Join-Path $agyPluginDir 'plugin.json'
        $pVer = 'unknown'
        if (Test-Path -LiteralPath $pJsonPath) {
            try { $pVer = ([IO.File]::ReadAllText($pJsonPath, $Utf8NoBom) | ConvertFrom-Json).version } catch { Write-Verbose "Doctor: could not read $pJsonPath ($_)" }
        }
        $hJsonPath = Join-Path $agyPluginDir 'hooks.json'
        $hEnabled = $false
        if (Test-Path -LiteralPath $hJsonPath) {
            try {
                $hj = [IO.File]::ReadAllText($hJsonPath, $Utf8NoBom) | ConvertFrom-Json
                if ($hj.'handoff-session-reminder') { $hEnabled = [bool]$hj.'handoff-session-reminder'.enabled }
            } catch { Write-Verbose "Doctor: could not read $hJsonPath ($_)" }
        }
        $agySkills = @($skills | Where-Object { Test-Path -LiteralPath (Join-Path (Join-Path $agyPluginDir 'skills') $_.Name) })
        $staleAgy = @()
        foreach ($s in $agySkills) {
            $sp = Join-Path (Join-Path (Join-Path $agyPluginDir 'skills') $s.Name) 'scripts\handoff.ps1'
            if (-not (Test-Path -LiteralPath $sp) -or (Get-FileSha256 $sp) -ne $coreHash) { $staleAgy += $s.Name }
        }
        $agyHookInstalled = Join-Path $agyPluginDir 'scripts\handoff-hook.ps1'
        $hookCheck = ''
        if (-not (Test-Path -LiteralPath $agyHookInstalled)) {
            $hookCheck = ' [WARNING: missing bundled scripts\handoff-hook.ps1 - re-run install.ps1]'
            $warnings++
        } elseif ($hookHash -and (Get-FileSha256 $agyHookInstalled) -ne $hookHash) {
            $hookCheck = ' [WARNING: outdated bundled scripts\handoff-hook.ps1 - re-run install.ps1]'
            $warnings++
        }
        $status = "plugin v$pVer ($($agySkills.Count)/$($skills.Count) skills, hooks enabled=$hEnabled)$hookCheck"
        if ($staleAgy.Count -gt 0) { $status += " [WARNING: outdated/missing script in $($staleAgy -join ', ')]"; $warnings++ }
        Write-Host "  $agyPluginDir : $status"
    } else {
        Write-Host "  $agyPluginDir : not installed"
    }

    # 4. VS Code & Insiders agents
    foreach ($a in $vscAgentTargets) {
        $st = if (Test-Path -LiteralPath $a.Path) { 'installed' } else { 'not installed' }
        Write-Host "  $($a.Path) : $st"
    }

    Write-Host ''
    Write-Host 'Legacy / Duplicate Checks:'
    $foundLegacy = $false
    foreach ($s in $skills) {
        if (Test-EntryExists (Join-Path $legacyCopilotDir $s.Name)) {
            Write-Host "  WARNING: legacy copy in $(Join-Path $legacyCopilotDir $s.Name) (re-run install.ps1 to remove)"
            $foundLegacy = $true; $warnings++
        }
        if (Test-EntryExists (Join-Path $agyLegacySkillsDir $s.Name)) {
            Write-Host "  WARNING: legacy loose Antigravity skill in $(Join-Path $agyLegacySkillsDir $s.Name) (re-run install.ps1 to remove)"
            $foundLegacy = $true; $warnings++
        }
    }
    if (Test-EntryExists $agyLegacyAgentPath) {
        Write-Host "  WARNING: legacy loose Antigravity agent at $agyLegacyAgentPath (re-run install.ps1 to remove)"
        $foundLegacy = $true; $warnings++
    }
    foreach ($dir in @($agentsSkillsDir, $claudeSkillsDir, $agyLegacySkillsDir, $legacyCopilotDir)) {
        foreach ($old in @('wrap-up', 'resume-handoff')) {
            $op = Join-Path $dir $old
            if (Test-EntryExists $op) {
                Write-Host "  WARNING: old skill '$old' found in $dir"
                $foundLegacy = $true; $warnings++
            }
        }
    }
    if (-not $foundLegacy) { Write-Host '  None found.' }

    Write-Host ''
    if ($warnings -eq 0) {
        Write-Host 'Doctor: OK (no issues found).'
    } else {
        Write-Host "Doctor: $warnings warning(s) found."
    }
    exit 0
}

if ($Doctor) {
    Invoke-Doctor
}

Write-Host 'Tools found:'
foreach ($k in $allToolNames) {
    $flag = if ($detected[$k]) { 'yes' } else { 'no' }
    if ($requestedTools.Count -gt 0 -and $activeTools[$k]) { $flag += ' (selected)' }
    Write-Host ("  {0,-18} {1}" -f $k, $flag)
}
Write-Host ''

$done = 0

# 1. Legacy ~/.copilot/skills cleanup (relevant to VS Code / Insiders / Copilot CLI / Codex or full Uninstall)
$sharedGroupTools = @('VS Code', 'VS Code Insiders', 'Copilot CLI', 'Codex')
$sharedActive = @($sharedGroupTools | Where-Object { $activeTools[$_] })
if ($Uninstall -or $sharedActive.Count -gt 0) {
    $legacy = Remove-SkillsInDir $legacyCopilotDir 'Remove legacy handoff skill from ~/.copilot/skills'
    if ($legacy) {
        Write-Host "Removed $legacy old handoff skill folder(s) from $legacyCopilotDir$(if (-not $Uninstall) { ' (now installed in ~\.agents\skills instead, to avoid duplicates)' })."
    }
}

# 2. Shared skills folder (~/.agents/skills) for VS Code, VS Code Insiders, Copilot CLI, Codex
if ($Uninstall) {
    if ($sharedActive.Count -gt 0) {
        $otherShared = if ($requestedTools.Count -gt 0) {
            @($sharedGroupTools | Where-Object { -not $activeTools[$_] -and $detected[$_] })
        } else { @() }
        if ($otherShared.Count -gt 0) {
            Write-Host "Kept $agentsSkillsDir (still needed by $($otherShared -join ', '); run -Uninstall without -Tools or include those tools to remove shared skills)"
        } else {
            $n = Remove-SkillsInDir $agentsSkillsDir 'Uninstall handoff skill'
            if ($n) { Write-Host "Removed $n skill folder(s) from $agentsSkillsDir"; $done++ }
        }
    }
} elseif ($sharedActive.Count -gt 0) {
    if ($PSCmdlet.ShouldProcess($agentsSkillsDir, "Install $($skills.Count) standalone handoff skills [for $($sharedActive -join ', ')]")) {
        Install-SkillSetRaw $agentsSkillsDir
        Write-Host "Installed $($skills.Count) skills to $agentsSkillsDir  [for $($sharedActive -join ', ')]"
    }
    $done++
} else {
    Write-Host "Skipped $agentsSkillsDir ($($sharedGroupTools -join ', ') not selected/found)"
}

# 3. Claude Code skills + optional hooks (~/.claude/skills & ~/.claude/settings.json)
if ($Uninstall) {
    if ($activeTools['Claude Code']) {
        $n = Remove-SkillsInDir $claudeSkillsDir 'Uninstall Claude Code handoff skill'
        if ($n) { Write-Host "Removed $n skill folder(s) from $claudeSkillsDir"; $done++ }
        if (Update-ClaudeSettingsHooks -SettingsPath $claudeSettingsPath -HookScriptPath $claudeHookDest -InstallMode $false) {
            Write-Host "Unwired handoff hooks from $claudeSettingsPath"
            $done++
        }
    }
} elseif ($activeTools['Claude Code']) {
    $claudeHooksWired = $false
    if (Test-Path -LiteralPath $claudeSettingsPath) {
        try {
            $cs = [IO.File]::ReadAllText($claudeSettingsPath, $Utf8NoBom) | ConvertFrom-Json
            foreach ($evName in 'SessionStart', 'PreCompact') {
                foreach ($g in @(Get-JsonMember (Get-JsonMember $cs 'hooks') $evName)) {
                    if (Test-IsHandoffHookGroup $g) { $claudeHooksWired = $true }
                }
            }
        } catch { Write-Verbose "Could not read $claudeSettingsPath; treating hooks as not wired ($_)" }
    }
    $wireClaudeHooks = if ($WithoutHooks) { $false } else { $WithHooks -or $claudeHooksWired }
    if ($PSCmdlet.ShouldProcess($claudeSkillsDir, "Install $($skills.Count) standalone handoff skills [for Claude Code]")) {
        Install-SkillSetRaw $claudeSkillsDir
        # Re-copy the hook script when hooks are (or were) wired; Install-SkillSetRaw replaces the skill folder.
        if ($wireClaudeHooks -and (Test-Path -LiteralPath $hookScriptSource)) {
            Copy-Item -LiteralPath $hookScriptSource -Destination $claudeHookDest -Force
            Unblock-File -LiteralPath $claudeHookDest -ErrorAction SilentlyContinue
        }
        Write-Host "Installed $($skills.Count) skills to $claudeSkillsDir  [for Claude Code]"
    }
    if ($wireClaudeHooks) {
        if (Update-ClaudeSettingsHooks -SettingsPath $claudeSettingsPath -HookScriptPath $claudeHookDest -InstallMode $true) {
            Write-Host "Wired PreCompact hook in $claudeSettingsPath"
        }
    } elseif ($WithoutHooks) {
        if (Update-ClaudeSettingsHooks -SettingsPath $claudeSettingsPath -HookScriptPath $claudeHookDest -InstallMode $false) {
            Write-Host "Unwired handoff hooks from $claudeSettingsPath"
        }
    }
    $done++
} else {
    Write-Host "Skipped $claudeSkillsDir (Claude Code not selected/found)"
}

# 4. VS Code & VS Code Insiders @Handoff agent files
foreach ($a in $vscAgentTargets) {
    if ($Uninstall) {
        if ($activeTools[$a.Tool] -and (Test-EntryExists $a.Path)) {
            if ($PSCmdlet.ShouldProcess($a.Path, "Uninstall $($a.Tool) handoff agent")) {
                if (Remove-Installed $a.Path) { Write-Host "Removed agent $($a.Path)"; $done++ }
            }
        }
        continue
    }
    if (-not $activeTools[$a.Tool]) { continue }
    if ($PSCmdlet.ShouldProcess($a.Path, "Install $($a.Tool) handoff agent")) {
        New-Item -ItemType Directory -Force -Path (Split-Path $a.Path) | Out-Null
        $null = Remove-Installed $a.Path
        Copy-Item -LiteralPath $vscAgentSource -Destination $a.Path -Force
        Write-Host "Installed agent $($a.Path)  [for $($a.Tool)]"
    }
    $done++
}

# 5. Antigravity plugin bundle (~/.gemini/config/plugins/handoff-agent/) + legacy loose cleanup
if ($Uninstall) {
    if ($activeTools['Antigravity']) {
        if (Test-EntryExists $agyPluginDir) {
            if ($PSCmdlet.ShouldProcess($agyPluginDir, 'Uninstall Antigravity handoff-agent plugin bundle')) {
                if (Remove-Installed $agyPluginDir) { Write-Host "Removed Antigravity plugin $agyPluginDir"; $done++ }
            }
        }
        $nLegacyAgy = Remove-SkillsInDir $agyLegacySkillsDir 'Remove legacy loose Antigravity handoff skill'
        if ($nLegacyAgy) { Write-Host "Removed $nLegacyAgy legacy skill folder(s) from $agyLegacySkillsDir"; $done++ }
        if (Test-EntryExists $agyLegacyAgentPath) {
            if ($PSCmdlet.ShouldProcess($agyLegacyAgentPath, 'Remove legacy loose Antigravity handoff agent')) {
                if (Remove-Installed $agyLegacyAgentPath) { Write-Host "Removed legacy agent $agyLegacyAgentPath"; $done++ }
            }
        }
    }
} elseif ($activeTools['Antigravity']) {
    # Clean up v0.2.0 loose skill/agent copies so commands never appear twice.
    $nLegacyAgy = Remove-SkillsInDir $agyLegacySkillsDir 'Remove legacy loose Antigravity handoff skill (migrated to plugin bundle)'
    if ($nLegacyAgy) {
        Write-Host "Removed $nLegacyAgy legacy loose skill folder(s) from $agyLegacySkillsDir (migrated to plugin bundle)"
    }
    if (Test-EntryExists $agyLegacyAgentPath) {
        if ($PSCmdlet.ShouldProcess($agyLegacyAgentPath, 'Remove legacy loose Antigravity handoff agent (migrated to plugin bundle)')) {
            if (Remove-Installed $agyLegacyAgentPath) {
                Write-Host "Removed legacy loose agent $agyLegacyAgentPath (migrated to plugin bundle)"
            }
        }
    }

    $agyHooksWasEnabled = $false
    $agyHooksJsonPath = Join-Path $agyPluginDir 'hooks.json'
    if (Test-Path -LiteralPath $agyHooksJsonPath) {
        try {
            $prevHooks = [IO.File]::ReadAllText($agyHooksJsonPath, $Utf8NoBom) | ConvertFrom-Json
            $agyHooksWasEnabled = [bool](Get-JsonMember (Get-JsonMember $prevHooks 'handoff-session-reminder') 'enabled')
        } catch { Write-Verbose "Could not read $agyHooksJsonPath; treating hooks as disabled ($_)" }
    }
    $agyHooksOn = if ($WithoutHooks) { $false } else { $WithHooks -or $agyHooksWasEnabled }
    $hookLabel = if ($agyHooksOn) { 'hooks enabled' } else { 'hooks disabled' }
    if ($PSCmdlet.ShouldProcess($agyPluginDir, "Install Antigravity plugin bundle ($hookLabel)")) {
        $null = Remove-Installed $agyPluginDir
        New-Item -ItemType Directory -Force -Path $agyPluginDir | Out-Null

        Copy-Item -LiteralPath $agyManifestSource -Destination (Join-Path $agyPluginDir 'plugin.json') -Force

        $agyAgentsDir = Join-Path $agyPluginDir 'agents'
        New-Item -ItemType Directory -Force -Path $agyAgentsDir | Out-Null
        Copy-Item -LiteralPath $agyAgentSource -Destination (Join-Path $agyAgentsDir 'handoff.md') -Force

        $agyBundleSkillsDir = Join-Path $agyPluginDir 'skills'
        Install-SkillSetRaw $agyBundleSkillsDir

        $agyScriptsDir = Join-Path $agyPluginDir 'scripts'
        New-Item -ItemType Directory -Force -Path $agyScriptsDir | Out-Null
        if (Test-Path -LiteralPath $hookScriptSource) {
            $agyHookDest = Join-Path $agyScriptsDir 'handoff-hook.ps1'
            Copy-Item -LiteralPath $hookScriptSource -Destination $agyHookDest -Force
            Unblock-File -LiteralPath $agyHookDest -ErrorAction SilentlyContinue
        }

        if (Test-Path -LiteralPath $hooksJsonSource) {
            $hooksRaw = [IO.File]::ReadAllText($hooksJsonSource, $Utf8NoBom) | ConvertFrom-Json
            $hooksMap = ConvertTo-OrderedMap $hooksRaw
            if ($hooksMap.Contains('handoff-session-reminder') -and ($hooksMap['handoff-session-reminder'] -is [System.Collections.IDictionary])) {
                $hooksMap['handoff-session-reminder']['enabled'] = [bool]$agyHooksOn
            }
            $hooksOut = $hooksMap | ConvertTo-Json -Depth 10
            [IO.File]::WriteAllText((Join-Path $agyPluginDir 'hooks.json'), $hooksOut + "`n", $Utf8NoBom)
        }

        Write-Host "Installed Antigravity plugin bundle to $agyPluginDir  ($hookLabel)"
    }
    $done++
} else {
    Write-Host "Skipped $agyPluginDir (Antigravity not selected/found)"
}

if (-not $Uninstall) {
    foreach ($dir in @($agentsSkillsDir, $claudeSkillsDir, $agyLegacySkillsDir, $legacyCopilotDir)) {
        foreach ($old in @('wrap-up', 'resume-handoff')) {
            if (Test-EntryExists (Join-Path $dir $old)) {
                Write-Warning "Old skill '$old' found in $dir. Delete it if it's an earlier version of this project, or it may trigger instead of handoff-save/handoff-resume."
            }
        }
    }
}

Write-Host ''
if ($Uninstall) {
    Write-Host 'Done. Handoff skills, agents, plugin bundle, and hooks removed. Saved notes and facts are kept.'
} elseif ($done -eq 0) {
    Write-Warning 'Nothing was installed: none of VS Code, VS Code Insiders, Copilot CLI, Codex, Claude Code, or Antigravity was found.'
} else {
    if ((Get-ExecutionPolicy) -in 'Restricted', 'AllSigned') {
        Write-Host "Note: PowerShell's execution policy is '$(Get-ExecutionPolicy)'. The skills run the helper with -ExecutionPolicy Bypass, which works unless a machine policy (GPO) blocks it."
    }
    Write-Host 'Done. Restart each tool, open a project, and type /handoff in a new chat (Codex: $handoff).'
}
