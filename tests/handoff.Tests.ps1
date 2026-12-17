$here = Split-Path -Parent $MyInvocation.MyCommand.Path

Describe 'handoff.ps1 - Security & Secrets' {
    BeforeAll {
        $dir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($here) { $here } else { Join-Path (Get-Location).Path 'tests' }
        . (Join-Path $dir 'TestHelpers.ps1')
    }

    It 'redacts embedded credentials in remote URLs (user:pat@host and pat@host) in info and saved headers' {
        $sb = New-TestSandbox
        try {
            $pat1 = 'ghp_' + 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789'
            Initialize-TestGitRepo -Sandbox $sb -RemoteUrl "https://alice:${pat1}@github.com/org/private-repo.git"

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $info.ExitCode 0 "info failed: $($info.Output)"
            Assert-NotContains $info.Output $pat1 'info leaked remote PAT'
            Assert-NotContains $info.Output 'alice:' 'info leaked remote username'
            Assert-Match $info.Output 'https://\*\*\*@github\.com/org/private-repo\.git' 'info should show redacted remote URL'

            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)

            $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $save.ExitCode 0 "save failed: $($save.Output)"
            $savedText = Read-Utf8Text -Path $notePath
            Assert-NotContains $savedText $pat1 'saved header leaked remote PAT'
            Assert-Match $savedText 'https://\*\*\*@github\.com/org/private-repo\.git' 'saved header should redact remote user:pat'

            # Also test single-token userinfo (https://token@host)
            $pat2 = 'ghp_' + 'ZzYyXxWwVvUuTtSsRrQqPpOoNnMm9876543210'
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('remote', 'set-url', 'origin', "https://${pat2}@github.com/org/private-repo.git") -Sandbox $sb

            $info2 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $info2.ExitCode 0 "info2 failed: $($info2.Output)"
            Assert-NotContains $info2.Output $pat2 'info leaked single-token remote URL'
            Assert-Match $info2.Output 'https://\*\*\*@github\.com/org/private-repo\.git' 'info should redact single-token URL'

            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: second save')
            $save2 = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $save2.ExitCode 0 "save2 failed: $($save2.Output)"
            $savedText2 = Read-Utf8Text -Path $notePath
            Assert-NotContains $savedText2 $pat2 'saved header leaked single-token remote URL'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'detects prefixed env-var secrets (OPENAI_API_KEY, DB_PASSWORD, AWS_SECRET_ACCESS_KEY, MY_TOKEN)' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'

            $cases = @(
                @{ Name = 'OPENAI_API_KEY'; Value = 'sk-proj-fakeSecretValue1234567890abcd'; Line = 'OPENAI_API_KEY=sk-proj-fakeSecretValue1234567890abcd' }
                @{ Name = 'DB_PASSWORD'; Value = 'Sup3rS3cretDbPass!'; Line = 'DB_PASSWORD=Sup3rS3cretDbPass!' }
                @{ Name = 'AWS_SECRET_ACCESS_KEY'; Value = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCY9999KEY'; Line = 'AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCY9999KEY' }
                @{ Name = 'MY_TOKEN'; Value = 'tok_live_9876543210abcdef'; Line = 'MY_TOKEN=tok_live_9876543210abcdef' }
            )

            foreach ($c in $cases) {
                Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Verified "- Saw $($c.Line)")
                $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
                Assert-Equal $save.ExitCode 2 "Expected exit 2 for $($c.Name), got $($save.ExitCode): $($save.Output)"
                Assert-NotContains $save.Output $c.Value "Unmasked secret leaked in output for $($c.Name)"
                Assert-FileNotExists $notePath "Note should not have been saved for $($c.Name)"
            }
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'detects Bearer, AIza, ASIA, glpat-, hf_, npm_, rk_live_, and Azure AccountKey patterns' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'

            $samples = @(
                @{ Name = 'Bearer'; Secret = 'eyJfakeBearerTokenValue9876543210abcd'; Line = 'Authorization: Bearer eyJfakeBearerTokenValue9876543210abcd' }
                @{ Name = 'AIza'; Secret = 'AIza' + 'SyD-FakeGoogleApiKey1234567890abcde'; Line = 'key: AIza' + 'SyD-FakeGoogleApiKey1234567890abcde' }
                @{ Name = 'ASIA'; Secret = 'ASIA' + 'IOSFODNN7EXAMPLE'; Line = 'aws: ASIA' + 'IOSFODNN7EXAMPLE' }
                @{ Name = 'glpat'; Secret = 'glpat-' + 'FakeGitLabToken1234567890'; Line = 'gitlab: glpat-' + 'FakeGitLabToken1234567890' }
                @{ Name = 'hf_'; Secret = 'hf_' + 'FakeHuggingFaceToken1234567890abcdef'; Line = 'hf: hf_' + 'FakeHuggingFaceToken1234567890abcdef' }
                @{ Name = 'npm_'; Secret = 'npm_' + 'FakeNpmRegistryToken1234567890abcd'; Line = 'npm: npm_' + 'FakeNpmRegistryToken1234567890abcd' }
                @{ Name = 'rk_live_'; Secret = 'rk_live_' + 'FakeStripeKey1234567890abcdef'; Line = 'stripe: rk_live_' + 'FakeStripeKey1234567890abcdef' }
                @{ Name = 'Azure AccountKey'; Secret = 'FakeAzureStorageAccountKeyBase64Value1234567890=='; Line = 'DefaultEndpointsProtocol=https;AccountName=demo;AccountKey=FakeAzureStorageAccountKeyBase64Value1234567890==;EndpointSuffix=core.windows.net' }
            )

            foreach ($s in $samples) {
                Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Verified "- Sample $($s.Line)")
                $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
                Assert-Equal $save.ExitCode 2 "Expected exit 2 for $($s.Name), got $($save.ExitCode): $($save.Output)"
                Assert-NotContains $save.Output $s.Secret "Unmasked secret leaked for $($s.Name)"
            }
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'avoids false positives on non-secret identifiers like sha256_hex and placeholders' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'

            $body = New-ValidNoteDraft -Verified @(
                '- Verified token = sha256_hex'
                '- Verified api_key = process.env.OPENAI_API_KEY'
                '- Verified password = <redacted>'
                '- Verified client_secret = changeme'
                '- Verified auth_token = ${MY_TOKEN}'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content $body

            $check = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $check.ExitCode 0 "check failed on safe identifiers: $($check.Output)"
            Assert-Match $check.Output 'Secrets:\s+none found'

            $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $save.ExitCode 0 "save failed on safe identifiers: $($save.Output)"
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'supports per-finding -AllowSecret <id> allowlisting and keeps blocking unallowed findings' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'

            $body = New-ValidNoteDraft -Verified @(
                '- Example token one: ghp_' + 'FirstFakeToken1234567890abcdefghijkl'
                '- Example token two: glpat-' + 'SecondFakeToken9876543210'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content $body

            $blocked = Invoke-Handoff -Sandbox $sb -Arguments @('save') -Subprocess
            Assert-Equal $blocked.ExitCode 2 "Expected exit 2 when secrets unallowed: $($blocked.Output)"
            Assert-FileNotExists $notePath

            $ids = @([regex]::Matches($blocked.Output, '\[id=([0-9a-fA-F]{6})\]') | ForEach-Object { $_.Groups[1].Value })
            Assert-Equal $ids.Count 2 "Expected 2 deterministic 6-hex finding IDs in output:`n$($blocked.Output)"

            # Allow only the first finding -> must still exit 2 for the second
            $partial = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-AllowSecret', $ids[0])
            Assert-Equal $partial.ExitCode 2 "Expected exit 2 when only 1 of 2 secrets allowlisted: $($partial.Output)"
            Assert-FileNotExists $notePath

            # Allow both findings -> must succeed
            $allowed = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-AllowSecret', "$($ids[0]),$($ids[1])") -Subprocess
            Assert-Equal $allowed.ExitCode 0 "Expected exit 0 when all findings allowlisted: $($allowed.Output)"
            Assert-FileExists $notePath
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'redacts @-in-password, empty-username URLs, query-string tokens, and Private key header markers; catches my_prod_pass_2026 without false-flagging prose' {
        $sb = New-TestSandbox
        try {
            # 1) Password containing '@' in remote URL
            Initialize-TestGitRepo -Sandbox $sb -RemoteUrl 'https://user:p@ssword@github.com/org/repo.git'
            $i1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $i1.ExitCode 0 "info failed: $($i1.Output)"
            Assert-NotContains $i1.Output 'p@ssword' 'info leaked @-in-password'
            Assert-NotContains $i1.Output 'ssword@' 'info split remote URL on first @'
            Assert-Match $i1.Output 'https://\*\*\*@github\.com/org/repo\.git'

            # 2) Query-string token in remote URL
            $qTok = 'glpat-' + 'SecretQueryToken123456'
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('remote', 'set-url', 'origin', "https://git.corp.internal/org/repo.git?private_token=$qTok") -Sandbox $sb
            $i2 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $i2.ExitCode 0
            Assert-NotContains $i2.Output 'SecretQueryToken123456' 'info leaked query-string token'

            # 3) Empty-username URL in remote AND inside draft
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('remote', 'set-url', 'origin', 'redis://:s3cr3tpass@127.0.0.1:6379') -Sandbox $sb
            $i3 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $i3.ExitCode 0
            Assert-NotContains $i3.Output 's3cr3tpass' 'info leaked empty-username URL password'

            $draftPath = Get-InfoField -Output $i3.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $i3.Output -Label 'Note'

            foreach ($secretLine in @(
                '- Cache URL: redis://:s3cr3tpass@127.0.0.1:6379',
                '- Env: DB_PASSWORD=my_prod_pass_2026',
                '- Header: Bearer my_live_token_123456'
            )) {
                Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Verified $secretLine)
                $blocked = Invoke-Handoff -Sandbox $sb -Arguments @('save')
                Assert-Equal $blocked.ExitCode 2 "Expected exit 2 for '$secretLine', got $($blocked.ExitCode): $($blocked.Output)"
            }

            # 4) Ordinary prose must NOT false-positive
            $safeProse = @(
                '- Auth token: authentication',
                '- Middleware: Bearer authentication_middleware'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Verified $safeProse)
            $chkSafe = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $chkSafe.ExitCode 0 "check failed on safe prose: $($chkSafe.Output)"
            Assert-Match $chkSafe.Output 'Secrets:\s+none found'

            # 5) Private key PEM header in -Focus is redacted from auto-generated header
            $pem = '-----BEGIN RSA ' + 'PRIVATE KEY-----'
            $savePem = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Focus', "audit $pem handling")
            Assert-Equal $savePem.ExitCode 0 "save with PEM in focus failed: $($savePem.Output)"
            Assert-NotContains (Read-Utf8Text -Path $notePath) $pem 'Header must redact Private key marker'
        } finally {
            Remove-TestSandbox $sb
        }
    }
}

Describe 'handoff.ps1 - Git Drift, Worktrees, Slots & Encoding' {
    BeforeAll {
        $dir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($here) { $here } else { Join-Path (Get-Location).Path 'tests' }
        . (Join-Path $dir 'TestHelpers.ps1')
    }

    It 'tracks unchanged -> ahead commits and previews Dockerfile, app/[id]/page.tsx, @scope/pkg/index.ts with fenced ## headings' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'Dockerfile') -Content "FROM alpine:3.19`nRUN echo v1`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'app\[id]\page.tsx') -Content "export default function Page() { return 'v1'; }`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir '@scope\pkg\index.ts') -Content "export const ver = 1;`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '.') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: add special paths') -Sandbox $sb

            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            $modifiedSection = @(
                '- `Dockerfile:2` - base container build'
                '- `app/[id]/page.tsx:1` - dynamic route component'
                '- `@scope/pkg/index.ts:1` - scoped package export'
                '```markdown'
                '## Fake Heading Inside Fence'
                '- must not end Modified Files section'
                '```'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified $modifiedSection)
            $save = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Focus', 'special paths', '-Tool', 'pester-test')
            Assert-Equal $save.ExitCode 0 "save failed: $($save.Output)"

            # Unchanged state right after save
            $info1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $info1.ExitCode 0
            Assert-Match $info1.Output 'Repo match:\s+yes'
            Assert-Match $info1.Output 'Since save:\s+HEAD unchanged'
            Assert-Match $info1.Output 'Worktree:\s+unchanged since save'

            # Modify all three files and commit
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'Dockerfile') -Content "FROM alpine:3.20`nRUN echo v2`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'app\[id]\page.tsx') -Content "export default function Page() { return 'v2'; }`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir '@scope\pkg\index.ts') -Content "export const ver = 2;`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '.') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: update all three') -Sandbox $sb

            $info2 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $info2.ExitCode 0
            Assert-Match $info2.Output 'Since save:.*1 commit'
            Assert-Match $info2.Output 'History:\s+OK'

            $changes = Invoke-Handoff -Sandbox $sb -Arguments @('changes', '-Preview')
            Assert-Equal $changes.ExitCode 0 "changes -Preview failed: $($changes.Output)"
            Assert-Contains $changes.Output 'Dockerfile'
            Assert-Contains $changes.Output 'app/[id]/page.tsx'
            Assert-Contains $changes.Output '@scope/pkg/index.ts'
            Assert-Contains $changes.Output 'FROM alpine:3.20'
            Assert-Contains $changes.Output "return 'v2'"
            Assert-Contains $changes.Output 'export const ver = 2'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'distinguishes diverged branch switch, backward reset, and same-branch commit --amend rewrite' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb -Branch 'feat/a'
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'a.txt') -Content "a1`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'a.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: a1') -Sandbox $sb

            # Create diverged feat/b branch
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', '-b', 'feat/b') -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'b.txt') -Content "b1`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'b.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: b1') -Sandbox $sb

            # Switch back to feat/a, advance one commit, save note
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', 'feat/a') -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'a.txt') -Content "a2`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'a.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: a2') -Sandbox $sb

            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # 1) Diverged branch switch (feat/a -> feat/b): must NOT falsely claim same-branch REWRITTEN
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', 'feat/b') -Sandbox $sb
            $infoBranch = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $infoBranch.ExitCode 0
            Assert-NotMatch $infoBranch.Output 'History:\s+REWRITTEN' 'Branch switch should not be mislabeled as REWRITTEN'
            Assert-Match $infoBranch.Output 'feat/a.*feat/b' 'Should report branch switch feat/a -> feat/b'

            # 2) Backward reset on same branch (git reset --hard HEAD~1): behind, NOT REWRITTEN
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', 'feat/a') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('reset', '--hard', 'HEAD~1') -Sandbox $sb
            $infoReset = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $infoReset.ExitCode 0
            Assert-NotMatch $infoReset.Output 'History:\s+REWRITTEN' 'Backward reset should not be mislabeled as REWRITTEN'
            Assert-Match $infoReset.Output '(?i)behind|older|reset' 'Should report HEAD is behind saved commit'

            # 3) Same-branch commit --amend rewrite: MUST detect REWRITTEN
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'a.txt') -Content "a3`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'a.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: a3') -Sandbox $sb
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: before amend')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'a.txt') -Content "a3-amended`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'a.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '--amend', '-m', 'feat: a3 amended') -Sandbox $sb
            $infoAmend = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $infoAmend.ExitCode 0
            Assert-Match $infoAmend.Output 'History:\s+REWRITTEN' 'Same-branch commit --amend must report History: REWRITTEN'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'shares canonical .facts.md across git worktrees while keeping exact v0.2.0 hash on main checkout and auto-migrating legacy worktree facts' {
        $sb = New-TestSandbox -RepoName 'main-checkout'
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $expectedBase = Get-V2NoteBaseName -RootPath $sb.RepoDir
            $expectedCanonicalFacts = Join-Path $sb.HandoffDir "$expectedBase.facts.md"

            # Add linked worktree
            $wtDir = Join-Path $sb.Root 'linked-wt'
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('worktree', 'add', '-b', 'wt-branch', $wtDir) -Sandbox $sb

            # Case A: Pre-existing legacy worktree-local facts auto-migrates to canonical path
            $legacyWtBase = Get-V2NoteBaseName -RootPath $wtDir
            $legacyWtFacts = Join-Path $sb.HandoffDir "$legacyWtBase.facts.md"
            $legacyContent = @(
                '# Project facts: linked-wt'
                "<!-- handoff-root: $wtDir -->"
                '<!-- handoff-format: 2 -->'
                ''
                '- **Saved:** 2026-12-01 10:00 (+08:00) | **Root:** `' + $wtDir + '`'
                ''
                '<!-- end of auto header -->'
                ''
                (New-ValidFactsDraft -Decisions '- Migrated worktree decision (Why: legacy, 2026-12-01)')
            ) -join "`n"
            Write-Utf8NoBom -Path $legacyWtFacts -Content $legacyContent

            $wtInfo = Invoke-Handoff -Sandbox $sb -Arguments @('info') -WorkingDirectory $wtDir
            Assert-Equal $wtInfo.ExitCode 0 "worktree info failed: $($wtInfo.Output)"
            Assert-FileExists $expectedCanonicalFacts 'Expected legacy worktree facts to auto-migrate to canonical path'
            Assert-FileNotExists $legacyWtFacts 'Old worktree-local facts should be removed after migration so list has no zombie entry'
            Assert-Contains $wtInfo.Output $expectedCanonicalFacts 'Worktree info should point to canonical facts path'

            $listAfterMig = Invoke-Handoff -Sandbox $sb -Arguments @('list') -WorkingDirectory $wtDir
            Assert-Equal $listAfterMig.ExitCode 0
            Assert-NotContains $listAfterMig.Output (Split-Path -Leaf $legacyWtFacts) 'Migrated worktree facts must not leave zombie entry in list'

            $wtView = Invoke-Handoff -Sandbox $sb -Arguments @('view', '-Facts') -WorkingDirectory $wtDir
            Assert-Equal $wtView.ExitCode 0 "worktree view -Facts failed: $($wtView.Output)"
            Assert-Contains $wtView.Output 'Migrated worktree decision'

            # Case B: Saving facts from main checkout uses exact v0.2.0 hash and is visible in linked worktree
            $mainInfo = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $factsDraft = Get-InfoField -Output $mainInfo.Output -Label 'Facts draft'
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Canonical shared decision (Why: shared across worktrees, 2026-12-04)')
            $saveFacts = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Facts')
            Assert-Equal $saveFacts.ExitCode 0 "main save -Facts failed: $($saveFacts.Output)"
            Assert-FileExists $expectedCanonicalFacts

            $wtView2 = Invoke-Handoff -Sandbox $sb -Arguments @('view', '-Facts') -WorkingDirectory $wtDir
            Assert-Equal $wtView2.ExitCode 0 "worktree view -Facts after main save failed: $($wtView2.Output)"
            Assert-Contains $wtView2.Output 'Canonical shared decision'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'isolates -Slot and -Branch notes and lists slots cleanly' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb -Branch 'feat/auth'

            # Save default note
            $infoDefault = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $defaultDraft = Get-InfoField -Output $infoDefault.Output -Label 'Draft'
            Write-Utf8NoBom -Path $defaultDraft -Content (New-ValidNoteDraft -Objective '- Goal: default note')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # Save named slot note
            $infoSlot = Invoke-Handoff -Sandbox $sb -Arguments @('info', '-Slot', 'perf-fix')
            Assert-Equal $infoSlot.ExitCode 0 "info -Slot failed: $($infoSlot.Output)"
            $slotDraft = Get-InfoField -Output $infoSlot.Output -Label 'Draft'
            $slotNote = Get-InfoField -Output $infoSlot.Output -Label 'Note'
            Assert-Match $slotNote '--perf-fix\.md$'
            Write-Utf8NoBom -Path $slotDraft -Content (New-ValidNoteDraft -Objective '- Goal: perf-fix slot')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Slot', 'perf-fix')).ExitCode 0

            # Save branch slot note
            $infoBranch = Invoke-Handoff -Sandbox $sb -Arguments @('info', '-Branch')
            Assert-Equal $infoBranch.ExitCode 0 "info -Branch failed: $($infoBranch.Output)"
            $branchDraft = Get-InfoField -Output $infoBranch.Output -Label 'Draft'
            $branchNote = Get-InfoField -Output $infoBranch.Output -Label 'Note'
            Assert-Match $branchNote '--feat_auth\.md$|--feat-auth\.md$'
            Write-Utf8NoBom -Path $branchDraft -Content (New-ValidNoteDraft -Objective '- Goal: branch slot')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Branch')).ExitCode 0

            # Verify all 3 stay isolated
            Assert-Contains (Invoke-Handoff -Sandbox $sb -Arguments @('view')).Output 'default note'
            Assert-Contains (Invoke-Handoff -Sandbox $sb -Arguments @('view', '-Slot', 'perf-fix')).Output 'perf-fix slot'
            Assert-Contains (Invoke-Handoff -Sandbox $sb -Arguments @('view', '-Branch')).Output 'branch slot'

            # Verify combined -Slot and -Branch errors cleanly
            $combo = Invoke-Handoff -Sandbox $sb -Arguments @('info', '-Slot', 'x', '-Branch')
            Assert-NotEqual $combo.ExitCode 0 'Combining -Slot and -Branch should fail'

            # Verify list shows all slots
            $list = Invoke-Handoff -Sandbox $sb -Arguments @('list')
            Assert-Equal $list.ExitCode 0
            Assert-Contains $list.Output 'perf-fix'
            Assert-Contains $list.Output (Split-Path -Leaf $branchNote)
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'handles non-git folders and 0-commit git repos cleanly across save, info, and changes' {
        # Non-git folder
        $sbNonGit = New-TestSandbox -RepoName 'plain-folder'
        try {
            Write-Utf8NoBom -Path (Join-Path $sbNonGit.RepoDir 'todo.txt') -Content "hello`n"
            $info0 = Invoke-Handoff -Sandbox $sbNonGit -Arguments @('info')
            Assert-Equal $info0.ExitCode 0 "non-git info failed: $($info0.Output)"
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: non-git work')
            Assert-Equal (Invoke-Handoff -Sandbox $sbNonGit -Arguments @('save')).ExitCode 0

            $info1 = Invoke-Handoff -Sandbox $sbNonGit -Arguments @('info')
            Assert-Equal $info1.ExitCode 0
            $changes1 = Invoke-Handoff -Sandbox $sbNonGit -Arguments @('changes')
            Assert-Equal $changes1.ExitCode 0 "non-git changes must exit 0: $($changes1.Output)"

            # -Branch on non-git must fail cleanly
            $branchErr = Invoke-Handoff -Sandbox $sbNonGit -Arguments @('info', '-Branch')
            Assert-NotEqual $branchErr.ExitCode 0
        } finally {
            Remove-TestSandbox $sbNonGit
        }

        # 0-commit git repo
        $sbZero = New-TestSandbox -RepoName 'zero-commit'
        try {
            Initialize-TestGitRepo -Sandbox $sbZero -NoCommit
            Write-Utf8NoBom -Path (Join-Path $sbZero.RepoDir 'init.txt') -Content "uncommitted`n"
            $info0 = Invoke-Handoff -Sandbox $sbZero -Arguments @('info')
            Assert-Equal $info0.ExitCode 0 "0-commit info failed: $($info0.Output)"
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: zero commit repo')
            Assert-Equal (Invoke-Handoff -Sandbox $sbZero -Arguments @('save')).ExitCode 0

            $info1 = Invoke-Handoff -Sandbox $sbZero -Arguments @('info')
            Assert-Equal $info1.ExitCode 0
            $changes1 = Invoke-Handoff -Sandbox $sbZero -Arguments @('changes')
            Assert-Equal $changes1.ExitCode 0 "0-commit changes must exit 0: $($changes1.Output)"
        } finally {
            Remove-TestSandbox $sbZero
        }
    }

    It 'preserves non-ASCII filenames (café-测试.ts) identically in PS 5.1 and PS 7' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $fileName = "caf$([char]0x00E9)-$([char]0x6D4B)$([char]0x8BD5).ts"
            $filePath = Join-Path $sb.RepoDir $fileName
            Write-Utf8NoBom -Path $filePath -Content "export const greeting = 'caf$([char]0x00E9)';`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '--', $fileName) -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', "feat: add $fileName") -Sandbox $sb

            # Modify the non-ASCII file so it appears in uncommitted header & worktree fingerprint
            Write-Utf8NoBom -Path $filePath -Content "export const greeting = 'caf$([char]0x00E9)-$([char]0x6D4B)$([char]0x8BD5)';`n"

            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info0.Output -Label 'Note'
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified "- ``${fileName}:1`` - updated UTF-8 greeting")
            $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $save.ExitCode 0 "save failed with non-ASCII path: $($save.Output)"

            $savedText = Read-Utf8Text -Path $notePath
            Assert-Contains $savedText $fileName 'Saved note header/body lost UTF-8 filename'

            $infoSame = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $infoSame.ExitCode 0
            Assert-Match $infoSame.Output 'Worktree:\s+unchanged since save'

            # Cross-shell parity check (PS 5.1 <-> PS 7) when alternate PowerShell is available
            $altExe = Get-AlternatePowerShellExe
            if ($altExe) {
                $infoAlt = Invoke-Handoff -Sandbox $sb -Arguments @('info') -PowerShellExe $altExe
                Assert-Equal $infoAlt.ExitCode 0 "Alternate PowerShell ($altExe) info failed: $($infoAlt.Output)"
                Assert-Match $infoAlt.Output 'Worktree:\s+unchanged since save' "Worktree fingerprint differed between PowerShell editions ($altExe)"
            }
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'protects literal end-of-auto-header marker, tightens Test-Draft linting, runs standalone skill scripts, and never pollutes the target repo' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $beforeFiles = (Get-RepoSnapshot -Dir $sb.RepoDir) -join "`n"

            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info0.Output -Label 'Note'
            $factsDraft = Get-InfoField -Output $info0.Output -Label 'Facts draft'

            # 1) Literal end-of-auto-header marker inside body must NOT truncate the body
            $bodyWithMarker = New-ValidNoteDraft -Verified @(
                '- Parser handles literal <!-- end of auto header --> inside body safely'
                '- Body text after marker survives round-trip'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content $bodyWithMarker
            $save = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $save.ExitCode 0 "save with literal marker failed: $($save.Output)"
            $savedText = Read-Utf8Text -Path $notePath
            Assert-Contains $savedText 'Body text after marker survives round-trip'

            # Also verify edit round-trip preserves full body
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('edit')).ExitCode 0
            $editedDraft = Read-Utf8Text -Path $draftPath
            Assert-Contains $editedDraft '## Objective & Status'
            Assert-Contains $editedDraft 'Body text after marker survives round-trip'

            # 2) Test-Draft rejects duplicate ## header
            $dupDraft = (New-ValidNoteDraft) + "`n## Next Steps`n2. Duplicate section`n"
            Write-Utf8NoBom -Path $draftPath -Content $dupDraft
            Assert-NotEqual (Invoke-Handoff -Sandbox $sb -Arguments @('check')).ExitCode 0 'Duplicate section should fail check'

            # 3) Test-Draft rejects cross-file header (## Decisions inside Note; ## Next Steps inside Facts)
            $crossNote = (New-ValidNoteDraft) + "`n## Decisions`n- Wrong file`n"
            Write-Utf8NoBom -Path $draftPath -Content $crossNote
            Assert-NotEqual (Invoke-Handoff -Sandbox $sb -Arguments @('check')).ExitCode 0 'Cross-file ## Decisions in Note should fail check'

            $crossFacts = (New-ValidFactsDraft) + "`n## Next Steps`n1. Wrong file`n"
            Write-Utf8NoBom -Path $factsDraft -Content $crossFacts
            Assert-NotEqual (Invoke-Handoff -Sandbox $sb -Arguments @('check', '-Facts')).ExitCode 0 'Cross-file ## Next Steps in Facts should fail check'

            # 4) Test-Draft rejects empty section without "- None"
            $emptySec = New-ValidNoteDraft -ActiveErrors ''
            Write-Utf8NoBom -Path $draftPath -Content $emptySec
            Assert-NotEqual (Invoke-Handoff -Sandbox $sb -Arguments @('check')).ExitCode 0 'Empty section without - None should fail check'

            # 5) Lean 7-command contract rejects dropped commands
            foreach ($badCmd in @('delete', 'discard-draft', 'rebind', 'restore')) {
                $badRes = Invoke-Handoff -Sandbox $sb -Arguments @($badCmd)
                Assert-NotEqual $badRes.ExitCode 0 "Command '$badCmd' should not exist in handoff.ps1"
            }

            # 6) Standalone scripts in sibling skills work identically
            $repoRoot = Get-HandoffRepoRoot
            foreach ($skill in @('handoff-edit', 'handoff-view', 'handoff-resume')) {
                $siblingScript = Join-Path $repoRoot "skills\$skill\scripts\handoff.ps1"
                Assert-FileExists $siblingScript "Missing script for $skill"
                $sibRes = Invoke-Handoff -Sandbox $sb -Arguments @('info') -ScriptPath $siblingScript
                Assert-Equal $sibRes.ExitCode 0 "Sibling script $skill failed: $($sibRes.Output)"
                Assert-Match $sibRes.Output 'Repo match:\s+yes'
            }

            # 7) Zero repo pollution invariant
            $afterFiles = (Get-RepoSnapshot -Dir $sb.RepoDir) -join "`n"
            Assert-Equal $afterFiles $beforeFiles 'handoff.ps1 must never create or modify files inside the target repo'
            Assert-FileNotExists (Join-Path $sb.RepoDir 'agent.md')
            Assert-FileNotExists (Join-Path $sb.RepoDir 'AGENTS.md')
            Assert-FileNotExists (Join-Path $sb.RepoDir 'CLAUDE.md')
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'handles folder names with --, dotted branch slots, reserved-suffix slot rejection, and strictly read-only view' {
        $sb = New-TestSandbox -RepoName 'my--app'
        try {
            Initialize-TestGitRepo -Sandbox $sb -Branch 'feat/v0.3.0'

            # 1) Unslotted note in a repo folder containing "--" must NOT be labeled as a slot in list
            $i0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draft = Get-InfoField -Output $i0.Output -Label 'Draft'
            $note = Get-InfoField -Output $i0.Output -Label 'Note'
            $factsDraft = Get-InfoField -Output $i0.Output -Label 'Facts draft'
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- Goal: default note in my--app')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')).ExitCode 0

            $list1 = Invoke-Handoff -Sandbox $sb -Arguments @('list')
            Assert-Equal $list1.ExitCode 0
            Assert-NotContains $list1.Output '[slot:' "Unslotted note in my--app was misparsed as a slot:`n$($list1.Output)"

            # 2) Dotted branch slot (feat/v0.3.0) works across info, save, view, and list
            $iBr = Invoke-Handoff -Sandbox $sb -Arguments @('info', '-Branch')
            Assert-Equal $iBr.ExitCode 0 "info -Branch on feat/v0.3.0 failed: $($iBr.Output)"
            $brDraft = Get-InfoField -Output $iBr.Output -Label 'Draft'
            $brNote = Get-InfoField -Output $iBr.Output -Label 'Note'
            Write-Utf8NoBom -Path $brDraft -Content (New-ValidNoteDraft -Objective '- Goal: dotted branch slot')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Branch')).ExitCode 0
            Assert-Contains (Invoke-Handoff -Sandbox $sb -Arguments @('view', '-Branch')).Output 'dotted branch slot'

            $list2 = Invoke-Handoff -Sandbox $sb -Arguments @('list')
            Assert-Equal $list2.ExitCode 0
            Assert-Contains $list2.Output (Split-Path -Leaf $brNote)
            Assert-Match $list2.Output '\[slot:[^\]]*0\.3\.0[^\]]*\].*\+facts' "Dotted branch slot missing slot/+facts label:`n$($list2.Output)"

            # 3) Reserved-suffix slots are rejected
            foreach ($badSlot in @('auth.facts', 'auth.draft', 'auth.prev.1', 'auth.auto-draft')) {
                $badRes = Invoke-Handoff -Sandbox $sb -Arguments @('info', '-Slot', $badSlot)
                Assert-NotEqual $badRes.ExitCode 0 "Reserved-suffix slot '$badSlot' should be rejected"
            }

            # 4) view and list must be strictly read-only (no legacy .prev.md rename on disk)
            $legacyPrev = $note -replace '\.md$', '.prev.md'
            Write-Utf8NoBom -Path $legacyPrev -Content (Read-Utf8Text -Path $note)
            $beforeHandoffFiles = @(Get-ChildItem -LiteralPath $sb.HandoffDir -Force | ForEach-Object { $_.Name } | Sort-Object) -join "`n"
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('view')).ExitCode 0
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('list')).ExitCode 0
            $afterHandoffFiles = @(Get-ChildItem -LiteralPath $sb.HandoffDir -Force | ForEach-Object { $_.Name } | Sort-Object) -join "`n"
            Assert-Equal $afterHandoffFiles $beforeHandoffFiles 'view and list must never mutate files in HANDOFF_DIR'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'previews unbackticked (marketing)/layout.tsx without suffix-matching prose words, and aligns branch-switch history between info and changes' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb -Branch 'main'
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir '(marketing)\layout.tsx') -Content "export const layout = 'v1';`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'bin\test') -Content "echo v1`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '-A') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'add layout and bin/test') -Sandbox $sb

            $i0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draft = Get-InfoField -Output $i0.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Modified '- (marketing)/layout.tsx - updated header layout after test run')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # Fast-forward commit on a new branch modifying both files
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', '-b', 'feat/nav') -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir '(marketing)\layout.tsx') -Content "export const layout = 'v2';`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'bin\test') -Content "echo v2`n"
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '-A') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'feat: nav update') -Sandbox $sb

            $i1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $ch1 = Invoke-Handoff -Sandbox $sb -Arguments @('changes', '-Preview')
            Assert-Equal $i1.ExitCode 0
            Assert-Equal $ch1.ExitCode 0 "changes -Preview failed: $($ch1.Output)"

            # History status should agree on BRANCH SWITCHED
            Assert-Match $i1.Output 'History:\s+BRANCH SWITCHED'
            Assert-Match $ch1.Output 'History:\s+BRANCH SWITCHED'

            # Preview section (after ---) must include (marketing)/layout.tsx and NOT bin/test from prose word "test"
            $previewPart = ($ch1.Output -split '(?m)^---\r?$')[1]
            Assert-Contains $previewPart "layout = 'v2'" "Preview missed unbackticked (marketing)/layout.tsx:`n$previewPart"
            Assert-NotContains $previewPart 'echo v2' "Preview falsely suffix-matched bin/test from prose word 'test':`n$previewPart"
        } finally {
            Remove-TestSandbox $sb
        }
    }
}

Describe 'handoff.ps1 - Concurrency, Backups & AutoDraft' {
    BeforeAll {
        $dir = if ($PSScriptRoot) { $PSScriptRoot } elseif ($here) { $here } else { Join-Path (Get-Location).Path 'tests' }
        . (Join-Path $dir 'TestHelpers.ps1')
    }

    It 'commits note and facts atomically with save -WithFacts and rolls back / leaves facts untouched when note fails' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'
            $factsDraft = Get-InfoField -Output $info.Output -Label 'Facts draft'
            $factsPath = $notePath -replace '\.md$', '.facts.md'

            # Valid paired save
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: paired v1')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Decision v1 (Why: init, 2026-12-04)')
            $res1 = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')
            Assert-Equal $res1.ExitCode 0 "save -WithFacts failed: $($res1.Output)"
            Assert-FileExists $notePath
            Assert-FileExists $factsPath
            Assert-FileNotExists $draftPath
            Assert-FileNotExists $factsDraft

            # Check view prints Facts: line above ---
            $viewRes = Invoke-Handoff -Sandbox $sb -Arguments @('view')
            Assert-Equal $viewRes.ExitCode 0
            $headerPart = ($viewRes.Output -split '(?m)^---\r?$')[0]
            Assert-Match $headerPart 'Facts:' 'view should print Facts: path above --- when facts file exists'

            # Paired save where Facts is valid but Note fails validation -> Facts MUST remain v1!
            $factsBefore = Read-Utf8Text -Path $factsPath
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Decision v2 SHOULD NOT COMMIT (Why: test, 2026-12-04)')
            Write-Utf8NoBom -Path $draftPath -Content "## Objective & Status`n- Incomplete note missing sections`n"
            $res2 = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')
            Assert-NotEqual $res2.ExitCode 0 'save -WithFacts should fail when note draft is invalid'
            $factsAfter = Read-Utf8Text -Path $factsPath
            Assert-Equal $factsAfter $factsBefore 'Facts file must remain unchanged when Note fails in save -WithFacts'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'enforces -ExpectedHash concurrency guard against concurrent modifications' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            $noteHash0 = Get-InfoField -Output $info0.Output -Label 'Note hash'
            Assert-Equal $noteHash0 'NONE' 'Expected Note hash: NONE before first save'

            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: v1')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-ExpectedHash', 'NONE')).ExitCode 0

            $info1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $hash1 = Get-InfoField -Output $info1.Output -Label 'Note hash'
            Assert-Match $hash1 '^[0-9a-fA-F]{16,64}$' "Expected valid Note hash, got '$hash1'"

            # Simulate another session saving v2
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: v2 from other chat')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # Stale session tries to save with old hash1 -> must fail
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: stale overwrite')
            $staleSave = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-ExpectedHash', $hash1)
            Assert-NotEqual $staleSave.ExitCode 0 "Expected stale -ExpectedHash to be rejected: $($staleSave.Output)"

            # Refresh hash and succeed
            $info2 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $hash2 = Get-InfoField -Output $info2.Output -Label 'Note hash'
            Assert-NotEqual $hash2 $hash1
            $freshSave = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-ExpectedHash', $hash2)
            Assert-Equal $freshSave.ExitCode 0 "Expected fresh -ExpectedHash to succeed: $($freshSave.Output)"
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'enforces noteHash:factsHash with save -WithFacts -ExpectedHash, rolls back on >250-line note, and flags newer facts drafts' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $i0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draft = Get-InfoField -Output $i0.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $i0.Output -Label 'Note'
            $factsDraft = Get-InfoField -Output $i0.Output -Label 'Facts draft'
            $factsPath = $notePath -replace '\.md$', '.facts.md'

            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- Goal: v1')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Facts v1 (Why: seed, 2026-12-09)')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')).ExitCode 0

            $i1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $nh1 = Get-InfoField -Output $i1.Output -Label 'Note hash'
            $fh1 = Get-InfoField -Output $i1.Output -Label 'Facts hash'

            # Concurrent chat updates facts only
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Facts v2 concurrent (Why: race, 2026-12-09)')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Facts')).ExitCode 0
            $factsV2 = Read-Utf8Text -Path $factsPath

            # Single hash with -WithFacts must be rejected (exit 1)
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- Goal: v2')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Facts v3 stale (Why: race, 2026-12-09)')
            $rSingle = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts', '-ExpectedHash', $nh1)
            Assert-NotEqual $rSingle.ExitCode 0 'save -WithFacts -ExpectedHash must reject single hash without factsHash'

            # Stale facts hash in noteHash:factsHash pair must be rejected
            $rStale = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts', '-ExpectedHash', "${nh1}:${fh1}")
            Assert-NotEqual $rStale.ExitCode 0 'save -WithFacts -ExpectedHash must reject stale factsHash'
            Assert-Equal (Read-Utf8Text -Path $factsPath) $factsV2 'Facts must remain untouched after ExpectedHash rejection'

            # >250-line note fails and leaves facts untouched + facts draft preserved
            $longBody = (@(1..260 | ForEach-Object { "- line $_" }) -join "`n")
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Verified $longBody)
            $rLong = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')
            Assert-Equal $rLong.ExitCode 1 "Expected exit 1 for >250-line note: $($rLong.Output)"
            Assert-Equal (Read-Utf8Text -Path $factsPath) $factsV2 'Facts must remain untouched when >250-line note fails'
            Assert-FileExists $factsDraft 'Facts draft must be preserved when paired save fails'

            # Refresh both hashes and succeed
            $i2 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $fh2 = Get-InfoField -Output $i2.Output -Label 'Facts hash'
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- Goal: v2 valid')
            $rOk = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts', '-ExpectedHash', "${nh1}:${fh2}")
            Assert-Equal $rOk.ExitCode 0 "Expected save -WithFacts with matching noteHash:factsHash to succeed: $($rOk.Output)"

            # Newer facts draft flagged in info
            Start-Sleep -Milliseconds 1100
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- Newer unconfirmed fact (Why: test, 2026-12-09)')
            $i3 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Match $i3.Output 'Facts draft exists:\s+yes.*NEWER than saved facts' "info should flag newer unconfirmed facts draft:`n$($i3.Output)"
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'discards drafts cleanly with edit -DiscardDraft (single, -Facts, -WithFacts, and idempotent when absent)' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $i0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draft = Get-InfoField -Output $i0.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $i0.Output -Label 'Note'
            $factsDraft = Get-InfoField -Output $i0.Output -Label 'Facts draft'
            $factsPath = $notePath -replace '\.md$', '.facts.md'

            # Save baseline note & facts so we verify DiscardDraft never touches saved files
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft)
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save', '-WithFacts')).ExitCode 0

            # Single note draft discard preserves facts draft
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- discard me')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- keep me (Why: t, 2026-12-09)')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('edit', '-DiscardDraft')).ExitCode 0
            Assert-FileNotExists $draft
            Assert-FileExists $factsDraft

            # Idempotent when draft already absent
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('edit', '-DiscardDraft')).ExitCode 0

            # -Facts discard removes facts draft
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('edit', '-DiscardDraft', '-Facts')).ExitCode 0
            Assert-FileNotExists $factsDraft

            # -WithFacts discard removes both drafts while keeping saved note & facts intact
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Objective '- discard both')
            Write-Utf8NoBom -Path $factsDraft -Content (New-ValidFactsDraft -Decisions '- discard both (Why: t, 2026-12-09)')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('edit', '-DiscardDraft', '-WithFacts')).ExitCode 0
            Assert-FileNotExists $draft
            Assert-FileNotExists $factsDraft
            Assert-FileExists $notePath
            Assert-FileExists $factsPath
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'rotates backups .prev.1.md -> .prev.2.md -> .prev.3.md, migrates legacy .prev.md, and seeds draft with edit -Prev' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'
            $prev1 = $notePath -replace '\.md$', '.prev.1.md'
            $prev2 = $notePath -replace '\.md$', '.prev.2.md'
            $prev3 = $notePath -replace '\.md$', '.prev.3.md'

            foreach ($ver in 1..4) {
                Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective "- Goal: version-$ver")
                $res = Invoke-Handoff -Sandbox $sb -Arguments @('save')
                Assert-Equal $res.ExitCode 0 "save v$ver failed: $($res.Output)"
            }

            Assert-Contains (Read-Utf8Text -Path $notePath) 'version-4'
            Assert-FileExists $prev1
            Assert-FileExists $prev2
            Assert-FileExists $prev3
            Assert-Contains (Read-Utf8Text -Path $prev1) 'version-3'
            Assert-Contains (Read-Utf8Text -Path $prev2) 'version-2'
            Assert-Contains (Read-Utf8Text -Path $prev3) 'version-1'

            $editPrev = Invoke-Handoff -Sandbox $sb -Arguments @('edit', '-Prev')
            Assert-Equal $editPrev.ExitCode 0 "edit -Prev failed: $($editPrev.Output)"
            Assert-FileExists $draftPath
            Assert-Contains (Read-Utf8Text -Path $draftPath) 'version-3'

            # A v0.2.0 single backup (.prev.md) is renamed to .prev.1.md on the next run
            $legacyPrev = $notePath -replace '\.md$', '.prev.md'
            Move-Item -LiteralPath $prev1 -Destination $legacyPrev -Force
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('info')).ExitCode 0
            Assert-FileNotExists $legacyPrev 'Legacy .prev.md should be migrated'
            Assert-Contains (Read-Utf8Text -Path $prev1) 'version-3'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'rejects unknown sections and redacts secrets from -Focus metadata and auto-drafts' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $token = 'ghp_' + 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789'
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info.Output -Label 'Note'

            Write-Utf8NoBom -Path $draftPath -Content ((New-ValidNoteDraft) + "`n`n## Misc`n- stray section`n")
            $bad = Invoke-Handoff -Sandbox $sb -Arguments @('save') -Subprocess
            Assert-Equal $bad.ExitCode 1 "Expected unknown section to be rejected: $($bad.Output)"
            Assert-Contains $bad.Output "unknown section '## Misc'"

            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)
            $ok = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-Focus', "rotate $token")
            Assert-Equal $ok.ExitCode 0 "save -Focus failed: $($ok.Output)"
            Assert-NotContains (Read-Utf8Text -Path $notePath) $token 'Focus metadata must not leak secrets'

            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'leak.txt') -Content 'x'
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'leak.txt') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', "chore: use $token") -Sandbox $sb
            $ad = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-AutoDraft')
            Assert-Equal $ad.ExitCode 0 "save -AutoDraft failed: $($ad.Output)"
            Assert-NotContains (Read-Utf8Text -Path ($notePath -replace '\.md$', '.auto-draft.md')) $token 'Auto-draft must not leak secrets from commit subjects'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'check cross-checks the note file list against git (warnings only, never blocks)' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            foreach ($rel in @('src/auth.ts', 'src/login.ts', 'src/app/[id]/page.tsx')) {
                Write-Utf8NoBom -Path (Join-Path $sb.RepoDir $rel) -Content "v1`n"
            }
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '-A') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'add sources') -Sandbox $sb
            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'

            # Baseline note, so the comparison uses "changes since the last saved note"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/auth.ts') -Content "v2`n"
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/new.ts') -Content "new`n"
            $modified = @(
                '- `src/new.ts:1` - new helper'
                '- `src/login.ts:12` - claims a change that never happened'
                '- `src/app/[id]/page.tsx` [read] - routing reference only'
                '- src/ghost/missing.ts - path that does not exist'
                '- Ran `npm test` and called `refresh()`'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified $modified)
            $res = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $res.ExitCode 0 "check must not fail on accuracy warnings: $($res.Output)"
            Assert-Match $res.Output 'Accuracy:\s+3 warning'
            Assert-Contains $res.Output "'src/login.ts' is listed but has no changes"
            Assert-Contains $res.Output "'src/ghost/missing.ts' is not in the repo"
            Assert-Contains $res.Output "'src/auth.ts' changed but is not mentioned"
            Assert-NotContains $res.Output "'src/new.ts'"
            Assert-NotContains $res.Output 'page.tsx'
            Assert-NotContains $res.Output 'npm'

            $fixed = @(
                '- `src/new.ts:1` - new helper'
                '- `src/auth.ts` - refresh fix'
                '- `src/login.ts` [read] - reference'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified $fixed)
            $ok = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Match $ok.Output 'Accuracy:\s+OK'
            Assert-Match $ok.Output 'Result:\s+OK\s*$'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'check accuracy handles .editorconfig, .gitignore, Dockerfile, Next.js (marketing)/[...slug], spaced paths, prose slashes, code symbols, and -SkipAccuracy' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            foreach ($rel in @('.editorconfig', '.gitignore', 'Dockerfile', 'app/(marketing)/[...slug]/page.tsx', 'docs/my spec.md')) {
                Write-Utf8NoBom -Path (Join-Path $sb.RepoDir $rel) -Content "v1`n"
            }
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '-A') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'seed edge-case paths') -Sandbox $sb

            $i0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draft = Get-InfoField -Output $i0.Output -Label 'Draft'
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft)
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0

            # Modify all 5 tricky paths
            foreach ($rel in @('.editorconfig', '.gitignore', 'Dockerfile', 'app/(marketing)/[...slug]/page.tsx', 'docs/my spec.md')) {
                Write-Utf8NoBom -Path (Join-Path $sb.RepoDir $rel) -Content "v2`n"
            }

            $modified = @(
                '- `.editorconfig` - enforce utf-8-bom for PS5.1/PS7 parity',
                '- `.gitignore` - ignore build output for save/edit and read/write tests',
                '- `Dockerfile` - bump alpine base (yes/no healthcheck)',
                '- `app/(marketing)/[...slug]/page.tsx:1` - catch-all route using `console.log`, `process.env`, and `Object.keys`',
                '- `docs/my spec.md` - document rollout notes'
            ) -join "`n"
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Modified $modified)

            $chk = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $chk.ExitCode 0 "check failed: $($chk.Output)"
            Assert-Match $chk.Output 'Accuracy:\s+OK' "Unexpected accuracy warnings:`n$($chk.Output)"
            Assert-Match $chk.Output 'Result:\s+OK\s*$'

            # -SkipAccuracy skips accuracy warnings when intentionally editing another section
            Write-Utf8NoBom -Path $draft -Content (New-ValidNoteDraft -Modified '- `nonexistent/ghost.ts` - intentional mismatch')
            $skipChk = Invoke-Handoff -Sandbox $sb -Arguments @('check', '-SkipAccuracy')
            Assert-Equal $skipChk.ExitCode 0 "check -SkipAccuracy failed: $($skipChk.Output)"
            Assert-NotMatch $skipChk.Output 'Accuracy:\s+\d+\s+warning' "Expected -SkipAccuracy to omit warnings:`n$($skipChk.Output)"
            Assert-Match $skipChk.Output 'Result:\s+OK\s*$'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'writes deterministic .auto-draft.md with save -AutoDraft without touching saved note or user draft' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            $info0 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info0.Output -Label 'Draft'
            $notePath = Get-InfoField -Output $info0.Output -Label 'Note'
            $autoDraftPath = $notePath -replace '\.md$', '.auto-draft.md'

            # Save an approved note and also leave a user draft in progress
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: approved v1')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0
            $approvedContent = Read-Utf8Text -Path $notePath

            $userDraftContent = New-ValidNoteDraft -Objective '- Goal: user WIP draft'
            Write-Utf8NoBom -Path $draftPath -Content $userDraftContent

            # Ensure auto-draft timestamp is strictly newer than saved note
            Start-Sleep -Milliseconds 1100
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'wip.txt') -Content "unsaved change`n"

            $autoRes = Invoke-Handoff -Sandbox $sb -Arguments @('save', '-AutoDraft')
            Assert-Equal $autoRes.ExitCode 0 "save -AutoDraft failed: $($autoRes.Output)"
            Assert-FileExists $autoDraftPath

            # Saved note and user draft MUST be completely untouched
            Assert-Equal (Read-Utf8Text -Path $notePath) $approvedContent 'save -AutoDraft must not touch saved note'
            Assert-Equal (Read-Utf8Text -Path $draftPath) $userDraftContent 'save -AutoDraft must not touch user .draft.md'

            $info1 = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            Assert-Equal $info1.ExitCode 0
            Assert-Match $info1.Output 'Auto-draft exists:\s+yes' 'info should surface Auto-draft exists: yes when newer than saved note'
            Assert-Match $info1.Output 'Draft exists: yes \(.*written \d{4}-\d{2}-\d{2} \d{2}:\d{2}, NEWER than saved note\)' 'info should flag an unconfirmed draft newer than the saved note'
            Assert-Contains $info1.Output 'wip.txt' 'info should list uncommitted file names underneath Uncommitted count'

            # Saving a curated note replaces and cleans up the stale .auto-draft.md snapshot
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Objective '- Goal: curated v2' -Modified '- `wip.txt:1` - wip file')
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0
            Assert-FileNotExists $autoDraftPath 'Curated save should remove stale .auto-draft.md'
        } finally {
            Remove-TestSandbox $sb
        }
    }

    It 'validates Markdown/file:// links, line-number bounds, Active Errors paths, feature-branch baseline, and changes -Preview links' {
        $sb = New-TestSandbox
        try {
            Initialize-TestGitRepo -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/auth.ts') -Content ("line1`nline2`nline3`nline4`nline5`n")
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/login.ts') -Content ("a`nb`nc`n")
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/app/[id]/page.tsx') -Content ("p1`np2`np3`np4`n")
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', '-A') -Sandbox $sb
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('commit', '-m', 'chore: seed multi-line files') -Sandbox $sb

            # Feature branch commit older than 24h should still count as valid changed file on first save
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('checkout', '-b', 'feat/old-branch-work') -Sandbox $sb
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/featureOld.ts') -Content ("f1`nf2`n")
            $null = Invoke-TestGit -RepoDir $sb.RepoDir -GitArgs @('add', 'src/featureOld.ts') -Sandbox $sb
            $oldDate = '2024-01-10T12:00:00Z'
            $oldEnv = New-SandboxEnv -Sandbox $sb -ExtraEnv @{ GIT_AUTHOR_DATE = $oldDate; GIT_COMMITTER_DATE = $oldDate }
            $commitRes = Invoke-Process -FilePath 'git' -ArgumentList @('-C', $sb.RepoDir, 'commit', '-m', 'feat: old branch file') -WorkingDirectory $sb.RepoDir -Environment $oldEnv
            Assert-Equal $commitRes.ExitCode 0 "Backdated commit failed: $($commitRes.Output)"

            # Also modify src/auth.ts in working tree
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/auth.ts') -Content ("line1`nline2-updated`nline3`nline4`nline5`n")

            $info = Invoke-Handoff -Sandbox $sb -Arguments @('info')
            $draftPath = Get-InfoField -Output $info.Output -Label 'Draft'
            $repoSlash = ($sb.RepoDir -replace '\\', '/').TrimEnd('/')
            $fileUriAuth = "file:///$repoSlash/src/auth.ts"
            $fileUriRoute = "file:///$repoSlash/src/app/%5Bid%5D/page.tsx"

            # 1) Valid Markdown & file:// links with in-bounds #L and :line:col, plus >24h feature branch file
            $validMod = @(
                "- [auth.ts]($fileUriAuth#L1-L5) - updated line 2"
                "- [page.tsx]($fileUriRoute#L2-L4) [read] - route reference"
                '- [featureOld.ts](src/featureOld.ts#L1-L2) - feature branch helper'
                '- [external docs](https://example.com/docs/not-a-repo-file.ts) - external reference'
            ) -join "`n"
            $validErr = @(
                '- Error at `src/login.ts:2:5` (repro: `npm test`)'
                '- Stack frame at internal/process/task_queues.js:95:5 and node_modules/pkg/index.js:999'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified $validMod -ActiveErrors $validErr)
            $chkOk = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $chkOk.ExitCode 0 "check failed: $($chkOk.Output)"
            Assert-Match $chkOk.Output 'Accuracy:\s+OK' "Expected Accuracy: OK for valid file:// & feature-branch refs:`n$($chkOk.Output)"

            # Save note, advance src/auth.ts, and verify changes -Preview resolves file:// link targets
            Assert-Equal (Invoke-Handoff -Sandbox $sb -Arguments @('save')).ExitCode 0
            Write-Utf8NoBom -Path (Join-Path $sb.RepoDir 'src/auth.ts') -Content ("line1`nline2-v3`nline3`nline4`nline5`n")
            $preview = Invoke-Handoff -Sandbox $sb -Arguments @('changes', '-Preview')
            Assert-Equal $preview.ExitCode 0
            Assert-Contains $preview.Output 'line2-v3' 'changes -Preview should diff files referenced via file:/// Markdown links'

            # 2) Out-of-bounds line numbers & typo path inside Active Errors trigger non-blocking warnings on check and save
            $badMod = "- [auth.ts]($fileUriAuth#L2-L50) - stale line range"
            $badErr = @(
                '- Crash in `src/login.ts:40` and `src/typo-missing.ts:10`'
            ) -join "`n"
            Write-Utf8NoBom -Path $draftPath -Content (New-ValidNoteDraft -Modified $badMod -ActiveErrors $badErr)
            $chkWarn = Invoke-Handoff -Sandbox $sb -Arguments @('check')
            Assert-Equal $chkWarn.ExitCode 0 'Line/path warnings must not fail check'
            Assert-Contains $chkWarn.Output "'src/auth.ts#L2-L50' exceeds file length (5 lines)"
            Assert-Contains $chkWarn.Output "[Active Errors] 'src/login.ts:40' exceeds file length (3 lines)"
            Assert-Contains $chkWarn.Output "[Active Errors] 'src/typo-missing.ts' is not in the repo"

            $saveWarn = Invoke-Handoff -Sandbox $sb -Arguments @('save')
            Assert-Equal $saveWarn.ExitCode 0 'Line/path warnings must not block save'
            Assert-Contains $saveWarn.Output 'Accuracy:' 'save should surface remaining Accuracy warnings'
        } finally {
            Remove-TestSandbox $sb
        }
    }
}
