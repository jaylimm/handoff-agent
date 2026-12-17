$here = Split-Path -Parent $MyInvocation.MyCommand.Path

Describe 'handoff-hook.ps1 - SessionStart & PreCompact Hooks' {
    BeforeAll {
        $dir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($here) { $here } else { Join-Path (Get-Location).Path 'tests' }
        . (Join-Path $dir 'TestHelpers.ps1')
    }

    It 'outputs silent {} when no note exists or when HANDOFF_HOOKS=0' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $hookScript = Join-Path (Get-HandoffRepoRoot) 'scripts\handoff-hook.ps1'
            Assert-FileExists $hookScript

            $agyPayload = @{
                hookEventName  = 'SessionStart'
                conversationId = 'conv-001'
                workspacePaths = @($sb.RepoDir)
            } | ConvertTo-Json -Compress

            $resNoNote = Invoke-PowerShellScript -ScriptPath $hookScript -WorkingDirectory $sb.RepoDir -Environment (New-SandboxEnv -Sandbox $sb) -StdinText $agyPayload
            Assert-Equal $resNoNote.ExitCode 0 "Hook failed when no note exists: $($resNoNote.Output)"
            Assert-Equal $resNoNote.StdOut.Trim() '{}' 'Expected silent {} when no note exists'

            # Save a note, then disable hooks via HANDOFF_HOOKS=0
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            $resDisabled = Invoke-PowerShellScript -ScriptPath $hookScript -WorkingDirectory $sb.RepoDir -Environment (New-SandboxEnv -Sandbox $sb -ExtraEnv @{ HANDOFF_HOOKS = '0' }) -StdinText $agyPayload
            Assert-Equal $resDisabled.ExitCode 0 "Hook failed when disabled: $($resDisabled.Output)"
            Assert-Equal $resDisabled.StdOut.Trim() '{}' 'Expected silent {} when HANDOFF_HOOKS=0'

            $claudeStart = @{ hook_event_name = 'SessionStart'; cwd = $sb.RepoDir } | ConvertTo-Json -Compress
            $resClaude = Invoke-PowerShellScript -ScriptPath $hookScript -WorkingDirectory $sb.RepoDir -Environment (New-SandboxEnv -Sandbox $sb) -StdinText $claudeStart
            Assert-Equal $resClaude.StdOut.Trim() '{}' 'Claude SessionStart must stay silent (no model-context reminder)'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'emits valid zero-model-token Antigravity SessionStart JSON when a note exists' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $hookScript = Join-Path (Get-HandoffRepoRoot) 'scripts\handoff-hook.ps1'

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: resume auth work')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            $agyPayload = @{
                hookEventName  = 'SessionStart'
                conversationId = 'conv-xyz'
                workspacePaths = @($sb.RepoDir)
            } | ConvertTo-Json -Compress

            $res = Invoke-PowerShellScript -ScriptPath $hookScript -WorkingDirectory $sb.RepoDir -Environment (New-SandboxEnv -Sandbox $sb) -StdinText $agyPayload
            Assert-Equal $res.ExitCode 0 "Antigravity SessionStart hook failed: $($res.Output)"

            $json = $res.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($null -ne $json.injectSteps -and $json.injectSteps.Count -ge 1) "Expected injectSteps in hook JSON: $($res.StdOut)"
            $step = $json.injectSteps[0].systemMessage
            Assert-Equal $step.systemMessage '' 'Antigravity SessionStart must keep systemMessage empty (0 model tokens)'
            Assert-True ($null -ne $step.metadata -and -not [string]::IsNullOrWhiteSpace($step.metadata.user_markdown)) "Expected non-empty metadata.user_markdown: $($res.StdOut)"
            Assert-Match $step.metadata.user_markdown '(?i)handoff' 'user_markdown should mention handoff'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'writes .auto-draft.md on Claude Code PreCompact without modifying saved note' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $hookScript = Join-Path (Get-HandoffRepoRoot) 'scripts\handoff-hook.ps1'

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'
            $autoDraftPath = $notePath -replace '\.md$', '.auto-draft.md'

            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: approved before compact')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0
            $beforeNote = Read-Utf8Text -Path $notePath

            $claudePayload = @{
                hook_event_name = 'PreCompact'
                cwd             = $sb.RepoDir
            } | ConvertTo-Json -Compress

            $res = Invoke-PowerShellScript -ScriptPath $hookScript -WorkingDirectory $sb.RepoDir -Environment (New-SandboxEnv -Sandbox $sb) -StdinText $claudePayload
            Assert-Equal $res.ExitCode 0 "Claude PreCompact hook failed: $($res.Output)"
            Assert-Equal $res.StdOut.Trim() '{}' 'PreCompact should output {}'
            Assert-FileExists $autoDraftPath 'PreCompact should create .auto-draft.md'
            Assert-Equal (Read-Utf8Text -Path $notePath) $beforeNote 'PreCompact must never overwrite approved note'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'runs exact hooks.json command via cmd /c with balanced parens, file:/// URI, empty stdin, 0-commit unchanged repo, and newer draft notice' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.gemini\antigravity') | Out-Null

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: hook cmd parity')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            $resInstall = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Antigravity', '-WithHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $resInstall.ExitCode 0 "Antigravity install -WithHooks failed: $($resInstall.Output)"

            $bundleDir = Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent'
            $hjRaw = Read-Utf8Text -Path (Join-Path $bundleDir 'hooks.json')
            Assert-Match $hjRaw '"SessionStart"\s*:\s*\[' "Installed hooks.json unwrapped SessionStart array:`n$hjRaw"
            $hj = $hjRaw | ConvertFrom-Json
            $cmdStr = @($hj.'handoff-session-reminder'.SessionStart)[0].command
            $envMap = New-SandboxEnv -Sandbox $sb

            # 1) Plain workspacePaths -> balanced parentheses with timezone offset preserved
            $pPlain = @{ hookEventName = 'SessionStart'; conversationId = 'c1'; workspacePaths = @($sb.RepoDir) } | ConvertTo-Json -Compress
            $rPlain = Invoke-CmdRaw -RawCommand $cmdStr -WorkingDirectory $bundleDir -Environment $envMap -StdinText $pPlain
            Assert-Equal $rPlain.ExitCode 0 "cmd /c plain failed: $($rPlain.Output)"
            $jPlain = $rPlain.StdOut.Trim() | ConvertFrom-Json
            $md = $jPlain.injectSteps[0].systemMessage.metadata.user_markdown
            Assert-Equal $jPlain.injectSteps[0].systemMessage.systemMessage '' 'systemMessage must stay empty'
            $openParens = ([regex]::Matches($md, '\(')).Count
            $closeParens = ([regex]::Matches($md, '\)')).Count
            Assert-Equal $openParens $closeParens "Unbalanced parentheses in SessionStart user_markdown: $md"
            Assert-Match $md 'saved \d{4}-\d{2}-\d{2} \d{2}:\d{2} \([+-]\d{2}:\d{2}\)' "Expected full timestamp with timezone in: $md"

            # 2) file:///C%3A/... URI in workspacePaths decodes cleanly
            $uriStr = ([System.Uri]$sb.RepoDir).AbsoluteUri
            $encUri = $uriStr -replace '^file:///([A-Za-z]):/', 'file:///$1%3A/'
            $pUri = @{ hookEventName = 'SessionStart'; conversationId = 'c2'; workspacePaths = @($encUri) } | ConvertTo-Json -Compress
            $rUri = Invoke-CmdRaw -RawCommand $cmdStr -WorkingDirectory $bundleDir -Environment $envMap -StdinText $pUri
            Assert-Equal $rUri.ExitCode 0 "cmd /c file:// URI failed: $($rUri.Output)"
            $jUri = $rUri.StdOut.Trim() | ConvertFrom-Json
            Assert-True ($null -ne $jUri.injectSteps -and $jUri.injectSteps.Count -ge 1) "Hook failed to decode file:// URI '$encUri': $($rUri.StdOut)"

            # 3) Empty stdin -> silent {}
            $rEmpty = Invoke-CmdRaw -RawCommand $cmdStr -WorkingDirectory $bundleDir -Environment $envMap -StdinText ''
            Assert-Equal $rEmpty.ExitCode 0
            Assert-Equal $rEmpty.StdOut.Trim() '{}'

            # 4) Unconfirmed newer draft surfaces notice in banner
            Start-Sleep -Milliseconds 1100
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: unconfirmed newer draft')
            $rDraft = Invoke-CmdRaw -RawCommand $cmdStr -WorkingDirectory $bundleDir -Environment $envMap -StdinText $pPlain
            Assert-Equal $rDraft.ExitCode 0
            $jDraft = $rDraft.StdOut.Trim() | ConvertFrom-Json
            Assert-Match $jDraft.injectSteps[0].systemMessage.metadata.user_markdown '(?i)unsaved|unconfirmed|newer.*draft' "Banner should surface newer unconfirmed draft: $($rDraft.StdOut)"

            # 5) Unchanged 0-commit git repo says "repo unchanged" (not "changes since save")
            $zeroDir = Join-Path $sb.Root 'zero-hook-repo'
            Initialize-TestGitRepo -Sandbox $sb -RepoDir $zeroDir -NoCommit
            Write-Utf8NoBom -Path (Join-Path $zeroDir 'a.txt') -Content "hello`n"
            $iZero = Invoke-Handoff -Sandbox $sb -Arguments @('info') -WorkingDirectory $zeroDir
            $dZero = Get-InfoField -Output $iZero.Output -Label 'Draft'
            Write-Utf8NoBom -Path $dZero -Content (New-ValidNoteDraft -Modified '- `a.txt` - new file')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save') -WorkingDirectory $zeroDir).ExitCode 0

            $pZero = @{ hookEventName = 'SessionStart'; conversationId = 'c3'; workspacePaths = @($zeroDir) } | ConvertTo-Json -Compress
            $rZero = Invoke-CmdRaw -RawCommand $cmdStr -WorkingDirectory $bundleDir -Environment $envMap -StdinText $pZero
            Assert-Equal $rZero.ExitCode 0
            $jZero = $rZero.StdOut.Trim() | ConvertFrom-Json
            $mdZero = $jZero.injectSteps[0].systemMessage.metadata.user_markdown
            Assert-Contains $mdZero 'repo unchanged' "Unchanged 0-commit repo should report 'repo unchanged': $mdZero"
            Assert-NotContains $mdZero 'changes since save' "Unchanged 0-commit repo must not report 'changes since save': $mdZero"
        } finally {
            Remove-TestSandbox $sb
        }
    }
}

Describe 'install.ps1 - Modes, Bundles, Hooks & Safety' {
    BeforeAll {
        $dir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($here) { $here } else { Join-Path (Get-Location).Path 'tests' }
        . (Join-Path $dir 'TestHelpers.ps1')
    }

    It 'supports -WhatIf without writing any files' {
        $sb = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.AppData 'Code') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.claude') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.gemini\antigravity') | Out-Null

            $res = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-WhatIf', '-WithHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $res.ExitCode 0 "install.ps1 -WhatIf -WithHooks failed: $($res.Output)"
            Assert-FileNotExists (Join-Path $sb.FakeHome '.agents\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sb.FakeHome '.claude\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sb.FakeHome '.claude\settings.json')
            Assert-FileNotExists (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent')
            Assert-FileNotExists (Join-Path $sb.AppData 'Code\User\prompts\handoff.agent.md')
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'supports -Tools selective install and copies standalone scripts/handoff.ps1 into all 4 skills' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.AppData 'Code') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.claude') | Out-Null

            $res = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Claude Code') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $res.ExitCode 0 "install.ps1 -Tools failed: $($res.Output)"

            # Only Claude Code installed; VS Code untouched
            Assert-FileNotExists (Join-Path $sb.FakeHome '.agents\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sb.AppData 'Code\User\prompts\handoff.agent.md')

            foreach ($skill in @('handoff-save', 'handoff-edit', 'handoff-view', 'handoff-resume')) {
                $installedScript = Join-Path $sb.FakeHome ".claude\skills\$skill\scripts\handoff.ps1"
                Assert-FileExists $installedScript "Expected standalone handoff.ps1 in $skill"
                $scriptText = Read-Utf8Text -Path $installedScript
                Assert-NotMatch $scriptText '\.\.\\handoff-save' "Installed $skill/scripts/handoff.ps1 should be full script, not a relative forwarder"
            }

            # Verify installed handoff-resume script runs completely standalone
            $resumeScript = Join-Path $sb.FakeHome '.claude\skills\handoff-resume\scripts\handoff.ps1'
            $infoRes = Invoke-Handoff -Sandbox $sb -Arguments @('info') -ScriptPath $resumeScript
            Assert-Equal $infoRes.ExitCode 0 "Standalone installed handoff.ps1 failed: $($infoRes.Output)"
            Assert-Match $infoRes.Output 'Repo root:'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'avoids Gemini-CLI-only false positive and installs Antigravity as a plugin bundle while removing legacy loose copies' {
        # Case A: Gemini CLI only (~/.gemini/settings.json without antigravity or config)
        $sbGeminiOnly = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            Write-Utf8NoBom -Path (Join-Path $sbGeminiOnly.FakeHome '.gemini\settings.json') -Content '{"theme":"default"}'

            $resA = Invoke-PowerShellScript -ScriptPath $installScript -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sbGeminiOnly)
            Assert-Equal $resA.ExitCode 0
            Assert-FileNotExists (Join-Path $sbGeminiOnly.FakeHome '.gemini\config\plugins\handoff-agent') 'Bare ~/.gemini must not trigger Antigravity detection'
        } finally {
            Remove-TestSandbox $sbGeminiOnly
        }

        # Case B: Antigravity detected + legacy loose skills/agent cleaned up
        $sbAgy = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sbAgy.FakeHome '.gemini\antigravity') | Out-Null
            Write-Utf8NoBom -Path (Join-Path $sbAgy.FakeHome '.gemini\config\skills\handoff-save\SKILL.md') -Content 'legacy'
            Write-Utf8NoBom -Path (Join-Path $sbAgy.FakeHome '.gemini\config\agents\handoff.md') -Content 'legacy'

            $resB = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Antigravity') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sbAgy)
            Assert-Equal $resB.ExitCode 0 "Antigravity install failed: $($resB.Output)"

            $bundle = Join-Path $sbAgy.FakeHome '.gemini\config\plugins\handoff-agent'
            Assert-FileExists (Join-Path $bundle 'plugin.json')
            Assert-FileExists (Join-Path $bundle 'skills\handoff-save\SKILL.md')
            Assert-FileExists (Join-Path $bundle 'agents\handoff.md')
            Assert-FileExists (Join-Path $bundle 'scripts\handoff-hook.ps1')
            Assert-FileExists (Join-Path $bundle 'hooks.json')

            # Default install leaves hooks disabled
            $hooksJson = (Read-Utf8Text -Path (Join-Path $bundle 'hooks.json')) | ConvertFrom-Json
            Assert-False ([bool]$hooksJson.'handoff-session-reminder'.enabled) 'Antigravity bundle hooks.json should be disabled by default without -WithHooks'

            # Legacy loose copies cleaned up
            Assert-FileNotExists (Join-Path $sbAgy.FakeHome '.gemini\config\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sbAgy.FakeHome '.gemini\config\agents\handoff.md')
        } finally {
            Remove-TestSandbox $sbAgy
        }
    }

    It 'supports -WithHooks, -Doctor, VS Code Insiders, and clean -Uninstall preserving user settings and saved notes' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'

            # Seed tools + pre-existing Claude settings + a saved note
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.AppData 'Code') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.AppData 'Code - Insiders') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.gemini\antigravity') | Out-Null
            $claudeSettings = Join-Path $sb.FakeHome '.claude\settings.json'
            # Includes a stale handoff SessionStart entry from a pre-release install, which must be removed.
            Write-Utf8NoBom -Path $claudeSettings -Content '{"theme":"dark","hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo custom-user-hook"}]},{"hooks":[{"type":"command","command":"powershell -File C:\\old\\handoff-hook.ps1"}]}]}}'

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # Install with hooks
            $resInstall = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-WithHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $resInstall.ExitCode 0 "install -WithHooks failed: $($resInstall.Output)"

            # VS Code + Insiders agents installed
            Assert-FileExists (Join-Path $sb.AppData 'Code\User\prompts\handoff.agent.md')
            Assert-FileExists (Join-Path $sb.AppData 'Code - Insiders\User\prompts\handoff.agent.md')

            # Antigravity bundle hooks enabled
            $agyHooks = (Read-Utf8Text -Path (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent\hooks.json')) | ConvertFrom-Json
            Assert-True ([bool]$agyHooks.'handoff-session-reminder'.enabled) 'Expected Antigravity hooks.json enabled with -WithHooks'

            # Claude settings preserved custom settings & wired handoff-hook.ps1 as proper JSON arrays
            $settingsAfterInstall = Read-Utf8Text -Path $claudeSettings
            Assert-Match $settingsAfterInstall '"PreCompact"\s*:\s*\[' "PreCompact must be a JSON array:`n$settingsAfterInstall"
            Assert-Match $settingsAfterInstall '"hooks"\s*:\s*\[' "Inner hooks must be a JSON array:`n$settingsAfterInstall"
            $parsedInstall = $settingsAfterInstall | ConvertFrom-Json
            Assert-Equal $parsedInstall.theme 'dark' 'install -WithHooks must preserve existing Claude settings'
            Assert-Contains $settingsAfterInstall 'echo custom-user-hook' 'install -WithHooks must preserve unrelated Claude hooks'
            Assert-Contains $settingsAfterInstall 'handoff-hook.ps1' 'install -WithHooks must wire handoff-hook.ps1 in Claude settings'
            Assert-False ([bool](@($parsedInstall.hooks.SessionStart) | Where-Object { ($_ | ConvertTo-Json -Depth 5) -match 'handoff-hook' })) 'Claude SessionStart must not contain a handoff hook'
            Assert-True ([bool](@($parsedInstall.hooks.PreCompact) | Where-Object { ($_ | ConvertTo-Json -Depth 5) -match 'handoff-hook' })) 'Claude PreCompact hook must be wired'
            Assert-Equal @($parsedInstall.hooks.PreCompact).Count 1 'Claude PreCompact hook must not be duplicated'

            # Plain update (no -WithHooks) keeps previously enabled hooks working
            $resUpdate = Invoke-PowerShellScript -ScriptPath $installScript -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $resUpdate.ExitCode 0 "plain update failed: $($resUpdate.Output)"
            Assert-FileExists (Join-Path $sb.FakeHome '.claude\skills\handoff-save\scripts\handoff-hook.ps1') 'Update must keep the Claude hook script'
            Assert-Equal @(((Read-Utf8Text -Path $claudeSettings) | ConvertFrom-Json).hooks.PreCompact).Count 1 'Update must keep exactly one PreCompact hook'
            $agyHooks2 = (Read-Utf8Text -Path (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent\hooks.json')) | ConvertFrom-Json
            Assert-True ([bool]$agyHooks2.'handoff-session-reminder'.enabled) 'Update must keep Antigravity hooks enabled'

            # Doctor succeeds
            $resDoctor = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Doctor') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $resDoctor.ExitCode 0 "install -Doctor failed: $($resDoctor.Output)"

            # Uninstall removes skills, agents, bundle, and handoff hooks, while keeping user settings and saved notes
            $resUninstall = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Uninstall') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $resUninstall.ExitCode 0 "install -Uninstall failed: $($resUninstall.Output)"
            Assert-FileNotExists (Join-Path $sb.FakeHome '.agents\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sb.FakeHome '.claude\skills\handoff-save')
            Assert-FileNotExists (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent')
            Assert-FileNotExists (Join-Path $sb.AppData 'Code\User\prompts\handoff.agent.md')
            Assert-FileNotExists (Join-Path $sb.AppData 'Code - Insiders\User\prompts\handoff.agent.md')

            $settingsAfterUninstall = Read-Utf8Text -Path $claudeSettings
            $parsedUninstall = $settingsAfterUninstall | ConvertFrom-Json
            Assert-Equal $parsedUninstall.theme 'dark' 'Uninstall must preserve existing Claude settings'
            Assert-Contains $settingsAfterUninstall 'echo custom-user-hook' 'Uninstall must preserve unrelated Claude hooks'
            Assert-NotContains $settingsAfterUninstall 'handoff-hook.ps1' 'Uninstall must remove handoff-hook.ps1 from Claude settings'
            Assert-FileExists $notePath 'Uninstall must never delete saved handoff notes'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'preserves raw JSON arrays on empty {} and no-hooks settings.json and toggles hooks off via -WithoutHooks' {
        $sb = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.claude') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.FakeHome '.gemini\antigravity') | Out-Null
            $claudeSettings = Join-Path $sb.FakeHome '.claude\settings.json'

            # 1) Empty {} settings.json
            Write-Utf8NoBom -Path $claudeSettings -Content '{}'
            $rEmpty = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Claude Code,Antigravity', '-WithHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $rEmpty.ExitCode 0 "install -WithHooks on {} failed: $($rEmpty.Output)"
            $rawEmpty = Read-Utf8Text -Path $claudeSettings
            Assert-Match $rawEmpty '"PreCompact"\s*:\s*\[' "PreCompact not serialized as array on {}:`n$rawEmpty"
            Assert-Match $rawEmpty '"hooks"\s*:\s*\[' "Inner hooks not serialized as array on {}:`n$rawEmpty"

            # 2) Existing settings.json without hooks key + single-element user array
            Write-Utf8NoBom -Path $claudeSettings -Content '{"theme":"dark","permissions":{"allow":["Read"]}}'
            $rNoHooks = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Claude Code,Antigravity', '-WithHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $rNoHooks.ExitCode 0 "install -WithHooks without hooks key failed: $($rNoHooks.Output)"
            $rawNoHooks = Read-Utf8Text -Path $claudeSettings
            Assert-Match $rawNoHooks '"allow"\s*:\s*\[' "Existing single-element user array was unwrapped:`n$rawNoHooks"
            Assert-Match $rawNoHooks '"PreCompact"\s*:\s*\[' "PreCompact not serialized as array:`n$rawNoHooks"
            Assert-Match $rawNoHooks '"hooks"\s*:\s*\[' "Inner hooks not serialized as array:`n$rawNoHooks"

            # 3) Combining -WithHooks and -WithoutHooks must fail cleanly
            $rBoth = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-WithHooks', '-WithoutHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-NotEqual $rBoth.ExitCode 0 'Combining -WithHooks and -WithoutHooks should fail'

            # 4) -WithoutHooks disables hooks cleanly while keeping skills & user settings intact
            $rOff = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'Claude Code,Antigravity', '-WithoutHooks') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $rOff.ExitCode 0 "install -WithoutHooks failed: $($rOff.Output)"
            $rawOff = Read-Utf8Text -Path $claudeSettings
            Assert-NotContains $rawOff 'handoff-hook.ps1' 'WithoutHooks must remove Claude hook'
            Assert-Match $rawOff '"allow"\s*:\s*\[' 'WithoutHooks must preserve user single-element array'
            Assert-Equal (($rawOff | ConvertFrom-Json).theme) 'dark'
            $agyOff = (Read-Utf8Text -Path (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent\hooks.json')) | ConvertFrom-Json
            Assert-False ([bool]$agyOff.'handoff-session-reminder'.enabled) 'WithoutHooks must disable Antigravity hooks.json'
            Assert-FileExists (Join-Path $sb.FakeHome '.claude\skills\handoff-save\SKILL.md') 'WithoutHooks must keep Claude skills installed'
            Assert-FileExists (Join-Path $sb.FakeHome '.gemini\config\plugins\handoff-agent\plugin.json') 'WithoutHooks must keep Antigravity bundle installed'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'does not falsely detect Copilot CLI from ~/.copilot/handoffs and preserves shared ~/.agents/skills during subset -Uninstall' {
        # Case A: ~/.copilot/handoffs alone must NOT trigger Copilot CLI detection
        $sbA = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sbA
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'

            # Run handoff.ps1 info with default HANDOFF_DIR (creates ~/.copilot/handoffs in fake home)
            $envDefaultHandoff = New-SandboxEnv -Sandbox $sbA -ExtraEnv @{ HANDOFF_DIR = $null }
            $infoRes = Invoke-PowerShellScript -ScriptPath (Join-Path (Get-HandoffRepoRoot) 'skills\handoff-save\scripts\handoff.ps1') -ArgumentList @('info') -WorkingDirectory $sbA.RepoDir -Environment $envDefaultHandoff
            Assert-Equal $infoRes.ExitCode 0 "info failed: $($infoRes.Output)"
            Assert-FileExists (Join-Path $sbA.FakeHome '.copilot\handoffs')

            # Strip any host copilot binary from PATH so detection tests directory heuristics only
            $cleanPath = (@($PSHOME, (Join-Path $env:SystemRoot 'System32'), (Split-Path -Parent (Get-Command git).Source)) | Select-Object -Unique) -join ';'
            $envClean = New-SandboxEnv -Sandbox $sbA -ExtraEnv @{ HANDOFF_DIR = $null; PATH = $cleanPath }
            $resInstall = Invoke-PowerShellScript -ScriptPath $installScript -WorkingDirectory (Get-HandoffRepoRoot) -Environment $envClean
            Assert-Equal $resInstall.ExitCode 0 "install failed: $($resInstall.Output)"
            Assert-Match $resInstall.Output 'Copilot CLI\s+no' "Bare ~/.copilot/handoffs must not trigger Copilot CLI detection:`n$($resInstall.Output)"
            Assert-FileNotExists (Join-Path $sbA.FakeHome '.agents\skills\handoff-save')
        } finally {
            Remove-TestSandbox $sbA
        }

        # Case B: -Uninstall -Tools 'VS Code' preserves ~/.agents/skills when Codex is still present
        $sbB = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            $cleanPathB = (@($PSHOME, (Join-Path $env:SystemRoot 'System32'), (Split-Path -Parent (Get-Command git).Source)) | Select-Object -Unique) -join ';'
            $envB = New-SandboxEnv -Sandbox $sbB -ExtraEnv @{ PATH = $cleanPathB }
            New-Item -ItemType Directory -Force -Path (Join-Path $sbB.AppData 'Code') | Out-Null
            New-Item -ItemType Directory -Force -Path (Join-Path $sbB.FakeHome '.codex') | Out-Null

            $resBoth = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'VS Code,Codex') -WorkingDirectory (Get-HandoffRepoRoot) -Environment $envB
            Assert-Equal $resBoth.ExitCode 0 "install both failed: $($resBoth.Output)"
            Assert-FileExists (Join-Path $sbB.FakeHome '.agents\skills\handoff-save\SKILL.md')
            Assert-FileExists (Join-Path $sbB.AppData 'Code\User\prompts\handoff.agent.md')

            # Uninstalling VS Code alone must remove the VS Code agent but preserve shared ~/.agents/skills for Codex
            $resVscOnly = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Uninstall', '-Tools', 'VS Code') -WorkingDirectory (Get-HandoffRepoRoot) -Environment $envB
            Assert-Equal $resVscOnly.ExitCode 0 "subset uninstall failed: $($resVscOnly.Output)"
            Assert-FileNotExists (Join-Path $sbB.AppData 'Code\User\prompts\handoff.agent.md')
            Assert-FileExists (Join-Path $sbB.FakeHome '.agents\skills\handoff-save\SKILL.md') 'Subset uninstall of VS Code must preserve ~/.agents/skills while Codex is present'

            # Uninstalling Codex removes the shared skills once no other shared tool remains (remove Code folder so VS Code isn't detected either)
            Remove-Item -LiteralPath (Join-Path $sbB.AppData 'Code') -Recurse -Force
            $resCodex = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Uninstall', '-Tools', 'Codex') -WorkingDirectory (Get-HandoffRepoRoot) -Environment $envB
            Assert-Equal $resCodex.ExitCode 0
            Assert-FileNotExists (Join-Path $sbB.FakeHome '.agents\skills\handoff-save')
        } finally {
            Remove-TestSandbox $sbB
        }
    }

    It 'safely unlinks directory junctions without deleting the junction target contents' {
        $sb = New-TestSandbox
        try {
            $installScript = Join-Path (Get-HandoffRepoRoot) 'install.ps1'
            New-Item -ItemType Directory -Force -Path (Join-Path $sb.AppData 'Code') | Out-Null

            # Create target folder with sentinel file and a junction at ~/.agents/skills/handoff-save
            $targetDir = Join-Path $sb.Root 'junction-target'
            $sentinel = Join-Path $targetDir 'keep.txt'
            Write-Utf8NoBom -Path $sentinel -Content 'do not delete'

            $skillsDir = Join-Path $sb.FakeHome '.agents\skills'
            New-Item -ItemType Directory -Force -Path $skillsDir | Out-Null
            $junctionPath = Join-Path $skillsDir 'handoff-save'

            $mk = Invoke-Process -FilePath 'cmd.exe' -ArgumentList @('/c', 'mklink', '/J', $junctionPath, $targetDir) -WorkingDirectory $sb.Root
            if ($mk.ExitCode -ne 0 -and $mk.Output -match '(?i)Access is denied|privilege') {
                Set-ItResult -Skipped -Because 'Sandbox blocks mklink /J'
                return
            }
            Assert-Equal $mk.ExitCode 0 "mklink /J failed: $($mk.Output)"

            # Run install (replaces junction) and then uninstall — target sentinel MUST survive!
            $res1 = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Tools', 'VS Code') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $res1.ExitCode 0 "install over junction failed: $($res1.Output)"
            Assert-FileExists $sentinel 'Installing over a junction must never delete junction target contents'

            $res2 = Invoke-PowerShellScript -ScriptPath $installScript -ArgumentList @('-Uninstall') -WorkingDirectory (Get-HandoffRepoRoot) -Environment (New-SandboxEnv -Sandbox $sb)
            Assert-Equal $res2.ExitCode 0
            Assert-FileExists $sentinel 'Uninstalling must never delete junction target contents'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'satisfies repo red-lines: zero AGENTS.md/CLAUDE.md, synced manifests, auto-save/passive-resume UX, and edit confirmation' {
        $root = Get-HandoffRepoRoot
        Assert-FileNotExists (Join-Path $root 'agent.md')
        Assert-FileNotExists (Join-Path $root 'AGENTS.md')
        Assert-FileNotExists (Join-Path $root 'CLAUDE.md')

        $versions = @()
        foreach ($rel in @('plugin.json', '.antigravity-plugin\plugin.json', '.claude-plugin\plugin.json')) {
            $p = Join-Path $root $rel
            Assert-FileExists $p "Missing manifest: $rel"
            $obj = (Read-Utf8Text -Path $p) | ConvertFrom-Json
            Assert-Match $obj.version '^\d+\.\d+\.\d+$' "Expected semver version in $rel"
            $versions += $obj.version
        }
        Assert-Equal (@($versions | Select-Object -Unique).Count) 1 "Plugin manifest versions drifted: $($versions -join ', ')"

        $saveSkill = Read-Utf8Text -Path (Join-Path $root 'skills\handoff-save\SKILL.md')
        Assert-NotContains $saveSkill 'DRAFT NOT SAVED YET' 'handoff-save/SKILL.md should auto-save without confirmation gates'
        Assert-NotContains $saveSkill 'Save note & facts (Recommended)' 'handoff-save/SKILL.md should not prompt Save/Cancel buttons'
        Assert-Contains $saveSkill '/handoff-edit' 'handoff-save/SKILL.md should point users to /handoff-edit for adjustments'
        Assert-Contains $saveSkill 'final saved note' 'handoff-save/SKILL.md should display the final saved note'
        Assert-Contains $saveSkill '-DiscardDraft' 'handoff-save/SKILL.md should reference edit -DiscardDraft'
        Assert-NotContains $saveSkill '../handoff-save/scripts/handoff.ps1'

        $resumeSkill = Read-Utf8Text -Path (Join-Path $root 'skills\handoff-resume\SKILL.md')
        Assert-NotContains $resumeSkill 'Continue with Step 1' 'handoff-resume/SKILL.md must not prompt Continue with Step 1'
        Assert-NotContains $resumeSkill 'Let me adjust priorities' 'handoff-resume/SKILL.md must not offer action choice buttons'
        Assert-Contains $resumeSkill 'Context-only load' 'handoff-resume/SKILL.md should enforce passive context-only loading'
        Assert-Contains $resumeSkill '-DiscardDraft' 'handoff-resume/SKILL.md should reference edit -DiscardDraft'

        $editSkill = Read-Utf8Text -Path (Join-Path $root 'skills\handoff-edit\SKILL.md')
        Assert-Contains $editSkill 'ask_question' 'handoff-edit/SKILL.md should wire interactive button tools'
        Assert-Contains $editSkill 'AskUserQuestion' 'handoff-edit/SKILL.md should wire Claude Code AskUserQuestion'
        Assert-Contains $editSkill 'vscode_askQuestions' 'handoff-edit/SKILL.md should wire VS Code vscode_askQuestions'
        Assert-Contains $editSkill '-DiscardDraft' 'handoff-edit/SKILL.md should use edit -DiscardDraft on Cancel'
        Assert-Contains $editSkill '-SkipAccuracy' 'handoff-edit/SKILL.md should reference -SkipAccuracy'

        $vscAgent = Read-Utf8Text -Path (Join-Path $root 'com.github.copilot\agents\handoff.agent.md')
        Assert-NotContains $vscAgent 'Continue with step 1' 'handoff.agent.md should not nudge step 1 execution'

        foreach ($s in @('handoff-edit', 'handoff-view', 'handoff-resume')) {
            $txt = Read-Utf8Text -Path (Join-Path $root "skills\$s\SKILL.md")
            Assert-NotContains $txt '../handoff-save/scripts/handoff.ps1' "$s/SKILL.md must use <skill folder>/scripts/handoff.ps1"
        }
    }

    It 'keeps the four handoff.ps1 copies identical and every PowerShell file saved with a UTF-8 BOM (needed by PS 5.1)' {
        $root = Get-HandoffRepoRoot
        $hashes = @(Get-ChildItem -Path (Join-Path $root 'skills\*\scripts\handoff.ps1') | Get-FileHash | Select-Object -ExpandProperty Hash -Unique)
        Assert-Equal $hashes.Count 1 'skills/*/scripts/handoff.ps1 copies have drifted; copy handoff-save''s version to the others'

        $noBom = @(Get-ChildItem -Path $root -Recurse -File -Include *.ps1, *.psd1 |
            Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' } |
            Where-Object {
                $b = [IO.File]::ReadAllBytes($_.FullName)
                -not ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
            } | ForEach-Object { $_.FullName.Substring($root.Length + 1) })
        Assert-Equal $noBom.Count 0 "PowerShell files missing a UTF-8 BOM: $($noBom -join ', ')"
    }
}
