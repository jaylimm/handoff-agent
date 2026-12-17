<#
.SYNOPSIS
    Helper for the handoff skills. Works in Windows PowerShell 5.1 and PowerShell 7.

.DESCRIPTION
    Per-project session handoff notes stored strictly outside the repo in $env:HANDOFF_DIR
    (default %USERPROFILE%\.copilot\handoffs). Never creates or modifies files inside the target repository.

    Note file name:  "<folder-name>-<hash8>.md" (or "<folder-name>-<hash8>--<slot>.md" with -Slot / -Branch).
    Facts file name: "<canonical-folder>-<canonical-hash8>.facts.md" (shared across git worktrees).

    Commands (7):
      info     Show the current repo, note/draft/facts paths, hashes, uncommitted files, git drift, and auto-draft status.
      changes  List commits and changed files since the note was saved (safe on non-git and 0-commit repos).
               -Preview adds a bounded diff for changed files mentioned in "Modified Files & Key Changes".
      check    Validate the draft (sections, lint, size, possible secrets with finding IDs) without saving.
               For notes it also cross-checks file paths and line numbers against git/disk (skip with -SkipAccuracy).
      edit     Copy the saved body (or .prev.1.md with -Prev) into the draft file for editing, or remove
               pending draft file(s) cleanly with -DiscardDraft (supports -Facts and -WithFacts).
      save     Validate the draft, add the auto-generated header, rotate backups (.prev.1/.prev.2/.prev.3),
               and atomically replace the target. Supports -WithFacts (paired atomic commit + rollback),
               -AutoDraft (deterministic git snapshot to .auto-draft.md), -ExpectedHash, -AllowSecret <id>,
               -AllowSecrets, -SkipAccuracy, -Focus, and -Tool.
      list     List every saved note (including slots and facts-only projects) with repo root and save time (read-only).
      view     Print the current project's saved note (or facts with -Facts), or -Note <path> from `list` (read-only).

    Limits: note body warns above 150 lines and is refused above 250; facts body warns above 140 and is refused above 150.
    Exit codes: 0 = OK, 1 = error / draft not savable, 2 = draft not saved because it may contain secrets.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('info', 'check', 'edit', 'save', 'changes', 'list', 'view')]
    [string]$Command = 'info',
    [string]$Folder = (Get-Location).Path,
    [string]$Note,
    [string]$Slot,
    [switch]$Branch,
    [switch]$Facts,
    [switch]$WithFacts,
    [switch]$Prev,
    [switch]$DiscardDraft,
    [switch]$SkipAccuracy,
    [switch]$AutoDraft,
    [switch]$Preview,
    [switch]$AllowSecrets,
    [string[]]$AllowSecret,
    [string]$ExpectedHash,
    [string]$Focus,
    [string]$Tool,
    [int]$WarnLines,
    [int]$MaxLines
)

$ErrorActionPreference = 'Stop'
$defaultHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$HandoffDir = if ($env:HANDOFF_DIR) { $env:HANDOFF_DIR } else { Join-Path $defaultHome '.copilot\handoffs' }
$EndMarker = '<!-- end of auto header -->'
$RequiredSections = @(
    'Objective & Status',
    'Modified Files & Key Changes',
    'Verified Facts',
    'Active Errors',
    'Tried & Failed',
    'Waiting on You',
    'Next Steps'
)
$FactsSections = @('Decisions', "Don't Do", 'Environment & Commands')
$HasCustomWarn = $PSBoundParameters.ContainsKey('WarnLines')
$HasCustomMax = $PSBoundParameters.ContainsKey('MaxLines')
if (-not $HasCustomWarn) { $WarnLines = if ($Facts) { 140 } else { 150 } }
if (-not $HasCustomMax) { $MaxLines = if ($Facts) { 150 } else { 250 } }
$Utf8 = New-Object System.Text.UTF8Encoding($false)
# Windows PowerShell 5.1 writes redirected stdout in the OEM code page; agents read it as UTF-8.
try { if ([Console]::IsOutputRedirected) { [Console]::OutputEncoding = $Utf8 } } catch { Write-Verbose "Could not set UTF-8 output encoding ($_)" }
$FormatVersion = 2
$MaxListed = 20
$MaxPreviewPerFile = 30
$MaxPreviewLines = 120
$MaxFingerprintTotalBytes = [long]25MB

$KnownRootFiles = @(
    'Dockerfile', 'Containerfile', 'Makefile', 'GNUmakefile', 'LICENSE', 'LICENCE',
    'Procfile', 'Justfile', 'Gemfile', 'Rakefile', 'Vagrantfile', 'Brewfile',
    'Jenkinsfile', 'Caddyfile', 'Tiltfile', 'Earthfile', 'CHANGELOG', 'README',
    'NOTICE', 'AUTHORS', 'CODEOWNERS'
)

$KnownFileExtensions = @(
    'ps1', 'psm1', 'psd1', 'ts', 'tsx', 'js', 'jsx', 'mjs', 'cjs', 'py', 'pyi',
    'go', 'rs', 'java', 'kt', 'kts', 'cs', 'fs', 'vb', 'cpp', 'cc', 'cxx', 'c',
    'h', 'hpp', 'rb', 'php', 'swift', 'scala', 'dart', 'lua', 'r', 'jl', 'zig',
    'md', 'mdx', 'txt', 'rst', 'adoc', 'json', 'jsonc', 'jsonl', 'yml', 'yaml',
    'toml', 'ini', 'cfg', 'conf', 'xml', 'html', 'htm', 'css', 'scss', 'sass',
    'less', 'svg', 'sql', 'sh', 'bash', 'zsh', 'fish', 'bat', 'cmd', 'vue',
    'svelte', 'astro', 'prisma', 'graphql', 'gql', 'proto', 'tf', 'tfvars',
    'hcl', 'gradle', 'csproj', 'fsproj', 'vbproj', 'sln', 'props', 'targets',
    'lock', 'dockerfile', 'makefile', 'cmake', 'nix', 'ex', 'exs', 'erl', 'clj',
    'cljs', 'hs', 'ml', 'mli', 'pl', 'pm', 'awk', 'sed', 'csv', 'tsv', 'diff',
    'patch', 'pem', 'crt', 'key', 'pub', 'wasm'
)

$script:GitCommandInfo = Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1
$script:GitExe = if ($script:GitCommandInfo) { $script:GitCommandInfo.Source } else { $null }

$AllowSecretSet = @{}
foreach ($item in @($AllowSecret)) {
    if (-not $item) { continue }
    foreach ($part in ($item -split ',')) {
        $clean = ($part.Trim() -replace '^\[?(?:id=)?([0-9a-fA-F]+)\]?$', '$1').ToLowerInvariant()
        if ($clean) { $AllowSecretSet[$clean] = $true }
    }
}

# Name, regex (named group 's' = the secret part), optional flags:
#   Show       = safe to display unmasked (e.g. PEM header only)
#   CheckValue = apply assignment/bearer value heuristics (catch real secrets, skip placeholders/prose)
$SecretPatterns = @(
    @{ Name = 'GitHub token'; Rx = '\b(?<s>gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,})' },
    @{ Name = 'AWS access key'; Rx = '\b(?<s>(?:AKIA|ASIA)[0-9A-Z]{16})\b' },
    @{ Name = 'Private key'; Rx = '(?<s>-----BEGIN [A-Z ]*PRIVATE KEY-----)'; Show = $true },
    @{ Name = 'Slack token'; Rx = '\b(?<s>xox[abprs]-[A-Za-z0-9-]{10,})' },
    @{ Name = 'Google API key'; Rx = '\b(?<s>AIza[0-9A-Za-z_-]{35})\b' },
    @{ Name = 'GitLab token'; Rx = '\b(?<s>glpat-[0-9A-Za-z_-]{20,})' },
    @{ Name = 'HuggingFace token'; Rx = '\b(?<s>hf_[A-Za-z0-9]{20,})' },
    @{ Name = 'npm token'; Rx = '\b(?<s>npm_[A-Za-z0-9]{20,})' },
    @{ Name = 'Stripe key'; Rx = '\b(?<s>[rs]k_(?:live|test)_[0-9A-Za-z]{16,})' },
    @{ Name = 'API key (sk-...)'; Rx = '\b(?<s>sk-[A-Za-z0-9_-]{20,})' },
    @{ Name = 'JWT'; Rx = '\b(?<s>eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]*)' },
    @{ Name = 'Bearer token'; Rx = '(?i)(?:\bAuthorization\s*:\s*)?\bBearer\s+(?<s>[A-Za-z0-9._~+/=-]{16,})'; CheckValue = $true },
    @{ Name = 'Azure key'; Rx = '(?i)(?:^|[^A-Za-z0-9_])(?:AccountKey|SharedAccessKey)\s*=\s*[''"]?(?<s>[A-Za-z0-9+/=]{20,})' },
    @{ Name = 'Password in URL'; Rx = '[a-zA-Z][a-zA-Z0-9+.-]*://[^\s/:@]*:(?<s>[^\s/?#]+)@' },
    @{ Name = 'Token in URL'; Rx = '(?i)\bhttps?://(?<s>[^\s/:@]{12,})@' },
    @{ Name = 'Query token in URL'; Rx = '(?i)[?&](?:access_token|private_token|auth_token|token|api_key|apikey|password|passwd|secret|sig|signature)=(?<s>[^&#\s]{8,})'; CheckValue = $true },
    @{ Name = 'Connection-string password'; Rx = '(?i)(?:(?<=;\s*)(?:Password|Pwd)\s*=\s*(?<s>[^;\s''"]+)|\b(?:Password|Pwd)\s*=\s*(?<s>[^;\s''"]+)(?=\s*;))' },
    @{ Name = 'Secret assignment'; Rx = '(?i)(?:^|[^A-Za-z0-9_])(?:[A-Za-z0-9_-]+[_-])?(?:password|passwd|secret(?:[_-]?key|[_-]?access[_-]?key)?|api[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret|token)[''"]?\s*[:=]\s*[''"]?(?<s>[^\s''"`,;)}\]]{8,})'; CheckValue = $true }
)

function Stop-WithError([string]$Message) {
    Write-Output "ERROR: $Message"
    exit 1
}

function Get-Sha256Hex([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        if ($null -eq $Bytes) { $Bytes = [byte[]]@() }
        return -join ($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

function Get-FileSha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-Sha256Hex ([IO.File]::ReadAllBytes($Path)))
}

function ConvertTo-NativeArg([string]$Arg) {
    if ($Arg -and $Arg -notmatch '[\s"]') { return $Arg }
    return '"' + (($Arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-GitRaw([string]$Dir, [string[]]$GitArgs) {
    if (-not $script:GitExe) { return $null }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:GitExe
    $psi.Arguments = (@(@('-C', $Dir) + $GitArgs | ForEach-Object { ConvertTo-NativeArg $_ })) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = $null
    $ms = New-Object IO.MemoryStream
    try {
        $p = [Diagnostics.Process]::Start($psi)
        $errTask = $p.StandardError.ReadToEndAsync()
        $p.StandardOutput.BaseStream.CopyTo($ms)
        $p.WaitForExit()
        $null = $errTask.Result
        return [pscustomobject]@{ ExitCode = $p.ExitCode; Bytes = $ms.ToArray() }
    } finally {
        $ms.Dispose()
        if ($null -ne $p) { $p.Dispose() }
    }
}

function Invoke-GitBytes([string]$Dir, [string[]]$GitArgs) {
    $res = Invoke-GitRaw $Dir $GitArgs
    if ($null -eq $res -or $res.ExitCode -ne 0) { return $null }
    return , $res.Bytes
}

function Invoke-GitLines([string]$Dir, [string[]]$GitArgs) {
    # Always returns a [string[]] array (empty @() on error or empty output; never wraps $null into @($null)).
    $bytes = Invoke-GitBytes $Dir $GitArgs
    if ($null -eq $bytes -or $bytes.Length -eq 0) { return , [string[]]@() }
    $text = $Utf8.GetString($bytes) -replace "`r`n", "`n"
    if ($text.EndsWith("`n")) { $text = $text.Substring(0, $text.Length - 1) }
    if ($text.Length -eq 0) { return , [string[]]@() }
    return , [string[]]($text -split "`n")
}

function Invoke-Git([string]$Dir, [string[]]$GitArgs) {
    # Always decode raw stdout bytes as UTF-8 so PS 5.1 (OEM code page) and PS 7 behave identically.
    $lines = Invoke-GitLines $Dir $GitArgs
    if ($lines.Count -eq 0) { return $null }
    if ($lines.Count -eq 1) { return $lines[0] }
    return $lines
}

function Test-Git([string]$Dir, [string[]]$GitArgs) {
    $res = Invoke-GitRaw $Dir $GitArgs
    if ($null -eq $res) { return $false }
    return ($res.ExitCode -eq 0)
}

function Get-EmptyTreeHash([string]$Root) {
    $fmt = Invoke-Git $Root @('rev-parse', '--show-object-format') | Select-Object -First 1
    if ($fmt -eq 'sha256') { return '6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321' }
    return '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
}

function Protect-RemoteUrl([string]$Url) {
    if (-not $Url) { return $Url }
    $safe = $Url
    # Split authority on the LAST '@' before path/query/fragment so passwords containing '@' or empty usernames redact cleanly.
    if ($safe -match '^(?<scheme>[a-zA-Z][a-zA-Z0-9+.-]*://)(?<auth>[^/?#]*)@(?<rest>.+)$') {
        $scheme = $Matches['scheme']
        $auth = $Matches['auth']
        $rest = $Matches['rest']
        $isSsh = $scheme -match '^(?i)(?:git\+)?ssh://$'
        if ($auth.Contains(':') -or (-not $isSsh -and $auth.Length -gt 0)) {
            $safe = "${scheme}***@${rest}"
        }
    }
    # Redact sensitive query-string parameters.
    $safe = [regex]::Replace($safe, '(?i)([?&](?:access_token|private_token|auth_token|token|api_key|apikey|key|password|passwd|secret|sig|signature)=)[^&#\s]+', '${1}***')
    return $safe
}

function Sanitize-HeaderMeta([string]$Value) {
    if (-not $Value) { return $null }
    $v = ($Value -replace '[\r\n]+', ' ').Trim()
    $v = $v -replace '-->', '-- >'
    if (-not $v) { return $null }
    return $v
}

function Normalize-RootPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $trimmed = $full.TrimEnd('\', '/')
    if ($trimmed -match '^[A-Za-z]:$') { return "$trimmed\" }
    return $trimmed
}

function Get-FolderLeaf([string]$Root) {
    $leaf = Split-Path $Root -Leaf
    if (-not $leaf) { $leaf = $Root.TrimEnd('\', '/').TrimEnd(':') }
    $safe = $leaf -replace '[^\w.-]', '_'
    if (-not $safe) { $safe = 'root' }
    return $safe
}

function Get-RepoRoot([string]$Dir) {
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir -PathType Container)) {
        Stop-WithError "Folder not found: $Dir"
    }
    $root = Invoke-Git $Dir @('rev-parse', '--show-toplevel') | Select-Object -First 1
    if (-not $root) { $root = $Dir }
    return (Normalize-RootPath $root)
}

function Get-CanonicalFactsRoot([string]$Root) {
    $common = Invoke-Git $Root @('rev-parse', '--git-common-dir') | Select-Object -First 1
    if (-not $common) { return $Root }
    $commonFull = if ([IO.Path]::IsPathRooted($common)) {
        [IO.Path]::GetFullPath($common)
    } else {
        [IO.Path]::GetFullPath((Join-Path $Root $common))
    }
    $commonNorm = Normalize-RootPath $commonFull
    if ((Split-Path $commonNorm -Leaf) -ieq '.git') {
        $parent = Split-Path $commonNorm -Parent
        if ($parent) { return (Normalize-RootPath $parent) }
    }
    return $commonNorm
}

function Get-BasePath([string]$Root) {
    $hash = (Get-Sha256Hex ($Utf8.GetBytes($Root.ToLowerInvariant()))).Substring(0, 8)
    $name = Get-FolderLeaf $Root
    return (Join-Path $HandoffDir "$name-$hash")
}

function Split-NoteFileName([string]$FileName) {
    # Anchored on the 8-hex root hash so folder names containing "--" (e.g. my--app-51608ee6.md)
    # and slots containing dots (e.g. feat_v0.3.0) both parse unambiguously.
    if ($FileName -match '^(?<base>.+-[0-9a-f]{8})(?:--(?<slot>.+))?\.md$') {
        return [pscustomobject]@{
            Matched = $true
            Base    = $Matches['base']
            Slot    = if ($Matches['slot']) { $Matches['slot'] } else { $null }
        }
    }
    return [pscustomobject]@{ Matched = $false; Base = ($FileName -replace '\.md$', ''); Slot = $null }
}

function ConvertTo-SafeSlot([string]$Name) {
    $raw = $Name.Trim()
    if (-not $raw) { Stop-WithError "Invalid slot name: '$Name'." }
    # Preserve '/' vs '-' separation by mapping path separators to '_', so feat/auth != feat-auth.
    $hadLossy = ($raw -match '--' -or $raw -match '[^\w./\\-]')
    $s = $raw -replace '[/\\]', '_'
    $s = ($s -replace '[^\w.-]', '-') -replace '-{2,}', '-'
    $s = $s.Trim('.-_')
    if (-not $s) { Stop-WithError "Invalid slot name: '$Name'." }

    # Reject reserved names or reserved dot-segments anywhere (e.g. auth.facts, auth.draft, auth.prev.1).
    $segments = @($s -split '\.')
    foreach ($seg in $segments) {
        if ($seg -match '^(?i)(?:prev|draft|auto-draft|facts|archive|tmp)$') {
            Stop-WithError "Reserved slot name or segment in '$Name' (cannot use .facts/.draft/.auto-draft/.prev/.archive/.tmp)."
        }
    }
    if ($s -match '(?i)(?:^|\.)(?:prev(?:\.\d+)?|draft|auto-draft|facts(?:\.(?:prev(?:\.\d+)?|draft|archive))?|archive|tmp)$') {
        Stop-WithError "Reserved slot name: '$Name'."
    }

    $needsHash = $hadLossy -or ($s.Length -gt 64)
    if ($needsHash) {
        $suffix = (Get-Sha256Hex ($Utf8.GetBytes($raw))).Substring(0, 4)
        $prefix = if ($s.Length -gt 59) { $s.Substring(0, 59).TrimEnd('.-_') } else { $s }
        if (-not $prefix) { $prefix = 'slot' }
        $s = "$prefix-$suffix"
    }
    return $s
}

function Get-Untracked([string]$Root) {
    $raw = Invoke-GitBytes $Root @('-c', 'core.quotepath=off', 'ls-files', '-z', '--others', '--exclude-standard')
    if ($null -eq $raw -or $raw.Length -eq 0) { return @() }
    return @($Utf8.GetString($raw) -split "`0" | Where-Object { $_ })
}

function Get-WorktreeFingerprint([string]$Root) {
    # SHA-256 over HEAD + full uncommitted diff + untracked file contents.
    # Distinguishes git failures ($null) from clean/empty diffs, tolerates locked files, caps aggregate reads.
    $ms = New-Object IO.MemoryStream
    try {
        $add = { param([byte[]]$Bytes) if ($Bytes -and $Bytes.Length -gt 0) { $ms.Write($Bytes, 0, $Bytes.Length) }; $ms.WriteByte(0) }
        $head = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', 'HEAD') | Select-Object -First 1
        & $add $Utf8.GetBytes("head:$head")
        $diffArgs = @('-c', 'core.quotepath=off', 'diff', '--binary', '--no-color', '--no-ext-diff', '--no-textconv')
        if ($head) {
            $d = Invoke-GitBytes $Root ($diffArgs + 'HEAD')
            if ($null -eq $d) { return $null }
            & $add $d
        } else {
            $d1 = Invoke-GitBytes $Root ($diffArgs + '--cached')
            $d2 = Invoke-GitBytes $Root $diffArgs
            if ($null -eq $d1 -or $null -eq $d2) { return $null }
            & $add $d1
            & $add $d2
        }
        $untrackedRaw = Invoke-GitRaw $Root @('-c', 'core.quotepath=off', 'ls-files', '-z', '--others', '--exclude-standard')
        if ($null -eq $untrackedRaw -or $untrackedRaw.ExitCode -ne 0) { return $null }
        $untracked = if ($untrackedRaw.Bytes.Length -gt 0) {
            @($Utf8.GetString($untrackedRaw.Bytes) -split "`0" | Where-Object { $_ })
        } else { @() }
        if ($untracked.Count -gt 1) {
            $sorted = [string[]]$untracked
            [Array]::Sort($sorted, [StringComparer]::Ordinal)
            $untracked = $sorted
        }
        $totalRead = [long]0
        foreach ($rel in $untracked) {
            $fi = Get-Item -LiteralPath (Join-Path $Root $rel) -Force -ErrorAction SilentlyContinue
            if (-not $fi -or $fi.PSIsContainer) { continue }
            $content = $null
            if ($fi.Length -le 5MB -and ($totalRead + $fi.Length) -le $MaxFingerprintTotalBytes) {
                try {
                    $fileBytes = [IO.File]::ReadAllBytes($fi.FullName)
                    $totalRead += $fileBytes.Length
                    $content = Get-Sha256Hex $fileBytes
                } catch {
                    $content = "locked|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
                }
            } else {
                $content = "meta|$($fi.Length)|$($fi.LastWriteTimeUtc.Ticks)"
            }
            & $add $Utf8.GetBytes("untracked:$rel|$content")
        }
        return (Get-Sha256Hex $ms.ToArray())
    } finally {
        $ms.Dispose()
    }
}

function Get-LineCount([string]$Path) {
    $fi = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $fi -or $fi.PSIsContainer -or $fi.Length -gt 1MB) { return $null }
    try {
        $bytes = [IO.File]::ReadAllBytes($fi.FullName)
        $probe = [Math]::Min(8192, $bytes.Length)
        for ($i = 0; $i -lt $probe; $i++) {
            if ($bytes[$i] -eq 0) { return $null }
        }
        if ($bytes.Length -eq 0) { return 0 }
        $text = $Utf8.GetString($bytes)
        $n = $text.Split("`n").Count
        if ($text.EndsWith("`n")) { $n-- }
        return $n
    } catch {
        return $null
    }
}

function Get-NumStat([string]$Root, [string]$Base) {
    # path -> "+a/-r" (or "binary") for tracked changes between $Base and the working tree.
    $map = [ordered]@{}
    $diffArgs = if ($Base) {
        @('-c', 'core.quotepath=off', 'diff', '--numstat', '--no-renames', $Base)
    } else {
        @('-c', 'core.quotepath=off', 'diff', '--numstat', '--no-renames', '--cached')
    }
    foreach ($line in (Invoke-GitLines $Root $diffArgs)) {
        if (-not $line) { continue }
        $parts = "$line" -split "`t"
        if ($parts.Count -lt 3) { continue }
        $map[$parts[2]] = if ($parts[0] -eq '-') { 'binary' } else { "+$($parts[0])/-$($parts[1])" }
    }
    if (-not $Base) {
        foreach ($line in (Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'diff', '--numstat', '--no-renames'))) {
            if (-not $line) { continue }
            $parts = "$line" -split "`t"
            if ($parts.Count -lt 3) { continue }
            if (-not $map.Contains($parts[2])) {
                $map[$parts[2]] = if ($parts[0] -eq '-') { 'binary' } else { "+$($parts[0])/-$($parts[1])" }
            }
        }
    }
    return $map
}

function Get-GitState([string]$Root) {
    $state = [ordered]@{ IsGit = $false; Remote = '(none)'; Branch = '(not a git repo)'; RawBranch = $null; Head = ''; HeadSha = $null; Changes = @() }
    if ((Invoke-Git $Root @('rev-parse', '--is-inside-work-tree')) -ne 'true') { return $state }
    $state.IsGit = $true
    $remote = Invoke-Git $Root @('remote', 'get-url', 'origin') | Select-Object -First 1
    if ($remote) { $state.Remote = Protect-RemoteUrl $remote }
    $branch = Invoke-Git $Root @('branch', '--show-current') | Select-Object -First 1
    $state.RawBranch = $branch
    $state.Branch = if ($branch) { $branch } else { '(detached HEAD)' }
    $head = Invoke-Git $Root @('log', '-1', '--format=%h %s') | Select-Object -First 1
    $state.Head = if ($head) { $head } else { '(no commits yet)' }
    $state.HeadSha = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', 'HEAD') | Select-Object -First 1
    $changes = Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'status', '--short', '--untracked-files=all')
    if ($changes.Count -gt 0) { $state.Changes = $changes }
    return $state
}

function Format-Change([string]$Root, [string]$StatusLine, $NumStat) {
    $code = $StatusLine.Substring(0, [Math]::Min(2, $StatusLine.Length))
    $path = if ($StatusLine.Length -gt 3) { $StatusLine.Substring(3) } else { '' }
    if ($path -match ' -> (.+)$') { $path = $Matches[1] }
    $path = $path.Trim('"')
    $extra = ''
    if ($code -eq '??') {
        $full = Join-Path $Root $path
        if (Test-Path -LiteralPath $full -PathType Container) { $extra = ' (new folder)' }
        else {
            $n = Get-LineCount $full
            $extra = if ($null -ne $n) { " (new, $n lines)" } else { ' (new)' }
        }
    } elseif ($NumStat -and $NumStat.Contains($path)) {
        $extra = " ($($NumStat[$path]))"
    }
    return "- ``$($StatusLine.TrimEnd())``$extra"
}

function Read-Note([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $text = $Utf8.GetString($bytes)
    $fileHash = Get-Sha256Hex $bytes
    $hasAutoHeader = ($text -match '^\s*(?:#\s+(?:Handoff|Project facts):|<!--\s*handoff-)')
    $headerText = ''
    $body = $text.Trim()
    if ($hasAutoHeader) {
        $idx = $text.IndexOf($EndMarker)
        if ($idx -ge 0) {
            $headerText = $text.Substring(0, $idx)
            $body = $text.Substring($idx + $EndMarker.Length).Trim()
        } else {
            $headerText = $text
        }
    }

    $root = if ($headerText -match '<!-- handoff-root: (.+?) -->') { $Matches[1] } else { $null }
    $format = if ($headerText -match '<!-- handoff-format: (\d+) -->') { [int]$Matches[1] } else { 1 }
    $headSha = if ($headerText -match '<!-- handoff-head: ([0-9a-f]{7,64}) -->') { $Matches[1] } else { $null }
    $worktree = if ($headerText -match '<!-- handoff-worktree: ([0-9a-f]{64}) -->') { $Matches[1] } else { $null }
    $slotMeta = if ($headerText -match '<!-- handoff-slot: (.+?) -->') { $Matches[1] } else { $null }
    $focusMeta = if ($headerText -match '<!-- handoff-focus: (.+?) -->') { $Matches[1] } else { $null }
    $toolMeta = if ($headerText -match '<!-- handoff-tool: (.+?) -->') { $Matches[1] } else { $null }
    $factsFileMeta = if ($headerText -match '<!-- handoff-facts-file: (.+?) -->') { $Matches[1] } else { $null }
    $branchMeta = if ($headerText -match '<!-- handoff-branch: (.+?) -->') { $Matches[1] } else { $null }
    $saved = if ($headerText -match '\*\*Saved:\*\* ([^|\r\n]+)') { $Matches[1].Trim() } else { $null }

    $branch = $branchMeta
    $shortHead = $null
    if ($headerText -match '(?m)\*\*Branch:\*\*\s+(.+?)\s+@\s+(?:([0-9a-f]{7,40})\b|(\(no commits yet\))|(?=\|))') {
        if (-not $branch) { $branch = $Matches[1].Trim() }
        if ($Matches[2]) { $shortHead = $Matches[2] }
    } elseif (-not $branch -and $headerText -match '(?m)\*\*Branch:\*\*\s+([^|\r\n]+)') {
        $branch = ($Matches[1] -replace '\s+@\s*$', '').Trim()
    }

    $uncommittedAtSave = @()
    if ($headerText -match '(?ms)\*\*Uncommitted at save \(\d+\):\*\*\r?\n(.*)\z') {
        foreach ($line in ($Matches[1] -split "`r?`n")) {
            if ($line -match '^\s*-\s+`(.+?)`') { $uncommittedAtSave += $Matches[1] }
        }
    }

    return [pscustomobject]@{
        Text = $text; Header = $headerText; Root = $root; Format = $format
        HeadRef = $(if ($headSha) { $headSha } else { $shortHead })
        Worktree = $worktree; Saved = $saved; Branch = $branch; Body = $body
        Slot = $slotMeta; Focus = $focusMeta; Tool = $toolMeta; FactsFile = $factsFileMeta
        Hash = $fileHash; UncommittedAtSave = $uncommittedAtSave
    }
}

function Get-SinceSave([string]$Root, $NoteInfo, $GitState) {
    $r = [ordered]@{
        Ref = $NoteInfo.HeadRef; Sha = $null; Head = $null
        Ancestor = $false; Descendant = $false; Ahead = 0; Behind = 0
        BranchSwitched = $false; SavedBranch = $NoteInfo.Branch; CurrentBranch = $GitState.Branch
        WorktreeSaved = $NoteInfo.Worktree; WorktreeNow = $null
    }
    $r.Head = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', 'HEAD') | Select-Object -First 1
    if ($r.Ref) { $r.Sha = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', "$($r.Ref)^{commit}") | Select-Object -First 1 }
    if ($NoteInfo.Branch -and $GitState.Branch -and $NoteInfo.Branch -ne '(not a git repo)' -and $NoteInfo.Branch -ne $GitState.Branch) {
        $r.BranchSwitched = $true
    }
    if ($r.Sha -and $r.Head) {
        if ($r.Sha -eq $r.Head) {
            $r.Ancestor = $true
            $r.Descendant = $true
        } else {
            $r.Ancestor = Test-Git $Root @('merge-base', '--is-ancestor', $r.Sha, $r.Head)
            $r.Descendant = Test-Git $Root @('merge-base', '--is-ancestor', $r.Head, $r.Sha)
            $lr = Invoke-Git $Root @('rev-list', '--left-right', '--count', "$($r.Sha)...$($r.Head)") | Select-Object -First 1
            if ($lr -and $lr -match '^\s*(\d+)\s+(\d+)\s*$') {
                $r.Behind = [int]$Matches[1]
                $r.Ahead = [int]$Matches[2]
            }
        }
    } elseif (-not $r.Ref -and $r.Head) {
        $count = Invoke-Git $Root @('rev-list', '--count', 'HEAD') | Select-Object -First 1
        if ($count) { $r.Ahead = [int]$count }
        $r.Ancestor = $true
    }
    if ($r.WorktreeSaved) { $r.WorktreeNow = Get-WorktreeFingerprint $Root }
    return [pscustomobject]$r
}

function Get-DraftBodyInfo([string]$Path) {
    $raw = [IO.File]::ReadAllText($Path, $Utf8) -replace "`r`n", "`n"
    $working = $raw
    # Only strip up to EndMarker if the draft actually starts with an auto-generated header.
    if ($working -match '^\s*(?:#\s+(?:Handoff|Project facts):|<!--\s*handoff-)') {
        $idx = $working.IndexOf($EndMarker)
        if ($idx -ge 0) {
            $working = $working.Substring($idx + $EndMarker.Length)
        }
    }
    $working = $working.TrimStart()
    $working = $working -replace '^(#\s[^\n]*\n)+', ''
    $body = $working.Trim()

    $lineOffset = 0
    if ($body.Length -gt 0) {
        $pos = $raw.IndexOf($body, [StringComparison]::Ordinal)
        if ($pos -gt 0) {
            $lineOffset = ($raw.Substring(0, $pos).Split("`n").Count) - 1
        }
    }
    return [pscustomobject]@{ Body = $body; LineOffset = $lineOffset }
}

function Test-SecretValueLikelyReal([string]$Value) {
    if (-not $Value -or $Value.Length -lt 8) { return $false }
    # Obvious template / environment variable references
    if ($Value -match '^(\$\{|\$[A-Za-z_]|<[A-Za-z_]|%[^%\s]+%|\{\{|\*{3}|process\.env|os\.environ|env[.:])') { return $false }
    # Obvious placeholder values (intentionally NOT skipping "my_*" so real secrets like my_prod_pass_2026 are caught)
    if ($Value -match '(?i)^(x+|\*+|changeme|redacted|placeholder|password|passwd|secret|token|example|sample|dummy|fake|mock|none|null|true|false|undefined|todo|tbd)$') { return $false }
    if ($Value -match '(?i)^(?:your|enter|insert|replace|example|sample|dummy|placeholder)[_-][A-Za-z0-9_-]+$') { return $false }
    # URLs and file paths
    if ($Value -match '^(?i)https?://') { return $false }
    if ($Value -match '[/\\]' -and $Value -match '(?i)\.(?:txt|md|json|ya?ml|toml|ini|env|conf|cfg|ps1|sh|py|js|ts|pem|key|crt|log)$') { return $false }
    # Non-secret coding/algorithm identifiers such as sha256_hex, md5_hex, hmac_sha256, bearer_token, etc.
    if ($Value -match '(?i)^(?:sha\d*|md5|hmac|crc\d*|base64|hex|utf\d*|ascii|uuid|json|yaml|toml|bearer)[_-][a-z0-9_-]+$') { return $false }
    if ($Value -match '^[a-z][a-z0-9]*_[a-z0-9_]+$' -and $Value -match '(?i)_(?:hex|hash|digest|name|path|file|dir|env|var|ref|type|mode|format|encoding|field|header|param|config|placeholder|example|key|token|secret|password)$' -and $Value.Length -lt 20) {
        return $false
    }
    # Values containing digits (>=8 chars) are strong secret signals once identifiers/placeholders above are excluded.
    if ($Value -match '\d') { return $true }
    # Skip plain lowercase English prose words (e.g. "authentication") and lowercase snake_case code names (e.g. "authentication_middleware").
    if ($Value -cmatch '^[a-z]{3,}(?:_[a-z]{3,})+$') { return $false }
    if ($Value -cmatch '^[a-z]+(?:-[a-z]+)*$' -and $Value.Length -lt 20) { return $false }
    # Catch longer passphrases (>=20 chars) or >=12-char values with symbols or mixed case + separators.
    if ($Value.Length -ge 20) { return $true }
    if ($Value.Length -ge 12) {
        if ($Value -match '[^A-Za-z0-9_-]') { return $true }
        if ($Value -cmatch '[A-Z]' -and $Value -cmatch '[a-z]' -and $Value -match '[_-]') { return $true }
    }
    return $false
}

function Find-Secrets([string]$Text, [int]$LineOffset = 0) {
    $hits = @()
    $lines = ($Text -replace "`r`n", "`n") -split "`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $taken = @()
        foreach ($p in $SecretPatterns) {
            foreach ($m in [regex]::Matches($lines[$i], $p.Rx)) {
                $s = $m.Groups['s']
                if ($s.Value -match '^(\$\{|\$[A-Za-z_]|<[A-Za-z_]|%[^%\s]+%|\{\{|\*{3}|process\.env|os\.environ|env[.:])') { continue }
                if ($s.Value -match '(?i)^(x+|\*+|changeme|redacted|placeholder|password)$') { continue }
                if ($p.CheckValue -and -not (Test-SecretValueLikelyReal $s.Value)) { continue }
                if ($taken | Where-Object { $s.Index -lt $_[1] -and $_[0] -lt ($s.Index + $s.Length) }) { continue }
                $taken += , @($s.Index, ($s.Index + $s.Length))
                $keep = [int][Math]::Min(4, [Math]::Floor($s.Length / 4))
                $shown = if ($p.Show) { $s.Value } else { $s.Value.Substring(0, $keep) + '***' }
                $prefix = $m.Value.Substring(0, $s.Index - $m.Index)
                $id = (Get-Sha256Hex ($Utf8.GetBytes("$($p.Name)|$($s.Value)"))).Substring(0, 6)
                $hits += [pscustomobject]@{
                    Id = $id; Line = $LineOffset + $i + 1; Name = $p.Name
                    Masked = "$prefix$shown"; Value = $s.Value
                }
            }
        }
    }
    return $hits
}

function Protect-HeaderText([string]$HeaderText) {
    # Defense-in-depth: run Find-Secrets on rendered header lines (skipping machine SHA/path markers)
    # and redact every matched secret value (including Private key markers) in-place.
    $lines = ($HeaderText -replace "`r`n", "`n") -split "`n"
    $redactedCount = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^<!--\s*handoff-(?:root|format|head|worktree|facts-file):') { continue }
        $hits = @(Find-Secrets $lines[$i])
        if ($hits.Count -gt 0) {
            foreach ($h in $hits) {
                if ($h.Value) {
                    $lines[$i] = $lines[$i].Replace($h.Value, '***')
                    $redactedCount++
                }
            }
        }
    }
    return [pscustomobject]@{ Text = ($lines -join "`n"); RedactedCount = $redactedCount }
}

function Test-LegacyBody([string]$Body) {
    return ($Body -notmatch '(?m)^##\s+Active Errors\s*$')
}

function Get-FactsCount([string]$Body) {
    $count = 0
    $inFence = $false
    $fenceChar = ''
    foreach ($line in (($Body -replace "`r`n", "`n") -split "`n")) {
        if (-not $inFence -and $line -match '^\s*(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); continue
        }
        if ($inFence) {
            if ($line -match ('^\s*' + [regex]::Escape($fenceChar) + '{3,}\s*$')) { $inFence = $false }
            continue
        }
        if ($line -match '^[-*]\s+\S' -and $line -notmatch '^[-*]\s+None\s*$') { $count++ }
    }
    return $count
}

function Get-MarkdownSections([string]$Body) {
    # Parses top-level "## Heading" sections while ignoring headings inside fenced code blocks.
    $entries = @()
    $inFence = $false
    $fenceChar = ''
    $currentName = $null
    $currentLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in (($Body -replace "`r`n", "`n") -split "`n")) {
        if (-not $inFence -and $line -match '^\s*(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1)
            if ($null -ne $currentName) { $currentLines.Add($line) }
            continue
        }
        if ($inFence) {
            if ($null -ne $currentName) { $currentLines.Add($line) }
            if ($line -match ('^\s*' + [regex]::Escape($fenceChar) + '{3,}\s*$')) { $inFence = $false }
            continue
        }
        if ($line -match '^##\s+(.+?)\s*$') {
            if ($null -ne $currentName) {
                $entries += [pscustomobject]@{ Name = $currentName; Lines = $currentLines.ToArray() }
            }
            $currentName = $Matches[1].Trim()
            $currentLines = New-Object System.Collections.Generic.List[string]
        } elseif ($null -ne $currentName) {
            $currentLines.Add($line)
        }
    }
    if ($null -ne $currentName) {
        $entries += [pscustomobject]@{ Name = $currentName; Lines = $currentLines.ToArray() }
    }
    return $entries
}

function Test-Draft([string]$Path, [bool]$IsFacts, [int]$LimitMaxLines) {
    $info = Get-DraftBodyInfo $Path
    $body = $info.Body
    $required = if ($IsFacts) { $FactsSections } else { $RequiredSections }
    $forbidden = if ($IsFacts) { $RequiredSections } else { $FactsSections }
    $otherLabel = if ($IsFacts) { 'note' } else { 'facts file' }

    $problems = @()
    $parsed = @(Get-MarkdownSections $body)
    $seen = @{}
    foreach ($sec in $parsed) {
        if ($seen.ContainsKey($sec.Name)) {
            $problems += "duplicate section '## $($sec.Name)'"
        } else {
            $seen[$sec.Name] = $sec
        }
        if ($forbidden -contains $sec.Name) {
            $problems += "cross-file section '## $($sec.Name)' belongs in $otherLabel"
        } elseif ($required -notcontains $sec.Name) {
            $problems += "unknown section '## $($sec.Name)' (allowed: $($required -join ', ')); move its content into one of them"
        }
    }
    foreach ($s in $required) {
        if (-not $seen.ContainsKey($s)) {
            $problems += "missing section '## $s'"
        } else {
            $nonEmpty = @($seen[$s].Lines | Where-Object { $_.Trim().Length -gt 0 })
            if ($nonEmpty.Count -eq 0) {
                $problems += "empty section '## $s' (add content or '- None')"
            }
        }
    }
    $lines = if ($body.Length -eq 0) { 0 } else { ($body -split "`n").Count }
    if ($lines -gt $LimitMaxLines) { $problems += "body is $lines lines (limit $LimitMaxLines) - shorten it" }
    return [pscustomobject]@{
        Body = $body; Lines = $lines; Problems = $problems
        Secrets = @(Find-Secrets $body $info.LineOffset)
    }
}

function Format-Secrets($Secrets) {
    foreach ($h in $Secrets) { " - [id=$($h.Id)] Line $($h.Line): $($h.Name)  $($h.Masked)" }
}

function Get-BlockedSecrets($Secrets) {
    if ($AllowSecrets) { return @() }
    return @($Secrets | Where-Object { -not $AllowSecretSet.ContainsKey($_.Id) })
}

function Test-RepoMatchStatus([string]$Path, [bool]$IsFacts, [string]$CheckoutRoot, [string]$CanonicalRoot) {
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ Status = 'MISSING'; Owner = $null } }
    $info = Read-Note $Path
    if (-not $info.Root) { return [pscustomobject]@{ Status = 'UNKNOWN'; Owner = $null } }
    if ($IsFacts) {
        if ([string]::Equals($info.Root, $CanonicalRoot, [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($info.Root, $CheckoutRoot, [StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Status = 'YES'; Owner = $info.Root }
        }
        return [pscustomobject]@{ Status = 'NO'; Owner = $info.Root }
    }
    if ([string]::Equals($info.Root, $CheckoutRoot, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Status = 'YES'; Owner = $info.Root }
    }
    return [pscustomobject]@{ Status = 'NO'; Owner = $info.Root }
}

function Assert-RepoMatch([string]$Path, [bool]$IsFacts, [string]$CheckoutRoot, [string]$CanonicalRoot) {
    $m = Test-RepoMatchStatus $Path $IsFacts $CheckoutRoot $CanonicalRoot
    $label = if ($IsFacts) { 'facts file' } else { 'note' }
    if ($m.Status -eq 'UNKNOWN') {
        Stop-WithError "Repo match UNKNOWN: existing $label has no handoff-root marker ($Path)."
    }
    if ($m.Status -eq 'NO') {
        $expected = if ($IsFacts) { $CanonicalRoot } else { $CheckoutRoot }
        Stop-WithError "Repo match NO: existing $label belongs to $($m.Owner), not $expected."
    }
}

function Clear-ReadOnlyAttribute([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        $attrs = [IO.File]::GetAttributes($Path)
        if ($attrs -band [IO.FileAttributes]::ReadOnly) {
            [IO.File]::SetAttributes($Path, ($attrs -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
    } catch { Write-Verbose "Could not clear ReadOnly attribute on $Path ($_)" }
}

function Get-BackupPaths([string]$TargetPath) {
    return @(
        ($TargetPath -replace '\.md$', '.prev.1.md'),
        ($TargetPath -replace '\.md$', '.prev.2.md'),
        ($TargetPath -replace '\.md$', '.prev.3.md')
    )
}

function Snapshot-FileSet([string]$TargetPath) {
    $paths = @($TargetPath) + (Get-BackupPaths $TargetPath)
    $snap = @()
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) {
            $snap += [pscustomobject]@{ Path = $p; Exists = $true; Bytes = [IO.File]::ReadAllBytes($p) }
        } else {
            $snap += [pscustomobject]@{ Path = $p; Exists = $false; Bytes = $null }
        }
    }
    return $snap
}

function Move-LegacyBackup([string]$TargetPath) {
    # v0.2.0 kept a single "<name>.prev.md"; v0.3.0 rotates ".prev.1.md".."prev.3.md".
    if (-not $TargetPath) { return }
    $legacy = $TargetPath -replace '\.md$', '.prev.md'
    $first = (Get-BackupPaths $TargetPath)[0]
    if ((Test-Path -LiteralPath $legacy) -and -not (Test-Path -LiteralPath $first)) {
        try { Move-Item -LiteralPath $legacy -Destination $first -Force } catch { Write-Verbose "Could not rename legacy backup $legacy ($_)" }
    }
}

function Restore-FileSet($Snapshot) {
    # Returns the paths that could not be restored (empty when the rollback fully succeeded).
    $failed = @()
    foreach ($item in $Snapshot) {
        try {
            if ($item.Exists) {
                Clear-ReadOnlyAttribute $item.Path
                [IO.File]::WriteAllBytes($item.Path, $item.Bytes)
            } elseif (Test-Path -LiteralPath $item.Path) {
                Clear-ReadOnlyAttribute $item.Path
                Remove-Item -LiteralPath $item.Path -Force
            }
        } catch { $failed += $item.Path }
    }
    return $failed
}

function Get-RollbackMessage([string]$What, [string[]]$Failed, [string]$Reason) {
    if ($Failed.Count -eq 0) { return "$What failed and was rolled back: $Reason" }
    return "$What failed: $Reason. ROLLBACK INCOMPLETE - could not restore: $($Failed -join ', '). Check these files manually."
}

function Write-TempFile([string]$TargetPath, [string]$Content) {
    New-Item -ItemType Directory -Force -Path $HandoffDir | Out-Null
    $tmp = "$TargetPath.$PID.$([Guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
    [IO.File]::WriteAllText($tmp, $Content, $Utf8)
    return $tmp
}

function Commit-TempWithRotation([string]$TmpPath, [string]$TargetPath) {
    $backups = Get-BackupPaths $TargetPath
    if (Test-Path -LiteralPath $TargetPath) {
        Clear-ReadOnlyAttribute $TargetPath
        if (Test-Path -LiteralPath $backups[1]) {
            Clear-ReadOnlyAttribute $backups[2]
            Copy-Item -LiteralPath $backups[1] -Destination $backups[2] -Force
        }
        if (Test-Path -LiteralPath $backups[0]) {
            Clear-ReadOnlyAttribute $backups[1]
            Copy-Item -LiteralPath $backups[0] -Destination $backups[1] -Force
        }
        Clear-ReadOnlyAttribute $backups[0]
        Copy-Item -LiteralPath $TargetPath -Destination $backups[0] -Force
        try {
            [IO.File]::Replace($TmpPath, $TargetPath, $null, $true)
        } catch {
            Move-Item -LiteralPath $TmpPath -Destination $TargetPath -Force
        }
    } else {
        Move-Item -LiteralPath $TmpPath -Destination $TargetPath -Force
    }
}

function Build-FactsDocument([string]$CanonicalRoot, [string]$Body, [string]$SafeTool) {
    $toolSuffix = if ($SafeTool) { " | **Tool:** $SafeTool" } else { '' }
    $markers = @(
        "<!-- handoff-root: $CanonicalRoot -->",
        "<!-- handoff-format: $FormatVersion -->"
    )
    if ($SafeTool) { $markers += "<!-- handoff-tool: $SafeTool -->" }
    $headerLines = @(
        "# Project facts: $(Get-FolderLeaf $CanonicalRoot)"
    ) + $markers + @(
        '',
        "- **Saved:** $(Get-Date -Format 'yyyy-MM-dd HH:mm (zzz)') | **Root:** ``$CanonicalRoot``$toolSuffix",
        '',
        $EndMarker,
        ''
    )
    $checked = Protect-HeaderText ($headerLines -join "`n")
    return [pscustomobject]@{ Content = ($checked.Text + $Body + "`n"); HeaderRedacted = $checked.RedactedCount }
}

function Build-NoteDocument([string]$CheckoutRoot, $GitState, [string]$Body, [string]$ResolvedSlot, [string]$SafeFocus, [string]$SafeTool, [string]$FactsFileName) {
    $num = if ($GitState.IsGit) { Get-NumStat $CheckoutRoot $GitState.HeadSha } else { $null }
    $changeLines = if ($GitState.Changes.Count -eq 0) { @('- (none)') } else {
        $shown = @($GitState.Changes | Select-Object -First 25 | ForEach-Object { Format-Change $CheckoutRoot $_ $num })
        if ($GitState.Changes.Count -gt 25) { $shown += "- ...and $($GitState.Changes.Count - 25) more" }
        $shown
    }
    $markers = @("<!-- handoff-format: $FormatVersion -->")
    if ($GitState.IsGit) {
        $markers += "<!-- handoff-branch: $($GitState.Branch) -->"
        if ($GitState.HeadSha) { $markers += "<!-- handoff-head: $($GitState.HeadSha) -->" }
        $fp = Get-WorktreeFingerprint $CheckoutRoot
        if ($fp) { $markers += "<!-- handoff-worktree: $fp -->" }
    }
    if ($ResolvedSlot) { $markers += "<!-- handoff-slot: $ResolvedSlot -->" }
    if ($SafeFocus) { $markers += "<!-- handoff-focus: $SafeFocus -->" }
    if ($SafeTool) { $markers += "<!-- handoff-tool: $SafeTool -->" }
    if ($FactsFileName) { $markers += "<!-- handoff-facts-file: $FactsFileName -->" }

    $metaExtra = ''
    if ($ResolvedSlot) { $metaExtra += " | **Slot:** ``$ResolvedSlot``" }
    if ($SafeFocus) { $metaExtra += " | **Focus:** $SafeFocus" }
    if ($SafeTool) { $metaExtra += " | **Tool:** $SafeTool" }

    $branchLine = if ($GitState.IsGit) {
        "- **Branch:** $($GitState.Branch) @ $($GitState.Head) | **Remote:** $($GitState.Remote)"
    } else {
        "- **Branch:** (not a git repo) | **Remote:** (none)"
    }

    $headerLines = @(
        "# Handoff: $(Get-FolderLeaf $CheckoutRoot)",
        "<!-- handoff-root: $CheckoutRoot -->"
    ) + $markers + @(
        '',
        "- **Saved:** $(Get-Date -Format 'yyyy-MM-dd HH:mm (zzz)') | **Root:** ``$CheckoutRoot``$metaExtra",
        $branchLine,
        "- **Uncommitted at save ($($GitState.Changes.Count)):**"
    ) + $changeLines + @('', $EndMarker, '')

    $checked = Protect-HeaderText ($headerLines -join "`n")
    return [pscustomobject]@{ Content = ($checked.Text + $Body + "`n"); HeaderRedacted = $checked.RedactedCount }
}

function Split-TokenLineSuffix([string]$Raw) {
    $lineStart = $null
    $lineEnd = $null
    $lineRaw = $null
    $clean = $Raw
    if ($clean -match '#L(\d+)(?:-L?(\d+))?$') {
        $lineRaw = "L$($Matches[1])" + $(if ($Matches[2]) { "-L$($Matches[2])" } else { '' })
        $lineStart = [int]$Matches[1]
        $lineEnd = if ($Matches[2]) { [int]$Matches[2] } else { $lineStart }
        $clean = $clean -replace '#L\d+(?:-L?\d+)?$', ''
    } elseif ($clean -match ':(\d+)(?:-(\d+)|:\d+)?$' -and $clean -notmatch '^[A-Za-z]:$') {
        $lineRaw = $Matches[1] + $(if ($Matches[2]) { "-$($Matches[2])" } else { '' })
        $lineStart = [int]$Matches[1]
        $lineEnd = if ($Matches[2]) { [int]$Matches[2] } else { $lineStart }
        $clean = $clean -replace ':\d+(?:[-:]\d+)?$', ''
    }
    return [pscustomobject]@{
        Clean     = $clean
        LineStart = $lineStart
        LineEnd   = $lineEnd
        LineRaw   = $lineRaw
    }
}

function Trim-UnbacktickedOuter([string]$RawToken) {
    $tok = $RawToken.Trim('<', '>', ',', ';', '"', "'", '*')
    # Preserve Next.js root route groups like (marketing)/layout.tsx and [id]/page.tsx.
    if ($tok.StartsWith('(') -and $tok -notmatch '^\([^()\s]+\)[/\\]') { $tok = $tok.TrimStart('(') }
    if ($tok.EndsWith(')') -and $tok -notmatch '[/\\]\([^()\s]+\)$') { $tok = $tok.TrimEnd(')') }
    if ($tok.StartsWith('[') -and $tok -notmatch '^\[[^\[\]\s]+\][/\\]') { $tok = $tok.TrimStart('[') }
    if ($tok.EndsWith(']') -and $tok -notmatch '[/\\]\[[^\[\]\s]+\]$') { $tok = $tok.TrimEnd(']') }
    return $tok
}

function Trim-UnbacktickedToken([string]$RawToken) {
    $tok = Trim-UnbacktickedOuter $RawToken
    $tok = $tok -replace '#L\d+(?:-L?\d+)?$', '' -replace ':\d+(?:[-:]\d+)?$', ''
    $tok = $tok.TrimEnd('.', ':', ',', ';')
    return $tok
}

function Resolve-MarkdownLinkTarget([string]$RawTarget, [string]$Root) {
    if (-not $RawTarget) { return $null }
    $t = $RawTarget.Trim()
    $isFileUri = $false
    if ($t -match '^(?i)file://') {
        $isFileUri = $true
        $t = $t -replace '^(?i)file://(?:localhost)?/?', ''
        try { $t = [Uri]::UnescapeDataString($t) } catch { Write-Verbose "Could not unescape URI token '$t' ($_)" }
    } elseif ($t -match '^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//') {
        return $null
    } else {
        try { $t = [Uri]::UnescapeDataString($t) } catch { Write-Verbose "Could not unescape link token '$t' ($_)" }
    }
    $split = Split-TokenLineSuffix $t
    $clean = ($split.Clean -replace '\\', '/') -replace '^\./', ''
    if ($clean -match '^[A-Za-z]:/') {
        if (-not $Root) { return $null }
        $rootNorm = ($Root -replace '\\', '/').TrimEnd('/') + '/'
        if (-not $clean.StartsWith($rootNorm, [StringComparison]::OrdinalIgnoreCase)) { return $null }
        $clean = $clean.Substring($rootNorm.Length)
    }
    if (-not $clean) { return $null }
    return [pscustomobject]@{
        Path      = $clean
        IsFileUri = $isFileUri
        LineStart = $split.LineStart
        LineEnd   = $split.LineEnd
        LineRaw   = $split.LineRaw
    }
}

function Get-PreviewSectionCandidates([string]$Body, [string]$Root = '') {
    $sec = Get-MarkdownSections $Body | Where-Object { $_.Name -eq 'Modified Files & Key Changes' } | Select-Object -First 1
    if (-not $sec) { return @() }
    $candidates = New-Object System.Collections.Generic.List[string]
    $mdLinkRx = '\[(?<label>(?:`[^`]*`|\[[^\[\]]*\]|[^\[\]])+)\]\((?<target>[^)\s]+)\)'
    $inFence = $false
    $fenceChar = ''
    foreach ($line in $sec.Lines) {
        if (-not $inFence -and $line -match '^\s*(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); continue
        }
        if ($inFence) {
            if ($line -match ('^\s*' + [regex]::Escape($fenceChar) + '{3,}\s*$')) { $inFence = $false }
            continue
        }
        # Markdown link targets first (supports relative paths and file:/// URLs)
        foreach ($lm in [regex]::Matches($line, $mdLinkRx)) {
            $resolved = Resolve-MarkdownLinkTarget $lm.Groups['target'].Value $Root
            if ($null -ne $resolved -and $resolved.Path) { $candidates.Add($resolved.Path) }
        }
        $withoutLinks = [regex]::Replace($line, $mdLinkRx, ' ')
        # Backticked spans (preserves spaces, [id], (group), @scope, extensionless names)
        foreach ($m in [regex]::Matches($withoutLinks, '`([^`]+)`')) {
            $tok = $m.Groups[1].Value.Trim() -replace '#L\d+(?:-L?\d+)?$', '' -replace ':\d+(?:[-:]\d+)?$', ''
            $tok = ($tok -replace '\\', '/') -replace '^\./', ''
            if ($tok -and $tok -notmatch '\s{2,}') { $candidates.Add($tok) }
        }
        # Unbackticked tokens: only include path-like tokens, dotted filenames, or known root files (never bare English words like "test").
        $stripped = [regex]::Replace($withoutLinks, '`[^`]+`', ' ')
        foreach ($rawTok in ($stripped -split '\s+')) {
            if (-not $rawTok) { continue }
            $tok = Trim-UnbacktickedToken $rawTok
            $tok = ($tok -replace '\\', '/') -replace '^\./', ''
            if (-not $tok) { continue }
            $isPathLike = $tok.Contains('/') -or ($tok -match '\.[A-Za-z][A-Za-z0-9._-]*$') -or ($tok -match '^\.[A-Za-z0-9][A-Za-z0-9._-]*$') -or ($KnownRootFiles -contains $tok)
            if ($isPathLike) { $candidates.Add($tok) }
        }
    }
    return @($candidates | Select-Object -Unique)
}

function Test-PathMentioned([string]$RepoPath, [string[]]$Candidates) {
    $norm = $RepoPath -replace '\\', '/'
    foreach ($c in $Candidates) {
        if (-not $c) { continue }
        if ([string]::Equals($norm, $c, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($norm.EndsWith("/$c", [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-SectionFileRefs([string]$Body, [string]$SectionName, [string]$Root, [string[]]$KnownPaths) {
    $sec = Get-MarkdownSections $Body | Where-Object { $_.Name -eq $SectionName } | Select-Object -First 1
    if (-not $sec) { return @() }

    $knownExact = @{}
    $knownDirs = @{}
    foreach ($kp in @($KnownPaths)) {
        if (-not $kp) { continue }
        $norm = $kp -replace '\\', '/'
        $knownExact[$norm.ToLowerInvariant()] = $true
        $slashIdx = $norm.IndexOf('/')
        if ($slashIdx -gt 0) {
            $knownDirs[$norm.Substring(0, $slashIdx).ToLowerInvariant()] = $true
        }
    }
    try {
        foreach ($d in @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue)) {
            $knownDirs[$d.Name.ToLowerInvariant()] = $true
        }
        foreach ($f in @(Get-ChildItem -LiteralPath $Root -File -Force -ErrorAction SilentlyContinue)) {
            $knownExact[$f.Name.ToLowerInvariant()] = $true
        }
    } catch { Write-Verbose "Could not enumerate root entries in $Root ($_)" }

    $codeObjectPrefixes = '^(?i)(?:console|process|object|array|string|number|math|json|promise|date|error|regexp|buffer|window|document|navigator|location|history|system|io|file|path|regex|env|fs|os|sys|req|res|ctx|self|this|e|i)\.'
    $cliCommandPrefix = '^(?i)(?:git|npm|npx|pnpm|yarn|pwsh|powershell|python|py|node|dotnet|cargo|go|make|docker|kubectl|curl|pytest|jest|vitest)\s+'

    $refs = [ordered]@{}
    $mdLinkRx = '\[(?<label>(?:`[^`]*`|\[[^\[\]]*\]|[^\[\]])+)\]\((?<target>[^)\s]+)\)'
    $inFence = $false
    $fenceChar = ''
    foreach ($line in $sec.Lines) {
        if (-not $inFence -and $line -match '^\s*(`{3,}|~{3,})') {
            $inFence = $true; $fenceChar = $Matches[1].Substring(0, 1); continue
        }
        if ($inFence) {
            if ($line -match ('^\s*' + [regex]::Escape($fenceChar) + '{3,}\s*$')) { $inFence = $false }
            continue
        }
        $isRead = $line -match '(?i)\[read\]'
        $rawItems = New-Object System.Collections.Generic.List[object]

        foreach ($lm in [regex]::Matches($line, $mdLinkRx)) {
            $targetRes = Resolve-MarkdownLinkTarget $lm.Groups['target'].Value $Root
            if ($null -ne $targetRes) {
                if ($null -eq $targetRes.LineStart) {
                    $labelVal = ($lm.Groups['label'].Value.Trim() -replace '^`+|`+$', '')
                    $lblSplit = Split-TokenLineSuffix $labelVal
                    if ($null -ne $lblSplit.LineStart) {
                        $targetRes.LineStart = $lblSplit.LineStart
                        $targetRes.LineEnd = $lblSplit.LineEnd
                        $targetRes.LineRaw = $lblSplit.LineRaw
                    }
                }
                $rawItems.Add([pscustomobject]@{
                    Raw               = $targetRes.Path
                    IsBackticked      = $true
                    IsFileUri         = $targetRes.IsFileUri
                    HadRelativePrefix = ($lm.Groups['target'].Value -match '^\.\.?[/\\]')
                    LineStart         = $targetRes.LineStart
                    LineEnd           = $targetRes.LineEnd
                    LineRaw           = $targetRes.LineRaw
                })
            }
        }

        $withoutLinks = [regex]::Replace($line, $mdLinkRx, ' ')
        foreach ($m in [regex]::Matches($withoutLinks, '`([^`]+)`')) {
            $val = $m.Groups[1].Value.Trim()
            if (-not $val) { continue }
            $sp = Split-TokenLineSuffix $val
            $rawItems.Add([pscustomobject]@{
                Raw               = $sp.Clean.Trim()
                IsBackticked      = $true
                IsFileUri         = $false
                HadRelativePrefix = ($val -match '^\.\.?[/\\]')
                LineStart         = $sp.LineStart
                LineEnd           = $sp.LineEnd
                LineRaw           = $sp.LineRaw
            })
        }
        $plain = [regex]::Replace($withoutLinks, '`[^`]+`', ' ')
        foreach ($t in ($plain -split '\s+')) {
            if (-not $t) { continue }
            $outer = Trim-UnbacktickedOuter $t.Trim()
            if (-not $outer) { continue }
            $sp = Split-TokenLineSuffix $outer
            $cleanedPlain = $sp.Clean.TrimEnd('.', ':', ',', ';')
            if (-not $cleanedPlain) { continue }
            $rawItems.Add([pscustomobject]@{
                Raw               = $cleanedPlain
                IsBackticked      = $false
                IsFileUri         = $false
                HadRelativePrefix = ($t.Trim() -match '^\.\.?[/\\]')
                LineStart         = $sp.LineStart
                LineEnd           = $sp.LineEnd
                LineRaw           = $sp.LineRaw
            })
        }

        foreach ($entry in $rawItems) {
            $tok = ($entry.Raw -replace '\\', '/') -replace '^\./', ''
            if (-not $tok) { continue }
            if ($tok -match '^(?:[a-zA-Z]+:)?//' -or $tok -match '[=*?|$@{}]' -or $tok -match '\(\)$') { continue }
            if ($tok -match '^[A-Za-z]:/') {
                $rootNorm = ($Root -replace '\\', '/').TrimEnd('/') + '/'
                if (-not $tok.StartsWith($rootNorm, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $tok = $tok.Substring($rootNorm.Length)
            }
            $isBackticked = [bool]$entry.IsBackticked
            # Allow spaces ONLY inside backticked/linked file paths (never CLI commands like "npm test").
            if ($tok -match '\s') {
                if ((-not $isBackticked -and -not $entry.IsFileUri) -or $tok -match $cliCommandPrefix) { continue }
                $existsSpaced = $knownExact.ContainsKey($tok.ToLowerInvariant()) -or (Test-Path -LiteralPath (Join-Path $Root $tok))
                if (-not $existsSpaced -and -not ($tok.Contains('/') -and $tok -match '\.[A-Za-z][A-Za-z0-9]*$')) { continue }
            }
            if ($tok -notmatch '^[\w@.\[\]()+~ -][\w@.\[\]()+~ /-]*$') { continue }
            # Reject unbalanced parens or function-call-like tokens.
            if (($tok.Contains('(') -or $tok.Contains(')')) -and $tok -notmatch '\([^()\s/]+\)') { continue }

            $tokLower = $tok.ToLowerInvariant()
            $isKnownExact = $knownExact.ContainsKey($tokLower)
            $hasSlash = $tok.Contains('/')
            $isDotfile = ($tok -match '^\.[A-Za-z0-9][A-Za-z0-9._-]*$')
            $extMatch = [regex]::Match($tok, '\.([A-Za-z][A-Za-z0-9]*)$')
            $hasKnownExt = $extMatch.Success -and ($KnownFileExtensions -contains $extMatch.Groups[1].Value.ToLowerInvariant())

            if (-not $isKnownExact) {
                if ($hasSlash) {
                    if (-not $isBackticked) {
                        # Avoid false warnings on prose slash words (save/edit, read/write, PS5.1/PS7, yes/no).
                        $firstSeg = $tok.Substring(0, $tok.IndexOf('/')).ToLowerInvariant()
                        $firstIsDir = $knownDirs.ContainsKey($firstSeg)
                        if (-not ($entry.HadRelativePrefix -or $firstIsDir -or $hasKnownExt)) { continue }
                    }
                } else {
                    # Bare token without '/': accept dotfiles (.editorconfig, .gitignore), known root files (Dockerfile),
                    # or backticked/linked filenames with a real file extension (excluding code expressions like console.log / process.env).
                    $isKnownRootName = ($KnownRootFiles -contains $tok)
                    if ($isDotfile -or $isKnownRootName) {
                        if (-not $isBackticked -and -not $isKnownRootName) { continue }
                    } elseif ($isBackticked -and $hasKnownExt -and ($tok -notmatch $codeObjectPrefixes)) {
                        # Accept backticked mistyped root file with a known source/config extension.
                    } else {
                        continue
                    }
                }
            }

            if (-not $refs.Contains($tok)) {
                $refs[$tok] = [pscustomobject]@{
                    Path      = $tok
                    ReadOnly  = [bool]$isRead
                    IsFileUri = [bool]$entry.IsFileUri
                    LineRefs  = New-Object System.Collections.Generic.List[object]
                }
            } else {
                if (-not $isRead) { $refs[$tok].ReadOnly = $false }
                if ($entry.IsFileUri) { $refs[$tok].IsFileUri = $true }
            }
            if ($null -ne $entry.LineStart) {
                $already = @($refs[$tok].LineRefs | Where-Object { $_.Raw -eq $entry.LineRaw }).Count -gt 0
                if (-not $already) {
                    $refs[$tok].LineRefs.Add([pscustomobject]@{
                        Start = $entry.LineStart
                        End   = $entry.LineEnd
                        Raw   = $entry.LineRaw
                    })
                }
            }
        }
    }
    return @($refs.Values)
}

function Get-NoteFileRefs([string]$Body, [string]$Root, [string[]]$KnownPaths) {
    return @(Get-SectionFileRefs $Body 'Modified Files & Key Changes' $Root $KnownPaths)
}

function Test-RefMatchesPath([string]$Ref, [string]$RepoPath) {
    $p = $RepoPath -replace '\\', '/'
    $r = $Ref.TrimEnd('/')
    if ([string]::Equals($p, $r, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ($p.EndsWith("/$r", [StringComparison]::OrdinalIgnoreCase)) { return $true }
    # Folder reference: any file under it.
    if ($p.StartsWith("$r/", [StringComparison]::OrdinalIgnoreCase) -or $p.IndexOf("/$r/", [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    return $false
}

function Resolve-DiskFileForRef([string]$Root, [string]$RefPath, [string[]]$KnownPaths) {
    $direct = Join-Path $Root $RefPath
    if (Test-Path -LiteralPath $direct -PathType Leaf) { return $direct }
    $matchedPaths = @($KnownPaths | Where-Object { Test-RefMatchesPath $RefPath $_ })
    if ($matchedPaths.Count -eq 1) {
        $cand = Join-Path $Root $matchedPaths[0]
        if (Test-Path -LiteralPath $cand -PathType Leaf) { return $cand }
    }
    return $null
}

function Get-LineRangeWarnings([string]$DiskPath, [string]$DisplayPath, $LineRefs, [string]$Prefix = '') {
    if (-not $DiskPath -or -not $LineRefs -or $LineRefs.Count -eq 0) { return @() }
    $totalLines = Get-LineCount $DiskPath
    if ($null -eq $totalLines) { return @() }
    $out = @()
    foreach ($lr in $LineRefs) {
        $sep = if ($lr.Raw -like 'L*') { '#' } else { ':' }
        if ($lr.Start -lt 1 -or $lr.End -lt $lr.Start) {
            $out += "$Prefix'$DisplayPath$sep$($lr.Raw)' has an invalid line range"
        } elseif (($totalLines -eq 0 -and $lr.Start -gt 1) -or ($totalLines -gt 0 -and ($lr.Start -gt $totalLines -or $lr.End -gt $totalLines))) {
            $out += "$Prefix'$DisplayPath$sep$($lr.Raw)' exceeds file length ($totalLines lines) - re-check current line numbers"
        }
    }
    return $out
}

function Get-FeatureBranchBase([string]$Root, [string]$CurrentBranch) {
    if (-not $CurrentBranch -or $CurrentBranch -in @('main', 'master', 'trunk', 'develop', '(detached HEAD)', '(not a git repo)')) {
        return $null
    }
    $candidates = @()
    $originHead = Invoke-Git $Root @('symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD') | Select-Object -First 1
    if ($originHead) { $candidates += $originHead }
    $candidates += @('origin/main', 'origin/master', 'main', 'master')
    foreach ($cand in ($candidates | Select-Object -Unique)) {
        if ([string]::Equals($cand, $CurrentBranch, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $candSha = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', "$cand^{commit}") | Select-Object -First 1
        if (-not $candSha) { continue }
        $mb = Invoke-Git $Root @('merge-base', $candSha, 'HEAD') | Select-Object -First 1
        if ($mb -and $mb -ne (Invoke-Git $Root @('rev-parse', '--verify', '--quiet', 'HEAD') | Select-Object -First 1)) {
            return [pscustomobject]@{ Name = $cand; Sha = $mb }
        }
    }
    return $null
}

function Get-NoteAccuracy([string]$Root, [string]$Body, $PrevNoteInfo) {
    # Cross-checks the note's file list and line numbers against git/disk. Warnings only; never blocks a save.
    $result = [pscustomobject]@{ Available = $false; Baseline = ''; Warnings = @() }
    $git = Get-GitState $Root
    if (-not $git.IsGit) { return $result }
    $result.Available = $true

    $changed = New-Object System.Collections.Generic.List[string]
    $uncommitted = @(@((Get-NumStat $Root $(if ($git.HeadSha) { 'HEAD' } else { $null })).Keys) + @(Get-Untracked $Root))
    foreach ($p in $uncommitted) { $changed.Add($p) }

    $sessionCommitted = @()
    $baseSha = $null
    if ($PrevNoteInfo -and $PrevNoteInfo.HeadRef -and $git.HeadSha -and $PrevNoteInfo.Root -and [string]::Equals($PrevNoteInfo.Root, $Root, [StringComparison]::OrdinalIgnoreCase)) {
        $baseSha = Invoke-Git $Root @('rev-parse', '--verify', '--quiet', "$($PrevNoteInfo.HeadRef)^{commit}") | Select-Object -First 1
        if ($baseSha -and -not (Test-Git $Root @('merge-base', '--is-ancestor', $baseSha, 'HEAD'))) { $baseSha = $null }
    }
    if ($baseSha) {
        $result.Baseline = "uncommitted changes + commits since the last saved note ($($baseSha.Substring(0, 12)))"
        $sessionCommitted = @(Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'diff', '--name-only', '--no-renames', $baseSha, 'HEAD') | Where-Object { $_ })
    } elseif ($git.HeadSha) {
        $recent24 = @(Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'log', '--since=24.hours', '--name-only', '--pretty=format:', '--no-renames') | Where-Object { $_ })
        $fb = Get-FeatureBranchBase $Root $git.RawBranch
        if ($fb) {
            $branchDiff = @(Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'diff', '--name-only', '--no-renames', $fb.Sha, 'HEAD') | Where-Object { $_ })
            $sessionCommitted = @(@($branchDiff) + @($recent24) | Select-Object -Unique)
            $result.Baseline = "uncommitted changes + branch changes vs $($fb.Name) + commits from the last 24 hours"
        } else {
            $sessionCommitted = $recent24
            $result.Baseline = 'uncommitted changes + commits from the last 24 hours (no earlier note to compare with)'
        }
    } else {
        $result.Baseline = 'uncommitted changes (no commits yet)'
    }
    foreach ($p in $sessionCommitted) { $changed.Add($p) }
    $changedList = @($changed | Select-Object -Unique)

    $tracked = @(Invoke-GitLines $Root @('-c', 'core.quotepath=off', 'ls-files') | Where-Object { $_ })
    $known = @(@($tracked) + @($changedList) | Select-Object -Unique)
    $refs = @(Get-NoteFileRefs $Body $Root $known)
    $warnings = @()

    foreach ($ref in $refs) {
        $isChanged = @($changedList | Where-Object { Test-RefMatchesPath $ref.Path $_ }).Count -gt 0
        $exists = (Test-Path -LiteralPath (Join-Path $Root $ref.Path)) -or (@($known | Where-Object { Test-RefMatchesPath $ref.Path $_ }).Count -gt 0)
        if (-not $isChanged) {
            if (-not $exists) {
                $warnings += "'$($ref.Path)' is not in the repo - check the path (typo, renamed, or wrong project?)"
                continue
            } elseif (-not $ref.ReadOnly) {
                $warnings += "'$($ref.Path)' is listed but has no changes - fix it, or tag the line [read] if it is only a reference"
                continue
            }
        }
        $diskFile = Resolve-DiskFileForRef $Root $ref.Path $known
        if ($diskFile) {
            $warnings += @(Get-LineRangeWarnings $diskFile $ref.Path $ref.LineRefs)
        }
    }

    # Check paths and line numbers in "## Active Errors" (skip external/runtime stack frames like node_modules or missing top-level dirs).
    $errRefs = @(Get-SectionFileRefs $Body 'Active Errors' $Root $known)
    foreach ($eref in $errRefs) {
        if ($eref.Path -match '^(?:node_modules|\.git|dist|build|vendor|__pycache__)(?:/|$)') { continue }
        $diskErrFile = Resolve-DiskFileForRef $Root $eref.Path $known
        if ($diskErrFile) {
            $warnings += @(Get-LineRangeWarnings $diskErrFile $eref.Path $eref.LineRefs '[Active Errors] ')
        } else {
            $existsAny = (Test-Path -LiteralPath (Join-Path $Root $eref.Path)) -or (@($known | Where-Object { Test-RefMatchesPath $eref.Path $_ }).Count -gt 0)
            if (-not $existsAny) {
                $firstSeg = ($eref.Path -split '/')[0]
                $topDirExists = $eref.Path.Contains('/') -and (Test-Path -LiteralPath (Join-Path $Root $firstSeg) -PathType Container)
                if ($topDirExists -or $eref.IsFileUri) {
                    $warnings += "[Active Errors] '$($eref.Path)' is not in the repo - check the error path"
                }
            }
        }
    }

    # Changed files the note never mentions: uncommitted always; committed only when the baseline is the previous note.
    $mustMention = @($uncommitted) + $(if ($baseSha) { $sessionCommitted } else { @() })
    $missing = @($mustMention | Select-Object -Unique | Where-Object {
        $p = $_
        @($refs | Where-Object { Test-RefMatchesPath $_.Path $p }).Count -eq 0
    })
    $shown = @($missing | Select-Object -First 10)
    foreach ($p in $shown) { $warnings += "'$p' changed but is not mentioned - add it if it matters to the next session" }
    if ($missing.Count -gt $shown.Count) { $warnings += "...and $($missing.Count - $shown.Count) more changed file(s) not mentioned" }

    $result.Warnings = $warnings
    return $result
}

function Ensure-WorktreeFactsMigrated([string]$CheckoutRoot, [string]$CanonicalRoot, [string]$CanonicalFactsPath) {
    if ([string]::Equals($CanonicalRoot, $CheckoutRoot, [StringComparison]::OrdinalIgnoreCase)) { return }
    if (Test-Path -LiteralPath $CanonicalFactsPath) { return }
    $localFacts = "$(Get-BasePath $CheckoutRoot).facts.md"
    if (-not (Test-Path -LiteralPath $localFacts)) { return }
    $m = Test-RepoMatchStatus $localFacts $true $CheckoutRoot $CanonicalRoot
    if ($m.Status -eq 'YES') {
        try {
            # Re-own the migrated file so every worktree (and the main checkout) passes the repo-match check,
            # then remove the old worktree-local copy so `list` never displays a stale duplicate.
            $text = [IO.File]::ReadAllText($localFacts, $Utf8)
            $text = $text.Replace("<!-- handoff-root: $($m.Owner) -->", "<!-- handoff-root: $CanonicalRoot -->")
            $text = $text.Replace("**Root:** ``$($m.Owner)``", "**Root:** ``$CanonicalRoot``")
            $tmp = Write-TempFile $CanonicalFactsPath $text
            Move-Item -LiteralPath $tmp -Destination $CanonicalFactsPath -Force
            if (Test-Path -LiteralPath $CanonicalFactsPath) {
                Clear-ReadOnlyAttribute $localFacts
                Remove-Item -LiteralPath $localFacts -Force -ErrorAction SilentlyContinue
            }
        } catch {
            Write-Verbose "Could not migrate legacy worktree facts $localFacts ($_)"
        }
    }
}

# Validate flag combinations
if ($Slot -and $Branch) { Stop-WithError "Cannot use -Slot and -Branch together." }
if ($Facts -and $WithFacts) { Stop-WithError "Cannot use -Facts and -WithFacts together." }
if ($AutoDraft -and $Command -ne 'save') { Stop-WithError "-AutoDraft is only supported with 'save'." }
if ($DiscardDraft -and $Command -ne 'edit') { Stop-WithError "-DiscardDraft is only supported with 'edit'." }
if ($DiscardDraft -and $Prev) { Stop-WithError "Cannot use -DiscardDraft and -Prev together." }
if ($WithFacts -and $Command -notin @('save', 'edit')) { Stop-WithError "-WithFacts is only supported with 'save' or 'edit -DiscardDraft'." }
if ($WithFacts -and $Command -eq 'edit' -and -not $DiscardDraft) { Stop-WithError "-WithFacts with 'edit' requires -DiscardDraft." }
if ($SkipAccuracy -and $Command -notin @('check', 'save')) { Stop-WithError "-SkipAccuracy is only supported with 'check' or 'save'." }
if ($Prev -and $Command -ne 'edit') { Stop-WithError "-Prev is only supported with 'edit'." }

$root = $null
$canonicalRoot = $null
$resolvedSlot = $null
$git = $null

# `list` and `view -Note` can run even if $Folder is unusual, but when $Folder exists resolve normally.
if ($Command -eq 'list' -or ($Command -eq 'view' -and $Note)) {
    if ($Folder -and (Test-Path -LiteralPath $Folder -PathType Container)) {
        $root = Get-RepoRoot $Folder
        $canonicalRoot = Get-CanonicalFactsRoot $root
    }
} else {
    $root = Get-RepoRoot $Folder
    $canonicalRoot = Get-CanonicalFactsRoot $root
}

if ($Branch) {
    if (-not $root) { Stop-WithError "-Branch requires a valid repository folder." }
    $git = Get-GitState $root
    if (-not $git.IsGit) { Stop-WithError "-Branch requires a git repository." }
    if (-not $git.RawBranch) { Stop-WithError "Cannot use -Branch on a detached HEAD; use -Slot <name> instead." }
    $resolvedSlot = ConvertTo-SafeSlot $git.RawBranch
} elseif ($Slot) {
    $resolvedSlot = ConvertTo-SafeSlot $Slot
}

$noteBase = if ($root) { Get-BasePath $root } else { $null }
$canonicalBase = if ($canonicalRoot) { Get-BasePath $canonicalRoot } else { $null }
$notePath = if ($noteBase) {
    if ($resolvedSlot) { "$noteBase--$resolvedSlot.md" } else { "$noteBase.md" }
} else { $null }
$noteDraftPath = if ($notePath) { $notePath -replace '\.md$', '.draft.md' } else { $null }
$noteAutoDraftPath = if ($notePath) { $notePath -replace '\.md$', '.auto-draft.md' } else { $null }
$factsPath = if ($canonicalBase) { "$canonicalBase.facts.md" } else { $null }
$factsDraftPath = if ($canonicalBase) { "$canonicalBase.facts.draft.md" } else { $null }
$factsFileName = if ($factsPath) { Split-Path $factsPath -Leaf } else { $null }

# Keep `view` and `list` strictly read-only (never mutate disk during read-only inspection).
if ($Command -notin @('list', 'view')) {
    if ($root -and $canonicalRoot -and $factsPath) {
        Ensure-WorktreeFactsMigrated $root $canonicalRoot $factsPath
    }
    Move-LegacyBackup $notePath
    Move-LegacyBackup $factsPath
}

$targetPath = if ($Facts) { $factsPath } else { $notePath }
$draftPath = if ($Facts) { $factsDraftPath } else { $noteDraftPath }
$prevPath = if ($targetPath) { (Get-BackupPaths $targetPath)[0] } else { $null }
$kind = if ($Facts) { 'facts file' } else { 'note' }

switch ($Command) {
    'info' {
        New-Item -ItemType Directory -Force -Path $HandoffDir | Out-Null
        if (-not $git) { $git = Get-GitState $root }
        "Repo root:    $root"
        "Remote:       $($git.Remote)"
        "Branch now:   $($git.Branch)$(if ($git.Head) { " @ $($git.Head)" })"
        "Uncommitted:  $($git.Changes.Count) file(s)"
        if ($git.Changes.Count -gt 0) {
            $infoNum = if ($git.IsGit) { Get-NumStat $root $git.HeadSha } else { $null }
            $git.Changes | Select-Object -First 25 | ForEach-Object { "  $(Format-Change $root $_ $infoNum)" }
            if ($git.Changes.Count -gt 25) { "  - ...and $($git.Changes.Count - 25) more" }
        }
        if ($resolvedSlot) { "Slot:         $resolvedSlot" }
        "Note:         $notePath"
        "Draft:        $noteDraftPath"
        if (Test-Path -LiteralPath $notePath) {
            $noteInfo = Read-Note $notePath
            $lines = (($noteInfo.Text -replace "`r`n", "`n") -split "`n").Count
            "Note exists:  yes (saved $($noteInfo.Saved), $lines lines)"
            "Note hash:    $($noteInfo.Hash)"
            if ($noteInfo.Focus) { "Focus:        $($noteInfo.Focus)" }
            if ($noteInfo.Tool) { "Saved by:     $($noteInfo.Tool)" }
            if (Test-LegacyBody $noteInfo.Body) {
                "Note layout:  LEGACY (no '## Active Errors'; has Decisions/Don't Do in the note). The next /handoff-save migrates it."
            }
            $rm = Test-RepoMatchStatus $notePath $false $root $canonicalRoot
            if ($rm.Status -eq 'UNKNOWN') {
                "Repo match:   UNKNOWN - note has no handoff-root marker"
            } elseif ($rm.Status -eq 'YES') {
                "Repo match:   yes"
            } else {
                "Repo match:   NO - note belongs to $($rm.Owner)"
            }
            if ($noteInfo.Branch -and $git.IsGit -and $noteInfo.Branch -ne '(not a git repo)' -and $noteInfo.Branch -ne $git.Branch) {
                "Branch note:  note was saved on '$($noteInfo.Branch)', current branch is '$($git.Branch)'"
            }
            if ($rm.Status -eq 'YES') {
                if (-not $git.IsGit) {
                    "Git drift:    N/A (not a git repo)"
                } else {
                    $since = Get-SinceSave $root $noteInfo $git
                    if (-not $since.Ref -and -not $since.Head) {
                        "Saved at:     (no commits yet) (saved $($noteInfo.Saved), format $($noteInfo.Format))"
                        "Since save:   no commits yet"
                        "History:      OK"
                    } elseif (-not $since.Ref -and $since.Head) {
                        "Saved at:     (no commits yet) (saved $($noteInfo.Saved), format $($noteInfo.Format))"
                        "Since save:   $($since.Ahead) commit(s) ahead since save"
                        "History:      OK"
                    } else {
                        $shown = if ($since.Sha) { $since.Sha.Substring(0, 12) } else { $since.Ref }
                        "Saved at:     $shown (saved $($noteInfo.Saved), format $($noteInfo.Format))"
                        if (-not $since.Sha) {
                            "Since save:   UNKNOWN"
                            "History:      UNKNOWN - saved commit $($since.Ref) not found in this repo"
                        } elseif ($since.Sha -eq $since.Head) {
                            "Since save:   HEAD unchanged"
                            "History:      OK"
                        } elseif ($since.BranchSwitched) {
                            "Since save:   branch switched ($($since.SavedBranch) -> $($since.CurrentBranch): +$($since.Ahead)/-$($since.Behind))"
                            "History:      BRANCH SWITCHED - current branch differs from saved branch"
                        } elseif ($since.Ancestor) {
                            "Since save:   $($since.Ahead) commit(s) ahead since save"
                            "History:      OK"
                            $aheadSummary = Invoke-GitLines $root @('log', '--oneline', '--no-decorate', "$($since.Sha)..HEAD")
                            $aheadSummary | Select-Object -First 10 | ForEach-Object { "  - $_" }
                            if ($aheadSummary.Count -gt 10) { "  - ...and $($aheadSummary.Count - 10) more" }
                        } elseif ($since.Descendant) {
                            "Since save:   $($since.Behind) commit(s) behind saved commit"
                            "History:      BEHIND - HEAD is $($since.Behind) commit(s) behind saved commit (reset or older checkout)"
                        } else {
                            "Since save:   +$($since.Ahead)/-$($since.Behind) commit(s) diverged from saved commit"
                            "History:      REWRITTEN - saved commit is not an ancestor of HEAD (rebase, amend, reset or force-push)"
                        }
                    }
                    if (-not $since.WorktreeSaved) {
                        "Worktree:     UNKNOWN - note was saved by an older version (no fingerprint)"
                    } elseif ($null -eq $since.WorktreeNow) {
                        "Worktree:     UNKNOWN - failed to compute current worktree fingerprint"
                    } elseif ($since.WorktreeNow -eq $since.WorktreeSaved) {
                        "Worktree:     unchanged since save"
                    } else {
                        "Worktree:     changed since save (run ``changes`` for details)"
                    }
                }
            }
        } else {
            "Note exists:  no"
            "Note hash:    NONE"
        }
        if (Test-Path -LiteralPath $noteDraftPath) {
            $drItem = Get-Item -LiteralPath $noteDraftPath
            $drNewer = if (Test-Path -LiteralPath $notePath) {
                if ($drItem.LastWriteTimeUtc -gt (Get-Item -LiteralPath $notePath).LastWriteTimeUtc) { ', NEWER than saved note' } else { ', older than saved note' }
            } else { '' }
            "Draft exists: yes (unsaved draft from an earlier wrap-up, written $($drItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))$drNewer)"
        }
        if (Test-Path -LiteralPath $noteAutoDraftPath) {
            $adItem = Get-Item -LiteralPath $noteAutoDraftPath
            $showAuto = $true
            if (Test-Path -LiteralPath $notePath) {
                $noteItem = Get-Item -LiteralPath $notePath
                $showAuto = ($adItem.LastWriteTimeUtc -gt $noteItem.LastWriteTimeUtc)
            }
            if ($showAuto) {
                $adInfo = Read-Note $noteAutoDraftPath
                $adSaved = if ($adInfo.Saved) { $adInfo.Saved } else { $adItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }
                "Auto-draft exists: yes ($noteAutoDraftPath, $adSaved)"
            }
        }
        if (Test-Path -LiteralPath $factsPath) {
            $factsInfo = Read-Note $factsPath
            $fm = Test-RepoMatchStatus $factsPath $true $root $canonicalRoot
            $match = if ($fm.Status -eq 'YES') { '' }
                elseif ($fm.Status -eq 'UNKNOWN') { ' - UNKNOWN repo match (no handoff-root marker)' }
                else { " - NO repo match, belongs to $($fm.Owner)" }
            "Facts:        $factsPath ($(Get-FactsCount $factsInfo.Body) entries, updated $($factsInfo.Saved))$match"
            "Facts hash:   $($factsInfo.Hash)"
        } else {
            "Facts:        none yet ($factsPath)"
            "Facts hash:   NONE"
        }
        "Facts draft:  $factsDraftPath"
        if (Test-Path -LiteralPath $factsDraftPath) {
            $fdrItem = Get-Item -LiteralPath $factsDraftPath
            $fdrNewer = if (Test-Path -LiteralPath $factsPath) {
                if ($fdrItem.LastWriteTimeUtc -gt (Get-Item -LiteralPath $factsPath).LastWriteTimeUtc) { ', NEWER than saved facts' } else { ', older than saved facts' }
            } else { '' }
            "Facts draft exists: yes (unsaved facts draft from an earlier wrap-up, written $($fdrItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))$fdrNewer)"
        }
    }

    'edit' {
        if ($DiscardDraft) {
            $toRemove = if ($WithFacts) {
                @($noteDraftPath, $factsDraftPath)
            } elseif ($Facts) {
                @($factsDraftPath)
            } else {
                @($noteDraftPath)
            }
            $removed = @()
            foreach ($p in $toRemove) {
                if ($p -and (Test-Path -LiteralPath $p)) {
                    Clear-ReadOnlyAttribute $p
                    Remove-Item -LiteralPath $p -Force
                    $removed += $p
                }
            }
            if ($removed.Count -gt 0) {
                "Discarded draft(s): $($removed -join ', ')"
            } else {
                "No draft to discard."
            }
            break
        }
        New-Item -ItemType Directory -Force -Path $HandoffDir | Out-Null
        if ($Prev) {
            if (-not (Test-Path -LiteralPath $prevPath)) {
                Stop-WithError "No previous backup for $kind ($prevPath)."
            }
            Assert-RepoMatch $prevPath ([bool]$Facts) $root $canonicalRoot
            $body = (Read-Note $prevPath).Body
            if (-not $Facts -and (Test-LegacyBody $body)) {
                Stop-WithError "Previous note uses legacy layout (no '## Active Errors')."
            }
            [IO.File]::WriteAllText($draftPath, $body + "`n", $Utf8)
            "Draft created from previous ${kind}: $draftPath"
            break
        }
        if ($Facts -and -not (Test-Path -LiteralPath $factsPath)) {
            $template = ($FactsSections | ForEach-Object { "## $_`n- None" }) -join "`n"
            [IO.File]::WriteAllText($draftPath, $template + "`n", $Utf8)
            "No facts file yet. Empty facts draft created: $draftPath"
            break
        }
        if (-not (Test-Path -LiteralPath $targetPath)) { Stop-WithError "No saved $kind for $root ($targetPath)." }
        Assert-RepoMatch $targetPath ([bool]$Facts) $root $canonicalRoot
        $body = (Read-Note $targetPath).Body
        if (-not $Facts -and (Test-LegacyBody $body)) {
            Stop-WithError "Legacy note layout (no '## Active Errors'). Run /handoff-save once to migrate it, then edit."
        }
        [IO.File]::WriteAllText($draftPath, $body + "`n", $Utf8)
        "Draft created from saved ${kind}: $draftPath"
    }

    'changes' {
        if (-not (Test-Path -LiteralPath $notePath)) { Stop-WithError "No saved note for $root ($notePath)." }
        Assert-RepoMatch $notePath $false $root $canonicalRoot
        $noteInfo = Read-Note $notePath
        if (-not $git) { $git = Get-GitState $root }

        if (-not $git.IsGit) {
            "Not a git repo ($root); git diff/commit drift check is unavailable."
            "Note saved: $($noteInfo.Saved)"
            break
        }

        $since = Get-SinceSave $root $noteInfo $git

        # 0-commit repo: compare current status/files against saved header cleanly (exit 0)
        if (-not $since.Head) {
            "Base:     (no commits yet) (note saved $($noteInfo.Saved)); History: OK"
            "Commits since save: none"
            $num = Get-NumStat $root $null
            $untracked = @(Get-Untracked $root)
            $total = $num.Count + $untracked.Count
            if ($total -eq 0) { "Files in working tree: none" } else {
                "Files in working tree ($total):"
                $rows = @($num.Keys | ForEach-Object { "  - $_ ($($num[$_]))" }) + @($untracked | ForEach-Object { "  - $_ (untracked)" })
                $rows | Select-Object -First $MaxListed
                if ($rows.Count -gt $MaxListed) { "  ...and $($rows.Count - $MaxListed) more" }
            }
            if ($noteInfo.UncommittedAtSave.Count -gt 0) {
                "Uncommitted at save ($($noteInfo.UncommittedAtSave.Count)):"
                $noteInfo.UncommittedAtSave | Select-Object -First $MaxListed | ForEach-Object { "  - $_" }
            }
            if ($Preview) {
                $candidates = @(Get-PreviewSectionCandidates $noteInfo.Body $root)
                $hitTracked = @($num.Keys | Where-Object { Test-PathMentioned $_ $candidates })
                $hitUntracked = @($untracked | Where-Object { Test-PathMentioned $_ $candidates })
                '---'
                if (-not ($hitTracked + $hitUntracked)) {
                    "Preview: none of the current files are listed under '## Modified Files & Key Changes'."
                } else {
                    "Preview of changed files the note mentions (max $MaxPreviewPerFile lines/file, $MaxPreviewLines total):"
                    $shownTotal = 0
                    foreach ($f in $hitTracked) {
                        if ($shownTotal -ge $MaxPreviewLines) { break }
                        $diff = Invoke-GitLines $root @('-c', 'core.quotepath=off', 'diff', '--cached', '-U3', '--no-color', '--no-ext-diff', '--', ":(literal)$f")
                        if ($diff.Count -eq 0) {
                            $diff = Invoke-GitLines $root @('-c', 'core.quotepath=off', 'diff', '-U3', '--no-color', '--no-ext-diff', '--', ":(literal)$f")
                        }
                        $budget = [Math]::Min($MaxPreviewPerFile, $MaxPreviewLines - $shownTotal)
                        $take = [Math]::Min($budget, $diff.Count)
                        if ($take -gt 0) {
                            $diff | Select-Object -First $take
                            $shownTotal += $take
                            if ($diff.Count -gt $take) { "...truncated ($($diff.Count - $take) more lines in $f); open the file for the rest" }
                        }
                    }
                    foreach ($u in $hitUntracked) { "- $u is untracked (new file); open it to read it" }
                }
            }
            break
        }

        if ($since.Sha) {
            $base = $since.Sha
            # Aligned with `info`: check HEAD unchanged -> BranchSwitched -> Ancestor -> Descendant -> Rewritten.
            $hist = if ($since.Sha -eq $since.Head) { 'OK' }
                elseif ($since.BranchSwitched) { "BRANCH SWITCHED ($($since.SavedBranch) -> $($since.CurrentBranch): +$($since.Ahead)/-$($since.Behind))" }
                elseif ($since.Ancestor) { 'OK' }
                elseif ($since.Descendant) { "BEHIND ($($since.Behind) commit(s) behind saved commit)" }
                else { 'REWRITTEN (diff is against the saved commit, which is no longer in the branch history)' }
            "Base:     $($base.Substring(0, 12)) (note saved $($noteInfo.Saved)); History: $hist"
        } elseif (-not $since.Ref) {
            $base = $null
            "Base:     (no commits at save) (note saved $($noteInfo.Saved)); History: OK"
        } else {
            $base = $since.Head
            "Base:     HEAD - saved commit $($since.Ref) not found; showing uncommitted changes only"
        }

        $aheadLog = if (-not $base) {
            Invoke-GitLines $root @('log', '--oneline', '--no-decorate', 'HEAD')
        } elseif ($base -ne $since.Head) {
            Invoke-GitLines $root @('log', '--oneline', '--no-decorate', "$base..HEAD")
        } else { [string[]]@() }

        $behindLog = if ($base -and $base -ne $since.Head -and $since.Behind -gt 0) {
            Invoke-GitLines $root @('log', '--oneline', '--no-decorate', "HEAD..$base")
        } else { [string[]]@() }

        if ($aheadLog.Count -eq 0 -and $behindLog.Count -eq 0) {
            "Commits since save: none"
        } else {
            if ($aheadLog.Count -gt 0) {
                "Commits since save ($($aheadLog.Count)):"
                $aheadLog | Select-Object -First $MaxListed | ForEach-Object { "  - $_" }
                if ($aheadLog.Count -gt $MaxListed) { "  ...and $($aheadLog.Count - $MaxListed) more" }
            } else {
                "Commits ahead since save: none"
            }
            if ($behindLog.Count -gt 0) {
                "Commits in saved state not in HEAD ($($behindLog.Count)):"
                $behindLog | Select-Object -First $MaxListed | ForEach-Object { "  - $_" }
                if ($behindLog.Count -gt $MaxListed) { "  ...and $($behindLog.Count - $MaxListed) more" }
            }
        }

        $diffBase = if ($base) { $base } else { Get-EmptyTreeHash $root }
        $num = Get-NumStat $root $diffBase
        $untracked = @(Get-Untracked $root)
        $total = $num.Count + $untracked.Count
        if ($total -eq 0) { "Files changed since save: none" } else {
            "Files changed since save ($total):"
            $rows = @($num.Keys | ForEach-Object { "  - $_ ($($num[$_]))" }) + @($untracked | ForEach-Object { "  - $_ (untracked)" })
            $rows | Select-Object -First $MaxListed
            if ($rows.Count -gt $MaxListed) { "  ...and $($rows.Count - $MaxListed) more" }
        }

        if ($Preview) {
            $candidates = @(Get-PreviewSectionCandidates $noteInfo.Body $root)
            $hitTracked = @($num.Keys | Where-Object { Test-PathMentioned $_ $candidates })
            $hitUntracked = @($untracked | Where-Object { Test-PathMentioned $_ $candidates })
            '---'
            if (-not ($hitTracked + $hitUntracked)) {
                "Preview: none of the changed files are listed under '## Modified Files & Key Changes'."
            } else {
                "Preview of changed files the note mentions (max $MaxPreviewPerFile lines/file, $MaxPreviewLines total):"
                $shownTotal = 0
                foreach ($f in $hitTracked) {
                    if ($shownTotal -ge $MaxPreviewLines) {
                        "...total preview limit ($MaxPreviewLines lines) reached; open remaining files directly"
                        break
                    }
                    $diff = Invoke-GitLines $root @('-c', 'core.quotepath=off', 'diff', '-U3', '--no-color', '--no-ext-diff', $diffBase, '--', ":(literal)$f")
                    $budget = [Math]::Min($MaxPreviewPerFile, $MaxPreviewLines - $shownTotal)
                    $take = [Math]::Min($budget, $diff.Count)
                    if ($take -gt 0) {
                        $diff | Select-Object -First $take
                        $shownTotal += $take
                        if ($diff.Count -gt $take) { "...truncated ($($diff.Count - $take) more lines in $f); open the file for the rest" }
                    }
                }
                foreach ($u in $hitUntracked) { "- $u is untracked (new file); open it to read it" }
            }
        }
    }

    'check' {
        if (-not (Test-Path -LiteralPath $draftPath)) { Stop-WithError "Draft not found: $draftPath. Write the $kind body there first." }
        $d = Test-Draft $draftPath ([bool]$Facts) $MaxLines
        "Draft:    $draftPath ($kind)"
        "Lines:    $($d.Lines) body lines (warn above $WarnLines, limit $MaxLines)"
        $secProblems = @($d.Problems | Where-Object { $_ -notlike 'body is *' })
        "Sections: $(if ($secProblems) { $secProblems -join '; ' } else { 'OK' })"
        $blocked = @(Get-BlockedSecrets $d.Secrets)
        if ($d.Secrets.Count -eq 0) {
            "Secrets:  none found"
        } elseif ($blocked.Count -eq 0) {
            "Secrets:  $($d.Secrets.Count) allowlisted"
        } else {
            "Secrets:  POSSIBLE SECRETS ($($blocked.Count)) - ask the user to remove them or allowlist specific IDs with -AllowSecret <id>:"
            Format-Secrets $blocked
        }
        $warn = $blocked.Count -gt 0 -or $d.Lines -gt $WarnLines
        if (-not $Facts -and -not $d.Problems) {
            if ($SkipAccuracy) {
                "Accuracy: skipped (-SkipAccuracy)"
            } else {
                $prevInfo = if ($notePath -and (Test-Path -LiteralPath $notePath)) { Read-Note $notePath } else { $null }
                $acc = Get-NoteAccuracy $root $d.Body $prevInfo
                if (-not $acc.Available) {
                    "Accuracy: skipped (not a git repo)"
                } elseif ($acc.Warnings.Count -eq 0) {
                    "Accuracy: OK (file list matches $($acc.Baseline))"
                } else {
                    "Accuracy: $($acc.Warnings.Count) warning(s) - compared with $($acc.Baseline):"
                    $acc.Warnings | ForEach-Object { " - $_" }
                    $warn = $true
                }
            }
        }
        if ($d.Problems) {
            "Result:   NOT SAVABLE - $($d.Problems -join '; ')"
            exit 1
        }
        "Result:   $(if ($warn) { 'OK with warnings' } else { 'OK' })"
    }

    'save' {
        $safeFocus = Sanitize-HeaderMeta $Focus
        $safeTool = Sanitize-HeaderMeta $Tool

        if ($AutoDraft) {
            if (-not $git) { $git = Get-GitState $root }
            $modList = if ($git.Changes.Count -gt 0) {
                @($git.Changes | Select-Object -First 25 | ForEach-Object { "- ``$($_.TrimEnd())``" })
            } else { @('- None') }
            $recentCommits = if ($git.IsGit -and $git.HeadSha) {
                $cl = Invoke-GitLines $root @('log', '-5', '--oneline', '--no-decorate')
                if ($cl.Count -gt 0) { @($cl | ForEach-Object { "- Recent commit: $_" }) } else { @('- None') }
            } else { @('- None') }
            $autoBody = @(
                '## Objective & Status',
                "- Auto-captured git/worktree safety snapshot at $(Get-Date -Format 'yyyy-MM-dd HH:mm (zzz)'). Review and replace with /handoff-save.",
                '',
                '## Modified Files & Key Changes'
            ) + $modList + @(
                '',
                '## Verified Facts'
            ) + $recentCommits + @(
                '',
                '## Active Errors',
                '- None',
                '',
                '## Tried & Failed',
                '- None',
                '',
                '## Waiting on You',
                '- None',
                '',
                '## Next Steps',
                '- Run /handoff-save to replace this safety snapshot with a curated handoff note.'
            ) -join "`n"
            foreach ($h in @(Find-Secrets $autoBody)) {
                if ($h.Value) { $autoBody = $autoBody.Replace($h.Value, '***') }
            }

            $doc = Build-NoteDocument $root $git $autoBody $resolvedSlot $safeFocus $safeTool $factsFileName
            $tmp = Write-TempFile $noteAutoDraftPath $doc.Content
            try {
                if (Test-Path -LiteralPath $noteAutoDraftPath) {
                    Clear-ReadOnlyAttribute $noteAutoDraftPath
                    try {
                        [IO.File]::Replace($tmp, $noteAutoDraftPath, $null, $true)
                    } catch {
                        Move-Item -LiteralPath $tmp -Destination $noteAutoDraftPath -Force
                    }
                } else {
                    Move-Item -LiteralPath $tmp -Destination $noteAutoDraftPath -Force
                }
            } catch {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
                throw
            }
            "Auto-draft saved: $noteAutoDraftPath"
            break
        }

        if ($WithFacts) {
            if (-not (Test-Path -LiteralPath $noteDraftPath)) { Stop-WithError "Draft not found: $noteDraftPath. Write the note body there first." }
            if (-not (Test-Path -LiteralPath $factsDraftPath)) { Stop-WithError "Draft not found: $factsDraftPath. Write the facts body there first." }
            Assert-RepoMatch $notePath $false $root $canonicalRoot
            Assert-RepoMatch $factsPath $true $root $canonicalRoot

            if ($ExpectedHash) {
                $parts = @($ExpectedHash -split '[:,]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                if ($parts.Count -lt 2) {
                    Stop-WithError "save -WithFacts with -ExpectedHash requires '<noteHash>:<factsHash>' (use NONE if a file does not exist yet)."
                }
                $expNote = $parts[0]
                $expFacts = $parts[1]
                $curNote = if (Test-Path -LiteralPath $notePath) { Get-FileSha256 $notePath } else { 'NONE' }
                if (-not [string]::Equals($curNote, $expNote, [StringComparison]::OrdinalIgnoreCase)) {
                    Stop-WithError "Concurrent modification detected on note: expected hash '$expNote', current is '$curNote'. Run info and re-read before saving."
                }
                $curFacts = if (Test-Path -LiteralPath $factsPath) { Get-FileSha256 $factsPath } else { 'NONE' }
                if (-not [string]::Equals($curFacts, $expFacts, [StringComparison]::OrdinalIgnoreCase)) {
                    Stop-WithError "Concurrent modification detected on facts file: expected hash '$expFacts', current is '$curFacts'. Run info and re-read before saving."
                }
            }

            $noteWarn = if ($HasCustomWarn) { $WarnLines } else { 150 }
            $noteMax = if ($HasCustomMax) { $MaxLines } else { 250 }
            $factsWarn = 140
            $factsMax = 150

            $dn = Test-Draft $noteDraftPath $false $noteMax
            $df = Test-Draft $factsDraftPath $true $factsMax

            $allProblems = @()
            foreach ($p in $dn.Problems) { $allProblems += "[note] $p" }
            foreach ($p in $df.Problems) { $allProblems += "[facts] $p" }
            if ($allProblems.Count -gt 0) {
                $msg = "draft not saved:`n - " + ($allProblems -join "`n - ")
                $allSec = @($dn.Secrets) + @($df.Secrets)
                if ($allSec.Count -gt 0) { $msg += "`nAlso found possible secrets:`n" + ((Format-Secrets $allSec) -join "`n") }
                Stop-WithError $msg
            }

            $blockedNote = @(Get-BlockedSecrets $dn.Secrets)
            $blockedFacts = @(Get-BlockedSecrets $df.Secrets)
            $blockedAll = $blockedNote + $blockedFacts
            if ($blockedAll.Count -gt 0) {
                "POSSIBLE SECRETS (not saved):"
                Format-Secrets $blockedAll
                "Remove them from the draft and save again. To allowlist a confirmed-safe finding, pass -AllowSecret <id> (or -AllowSecrets)."
                exit 2
            }

            if (-not $git) { $git = Get-GitState $root }
            $prevNoteForAcc = if ($notePath -and (Test-Path -LiteralPath $notePath)) { Read-Note $notePath } else { $null }
            $factsDoc = Build-FactsDocument $canonicalRoot $df.Body $safeTool
            $noteDoc = Build-NoteDocument $root $git $dn.Body $resolvedSlot $safeFocus $safeTool $factsFileName

            $factsSnap = Snapshot-FileSet $factsPath
            $noteSnap = Snapshot-FileSet $notePath
            $factsTmp = $null
            $noteTmp = $null
            try {
                $factsTmp = Write-TempFile $factsPath $factsDoc.Content
                $noteTmp = Write-TempFile $notePath $noteDoc.Content
                Commit-TempWithRotation $factsTmp $factsPath
                $factsTmp = $null
                Commit-TempWithRotation $noteTmp $notePath
                $noteTmp = $null
            } catch {
                $reason = $_.Exception.Message
                $failed = @(Restore-FileSet $factsSnap) + @(Restore-FileSet $noteSnap)
                if ($factsTmp -and (Test-Path -LiteralPath $factsTmp)) { Remove-Item -LiteralPath $factsTmp -Force -ErrorAction SilentlyContinue }
                if ($noteTmp -and (Test-Path -LiteralPath $noteTmp)) { Remove-Item -LiteralPath $noteTmp -Force -ErrorAction SilentlyContinue }
                Stop-WithError (Get-RollbackMessage 'Paired save' $failed $reason)
            }

            Remove-Item -LiteralPath $factsDraftPath -Force
            Remove-Item -LiteralPath $noteDraftPath -Force
            if ($noteAutoDraftPath -and (Test-Path -LiteralPath $noteAutoDraftPath)) {
                Clear-ReadOnlyAttribute $noteAutoDraftPath
                Remove-Item -LiteralPath $noteAutoDraftPath -Force -ErrorAction SilentlyContinue
            }
            "Saved:    $factsPath ($($df.Lines) body lines, facts file)"
            "Saved:    $notePath ($($dn.Lines) body lines, note)"
            $fPrev = (Get-BackupPaths $factsPath)[0]
            $nPrev = (Get-BackupPaths $notePath)[0]
            if (Test-Path -LiteralPath $fPrev) { "Previous: $fPrev" }
            if (Test-Path -LiteralPath $nPrev) { "Previous: $nPrev" }
            if ($df.Lines -gt $factsWarn) { "WARNING:  facts body is $($df.Lines) lines (soft limit $factsWarn). Consider compacting or archiving older facts." }
            if ($dn.Lines -gt $noteWarn) { "WARNING:  note body is $($dn.Lines) lines (soft limit $noteWarn). Consider trimming it with /handoff-edit." }
            if (-not $SkipAccuracy) {
                $saveAcc = Get-NoteAccuracy $root $dn.Body $prevNoteForAcc
                if ($saveAcc.Available -and $saveAcc.Warnings.Count -gt 0) {
                    "Accuracy: $($saveAcc.Warnings.Count) warning(s) (use /handoff-edit if any file reference needs fixing):"
                    $saveAcc.Warnings | ForEach-Object { " - $_" }
                }
            }
            $totalAllowed = $dn.Secrets.Count + $df.Secrets.Count
            if ($totalAllowed -gt 0) { "Note:     saved with $totalAllowed possible secret(s) confirmed safe." }
            if (($factsDoc.HeaderRedacted + $noteDoc.HeaderRedacted) -gt 0) {
                "Note:     redacted $($factsDoc.HeaderRedacted + $noteDoc.HeaderRedacted) possible secret(s) in auto-generated header."
            }
            break
        }

        if (-not (Test-Path -LiteralPath $draftPath)) { Stop-WithError "Draft not found: $draftPath. Write the $kind body there first." }
        Assert-RepoMatch $targetPath ([bool]$Facts) $root $canonicalRoot

        if ($ExpectedHash) {
            $curHash = if (Test-Path -LiteralPath $targetPath) { Get-FileSha256 $targetPath } else { 'NONE' }
            if (-not [string]::Equals($curHash, $ExpectedHash.Trim(), [StringComparison]::OrdinalIgnoreCase)) {
                Stop-WithError "Concurrent modification detected on ${kind}: expected hash '$($ExpectedHash.Trim())', current is '$curHash'. Run info and re-read before saving."
            }
        }

        $d = Test-Draft $draftPath ([bool]$Facts) $MaxLines
        if ($d.Problems) {
            $msg = "draft not saved:`n - " + ($d.Problems -join "`n - ")
            if ($d.Secrets) { $msg += "`nAlso found possible secrets:`n" + ((Format-Secrets $d.Secrets) -join "`n") }
            Stop-WithError $msg
        }
        $blocked = @(Get-BlockedSecrets $d.Secrets)
        if ($blocked.Count -gt 0) {
            "POSSIBLE SECRETS (not saved):"
            Format-Secrets $blocked
            "Remove them from the draft and save again. To allowlist a confirmed-safe finding, pass -AllowSecret <id> (or -AllowSecrets)."
            exit 2
        }

        $prevSingleForAcc = if (-not $Facts -and $notePath -and (Test-Path -LiteralPath $notePath)) { Read-Note $notePath } else { $null }
        $doc = if ($Facts) {
            Build-FactsDocument $canonicalRoot $d.Body $safeTool
        } else {
            if (-not $git) { $git = Get-GitState $root }
            Build-NoteDocument $root $git $d.Body $resolvedSlot $safeFocus $safeTool $factsFileName
        }

        $snap = Snapshot-FileSet $targetPath
        $tmp = $null
        try {
            $tmp = Write-TempFile $targetPath $doc.Content
            Commit-TempWithRotation $tmp $targetPath
            $tmp = $null
        } catch {
            $reason = $_.Exception.Message
            $failed = @(Restore-FileSet $snap)
            if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            Stop-WithError (Get-RollbackMessage "Save of $kind" $failed $reason)
        }
        Remove-Item -LiteralPath $draftPath -Force
        if (-not $Facts -and $noteAutoDraftPath -and (Test-Path -LiteralPath $noteAutoDraftPath)) {
            Clear-ReadOnlyAttribute $noteAutoDraftPath
            Remove-Item -LiteralPath $noteAutoDraftPath -Force -ErrorAction SilentlyContinue
        }
        "Saved:    $targetPath ($($d.Lines) body lines, $kind)"
        $firstPrev = (Get-BackupPaths $targetPath)[0]
        if (Test-Path -LiteralPath $firstPrev) { "Previous: $firstPrev" }
        if ($d.Lines -gt $WarnLines) { "WARNING:  body is $($d.Lines) lines (soft limit $WarnLines). Consider trimming it with /handoff-edit." }
        if (-not $Facts -and -not $SkipAccuracy) {
            $singleAcc = Get-NoteAccuracy $root $d.Body $prevSingleForAcc
            if ($singleAcc.Available -and $singleAcc.Warnings.Count -gt 0) {
                "Accuracy: $($singleAcc.Warnings.Count) warning(s) (use /handoff-edit if any file reference needs fixing):"
                $singleAcc.Warnings | ForEach-Object { " - $_" }
            }
        }
        if ($d.Secrets.Count -gt 0) { "Note:     saved with $($d.Secrets.Count) possible secret(s) confirmed safe." }
        if ($doc.HeaderRedacted -gt 0) { "Note:     redacted $($doc.HeaderRedacted) possible secret(s) in auto-generated header." }
    }

    'view' {
        $target = if ($Note) {
            $full = [IO.Path]::GetFullPath($Note)
            $dir = [IO.Path]::GetFullPath($HandoffDir).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
            if (-not $full.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase) -or $full -notmatch '\.md$') {
                Stop-WithError "Not a handoff note: $full (notes live in $HandoffDir)."
            }
            if ($Facts -and $full -notmatch '\.facts\.md$') {
                $noteObj = if (Test-Path -LiteralPath $full) { Read-Note $full } else { $null }
                if ($noteObj -and $noteObj.FactsFile) {
                    Join-Path $HandoffDir $noteObj.FactsFile
                } else {
                    $parsedName = Split-NoteFileName (Split-Path -Leaf $full)
                    Join-Path (Split-Path -Parent $full) "$($parsedName.Base).facts.md"
                }
            } else {
                $full
            }
        } else {
            # Strictly read-only: if canonical facts doesn't exist yet on a worktree, fall back in-memory to legacy local facts.
            $resolvedTarget = $targetPath
            if ($Facts -and -not (Test-Path -LiteralPath $resolvedTarget) -and $root -and $canonicalRoot -and -not [string]::Equals($canonicalRoot, $root, [StringComparison]::OrdinalIgnoreCase)) {
                $localFacts = "$(Get-BasePath $root).facts.md"
                if (Test-Path -LiteralPath $localFacts) { $resolvedTarget = $localFacts }
            }
            Assert-RepoMatch $resolvedTarget ([bool]$Facts) $root $canonicalRoot
            $resolvedTarget
        }
        if (-not (Test-Path -LiteralPath $target)) { Stop-WithError "No saved $kind found: $target" }
        $item = Get-Item -LiteralPath $target
        "File:     $($item.FullName)"
        "Modified: $($item.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))"
        if (-not $Facts -and $target -notmatch '\.facts\.md$') {
            $linkedFacts = $null
            if (-not $Note) {
                if (Test-Path -LiteralPath $factsPath) {
                    $linkedFacts = $factsPath
                } elseif ($root -and $canonicalRoot -and -not [string]::Equals($canonicalRoot, $root, [StringComparison]::OrdinalIgnoreCase)) {
                    $localFacts = "$(Get-BasePath $root).facts.md"
                    if (Test-Path -LiteralPath $localFacts) { $linkedFacts = $localFacts }
                }
            } else {
                $ni = Read-Note $target
                $cand = if ($ni.FactsFile) {
                    Join-Path $HandoffDir $ni.FactsFile
                } else {
                    $parsedName = Split-NoteFileName (Split-Path -Leaf $target)
                    Join-Path (Split-Path -Parent $target) "$($parsedName.Base).facts.md"
                }
                if (Test-Path -LiteralPath $cand) { $linkedFacts = $cand }
            }
            if ($linkedFacts) { "Facts:    $linkedFacts" }
        }
        '---'
        [IO.File]::ReadAllText($item.FullName, $Utf8).TrimEnd()
    }

    'list' {
        if (-not (Test-Path -LiteralPath $HandoffDir)) { "No handoff notes yet ($HandoffDir)."; break }
        $allMd = @(Get-ChildItem -LiteralPath $HandoffDir -Filter '*.md' | Sort-Object LastWriteTime -Descending)
        $notes = @($allMd | Where-Object { $_.Name -notmatch '\.(?:prev(?:\.\d+)?|draft|auto-draft|facts(?:\.(?:prev(?:\.\d+)?|draft|archive))?)\.md$' })
        $factsFiles = @($allMd | Where-Object { $_.Name -match '\.facts\.md$' })
        if ($notes.Count -eq 0 -and $factsFiles.Count -eq 0) { "No handoff notes yet ($HandoffDir)."; break }

        $coveredFacts = @{}
        foreach ($n in $notes) {
            $noteInfo = Read-Note $n.FullName
            $parsedName = Split-NoteFileName $n.Name
            $here = if ($root -and $noteInfo.Root -and [string]::Equals($noteInfo.Root, $root, [StringComparison]::OrdinalIgnoreCase)) { ' <- current repo' } else { '' }
            $slotLabel = if ($noteInfo.Slot) {
                " [slot: $($noteInfo.Slot)]"
            } elseif ($parsedName.Slot) {
                " [slot: $($parsedName.Slot)]"
            } else { '' }
            $linkedFactsPath = if ($noteInfo.FactsFile) {
                Join-Path $HandoffDir $noteInfo.FactsFile
            } else {
                Join-Path $HandoffDir "$($parsedName.Base).facts.md"
            }
            $hasFacts = ''
            if (Test-Path -LiteralPath $linkedFactsPath) {
                $hasFacts = ' +facts'
                $coveredFacts[$linkedFactsPath.ToLowerInvariant()] = $true
            }
            "$($noteInfo.Saved)  $($noteInfo.Root)$slotLabel$hasFacts$here"
            "    $($n.FullName)"
        }

        foreach ($f in $factsFiles) {
            if ($coveredFacts.ContainsKey($f.FullName.ToLowerInvariant())) { continue }
            $factsInfo = Read-Note $f.FullName
            $here = if ($factsInfo.Root -and (
                ($canonicalRoot -and [string]::Equals($factsInfo.Root, $canonicalRoot, [StringComparison]::OrdinalIgnoreCase)) -or
                ($root -and [string]::Equals($factsInfo.Root, $root, [StringComparison]::OrdinalIgnoreCase))
            )) { ' <- current repo' } else { '' }
            "$($factsInfo.Saved)  $($factsInfo.Root) (facts only)$here"
            "    $($f.FullName)"
        }
    }
}

$global:LASTEXITCODE = 0
exit 0
