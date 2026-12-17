# Shared test helpers compatible with Windows PowerShell 5.1, PowerShell 7+,
# and Pester 5.x (the suite uses BeforeAll, so Pester 3.4 is not supported).

function Get-Utf8NoBom {
    return (New-Object System.Text.UTF8Encoding($false))
}

function Get-HandoffRepoRoot {
    $here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Split-Path -Parent $here)
}

function Get-CurrentPowerShellExe {
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        return (Join-Path $PSHOME 'pwsh.exe')
    }
    return (Join-Path $PSHOME 'powershell.exe')
}

function Get-AlternatePowerShellExe {
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $cmd = Get-Command 'powershell.exe' -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
        return $null
    }
    $cmd = Get-Command 'pwsh.exe' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, (Get-Utf8NoBom))
}

function Read-Utf8Text {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.File]::ReadAllText($Path, (Get-Utf8NoBom))
}

function ConvertTo-ProcessArg {
    param([AllowEmptyString()][string]$Arg)
    if ($null -eq $Arg -or $Arg.Length -eq 0) { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    return '"' + (($Arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-Process {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{},
        [AllowNull()][string]$StdinText = $null
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (@($ArgumentList | ForEach-Object { ConvertTo-ProcessArg $_ })) -join ' '
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($null -ne $StdinText)
    $utf8 = Get-Utf8NoBom
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.CreateNoWindow = $true

    foreach ($k in $Environment.Keys) {
        if ($null -eq $Environment[$k]) {
            if ($psi.EnvironmentVariables.ContainsKey($k)) {
                $psi.EnvironmentVariables.Remove($k)
            }
        } else {
            $psi.EnvironmentVariables[$k] = [string]$Environment[$k]
        }
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        if ($null -ne $StdinText) {
            $stdinBytes = $utf8.GetBytes($StdinText)
            $proc.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()
        }
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $outTask.Result
        $stderr = $errTask.Result
        $combined = if ($stderr) {
            if ($stdout) { "$stdout`n$stderr" } else { $stderr }
        } else {
            $stdout
        }
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $stdout
            StdErr   = $stderr
            Output   = $combined
        }
    } finally {
        $proc.Dispose()
    }
}

function Invoke-PowerShellScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{},
        [AllowNull()][string]$StdinText = $null,
        [string]$PowerShellExe = (Get-CurrentPowerShellExe)
    )
    $fullArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ArgumentList
    return Invoke-Process -FilePath $PowerShellExe -ArgumentList $fullArgs -WorkingDirectory $WorkingDirectory -Environment $Environment -StdinText $StdinText
}

function Invoke-CmdRaw {
    param(
        [Parameter(Mandatory = $true)][string]$RawCommand,
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{},
        [AllowNull()][string]$StdinText = $null
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = "/c $RawCommand"
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($null -ne $StdinText)
    $utf8 = Get-Utf8NoBom
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.CreateNoWindow = $true

    foreach ($k in $Environment.Keys) {
        if ($null -eq $Environment[$k]) {
            if ($psi.EnvironmentVariables.ContainsKey($k)) {
                $psi.EnvironmentVariables.Remove($k)
            }
        } else {
            $psi.EnvironmentVariables[$k] = [string]$Environment[$k]
        }
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        $null = $proc.Start()
        if ($null -ne $StdinText) {
            $stdinBytes = $utf8.GetBytes($StdinText)
            $proc.StandardInput.BaseStream.Write($stdinBytes, 0, $stdinBytes.Length)
            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()
        }
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $outTask.Result
        $stderr = $errTask.Result
        $combined = if ($stderr) {
            if ($stdout) { "$stdout`n$stderr" } else { $stderr }
        } else {
            $stdout
        }
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $stdout
            StdErr   = $stderr
            Output   = $combined
        }
    } finally {
        $proc.Dispose()
    }
}

function New-SandboxEnv {
    param(
        [Parameter(Mandatory = $true)]$Sandbox,
        [hashtable]$ExtraEnv = @{}
    )
    $drive = Split-Path -Qualifier $Sandbox.FakeHome
    $homePath = $Sandbox.FakeHome.Substring($drive.Length)
    $envMap = @{
        HANDOFF_DIR        = $Sandbox.HandoffDir
        USERPROFILE        = $Sandbox.FakeHome
        HOME               = $Sandbox.FakeHome
        HOMEDRIVE          = $drive
        HOMEPATH           = $homePath
        APPDATA            = $Sandbox.AppData
        LOCALAPPDATA       = $Sandbox.LocalAppData
        PSModuleAnalysisCachePath = (Join-Path $Sandbox.LocalAppData 'ModuleAnalysisCache')
        GIT_CONFIG_GLOBAL  = $Sandbox.GitConfig
        GIT_CONFIG_NOSYSTEM = '1'
        GIT_AUTHOR_NAME    = 'Test User'
        GIT_AUTHOR_EMAIL   = 'test@example.com'
        GIT_COMMITTER_NAME = 'Test User'
        GIT_COMMITTER_EMAIL = 'test@example.com'
    }
    foreach ($k in $ExtraEnv.Keys) {
        $envMap[$k] = $ExtraEnv[$k]
    }
    return $envMap
}

function New-TestSandbox {
    param([string]$RepoName = 'sample-repo')
    $id = [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $root = Join-Path ([System.IO.Path]::GetTempPath()) "handoff-test-$id"
    $repoDir = Join-Path $root $RepoName
    $handoffDir = Join-Path $root 'handoffs'
    $fakeHome = Join-Path $root 'home'
    $appData = Join-Path $fakeHome 'AppData\Roaming'
    $localAppData = Join-Path $fakeHome 'AppData\Local'
    $gitConfig = Join-Path $root 'empty.gitconfig'

    foreach ($d in @($root, $repoDir, $handoffDir, $fakeHome, $appData, $localAppData)) {
        New-Item -ItemType Directory -Force -Path $d | Out-Null
    }
    Write-Utf8NoBom -Path $gitConfig -Content "[user]`n`tname = Test User`n`temail = test@example.com`n[commit]`n`tgpgsign = false`n[core]`n`tautocrlf = false`n`tquotepath = false`n"

    return [pscustomobject]@{
        Root         = $root
        RepoDir      = $repoDir
        HandoffDir   = $handoffDir
        FakeHome     = $fakeHome
        AppData      = $appData
        LocalAppData = $localAppData
        GitConfig    = $gitConfig
    }
}

function Remove-DirectorySafe {
    param([string]$Path)
    if (-not $Path) { return }
    try { $attr = [System.IO.File]::GetAttributes($Path) } catch { return }
    if ($attr -band [System.IO.FileAttributes]::ReparsePoint) {
        if ($attr -band [System.IO.FileAttributes]::Directory) {
            [System.IO.Directory]::Delete($Path)
        } else {
            [System.IO.File]::Delete($Path)
        }
        return
    }
    if ($attr -band [System.IO.FileAttributes]::Directory) {
        foreach ($child in [System.IO.Directory]::GetFileSystemEntries($Path)) {
            Remove-DirectorySafe -Path $child
        }
        try {
            [System.IO.File]::SetAttributes($Path, [System.IO.FileAttributes]::Normal)
            [System.IO.Directory]::Delete($Path, $false)
        } catch {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
    } else {
        try {
            [System.IO.File]::SetAttributes($Path, [System.IO.FileAttributes]::Normal)
            [System.IO.File]::Delete($Path)
        } catch {
            Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        }
    }
}

function Remove-TestSandbox {
    param($Sandbox)
    if ($null -eq $Sandbox -or -not $Sandbox.Root) { return }
    Remove-DirectorySafe -Path $Sandbox.Root
}

function Invoke-TestGit {
    param(
        [Parameter(Mandatory = $true)][string]$RepoDir,
        [Parameter(Mandatory = $true)][string[]]$GitArgs,
        $Sandbox = $null,
        [switch]$AllowFailure
    )
    $envMap = if ($Sandbox) { New-SandboxEnv -Sandbox $Sandbox } else { @{} }
    $res = Invoke-Process -FilePath 'git' -ArgumentList (@('-C', $RepoDir) + $GitArgs) -WorkingDirectory $RepoDir -Environment $envMap
    if (-not $AllowFailure -and $res.ExitCode -ne 0) {
        throw "git $($GitArgs -join ' ') failed (exit $($res.ExitCode)) in ${RepoDir}:`n$($res.Output)"
    }
    return $res
}

$script:SharedRunspace = $null
$script:ScriptParamCache = @{}
$script:CachedGitTemplateDir = $null

function Get-SharedHandoffRunspace {
    if ($null -eq $script:SharedRunspace -or $script:SharedRunspace.RunspaceStateInfo.State -ne 'Opened') {
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $rs.Open()
        $script:SharedRunspace = $rs
    }
    return $script:SharedRunspace
}

function Invoke-PowerShellScriptInRunspace {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [hashtable]$Environment = @{}
    )
    $resolvedScript = (Resolve-Path -LiteralPath $ScriptPath).Path
    if (-not $script:ScriptParamCache.ContainsKey($resolvedScript)) {
        $cmdInfo = Get-Command -Name $resolvedScript -CommandType ExternalScript
        $script:ScriptParamCache[$resolvedScript] = $cmdInfo.Parameters
    }
    $paramMap = $script:ScriptParamCache[$resolvedScript]

    $savedEnv = @{}
    foreach ($k in $Environment.Keys) {
        $savedEnv[$k] = [System.Environment]::GetEnvironmentVariable($k, 'Process')
    }

    $rs = Get-SharedHandoffRunspace
    $ps = [System.Management.Automation.PowerShell]::Create()
    $ps.Runspace = $rs
    try {
        foreach ($k in $Environment.Keys) {
            if ($null -eq $Environment[$k]) {
                [System.Environment]::SetEnvironmentVariable($k, $null, 'Process')
            } else {
                [System.Environment]::SetEnvironmentVariable($k, [string]$Environment[$k], 'Process')
            }
        }

        $null = $ps.AddScript('param([string]$Dir) Set-Location -LiteralPath $Dir; $global:LASTEXITCODE = 0').AddArgument($WorkingDirectory)
        $null = $ps.AddStatement().AddCommand($resolvedScript)

        $arrayParams = [ordered]@{}
        for ($i = 0; $i -lt $ArgumentList.Count; $i++) {
            $tok = $ArgumentList[$i]
            if ($null -ne $tok -and $tok -match '^-[A-Za-z][A-Za-z0-9]*$') {
                $pName = $tok.Substring(1)
                $pMeta = if ($paramMap.ContainsKey($pName)) { $paramMap[$pName] } else { $null }
                if ($null -ne $pMeta -and $pMeta.SwitchParameter) {
                    $null = $ps.AddParameter($pName)
                } elseif ($null -ne $pMeta) {
                    if ($i + 1 -lt $ArgumentList.Count) {
                        $val = $ArgumentList[$i + 1]
                        $i++
                        if ($pMeta.ParameterType -eq [string[]]) {
                            if (-not $arrayParams.Contains($pName)) {
                                $arrayParams[$pName] = New-Object System.Collections.Generic.List[string]
                            }
                            $arrayParams[$pName].Add([string]$val)
                        } elseif ($pMeta.ParameterType -eq [int]) {
                            $parsedInt = 0
                            if ([int]::TryParse([string]$val, [ref]$parsedInt)) {
                                $null = $ps.AddParameter($pName, $parsedInt)
                            } else {
                                $null = $ps.AddParameter($pName, $val)
                            }
                        } else {
                            $null = $ps.AddParameter($pName, $val)
                        }
                    } else {
                        $null = $ps.AddParameter($pName)
                    }
                } else {
                    $null = $ps.AddParameter($pName)
                }
            } else {
                $null = $ps.AddArgument($tok)
            }
        }
        foreach ($ap in $arrayParams.Keys) {
            $null = $ps.AddParameter($ap, [string[]]$arrayParams[$ap].ToArray())
        }

        $exitCode = 0
        $outLines = New-Object System.Collections.Generic.List[string]
        $errLines = New-Object System.Collections.Generic.List[string]
        try {
            foreach ($item in $ps.Invoke()) {
                if ($null -ne $item) { $outLines.Add("$item") }
            }
            $lastExit = $rs.SessionStateProxy.GetVariable('LASTEXITCODE')
            if ($null -ne $lastExit -and [int]$lastExit -ne 0) {
                $exitCode = [int]$lastExit
            } elseif ($ps.HadErrors -or $ps.Streams.Error.Count -gt 0) {
                $exitCode = 1
            }
            foreach ($er in $ps.Streams.Error) {
                $errLines.Add("$er")
            }
        } catch {
            $exitCode = 1
            $errLines.Add("$_")
        }

        $stdout = if ($outLines.Count -gt 0) { ($outLines -join "`n") + "`n" } else { '' }
        $stderr = if ($errLines.Count -gt 0) { ($errLines -join "`n") + "`n" } else { '' }
        $combined = if ($stderr) {
            if ($stdout) { "$stdout`n$stderr" } else { $stderr }
        } else {
            $stdout
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            StdOut   = $stdout
            StdErr   = $stderr
            Output   = $combined
        }
    } finally {
        $ps.Dispose()
        foreach ($k in $savedEnv.Keys) {
            [System.Environment]::SetEnvironmentVariable($k, $savedEnv[$k], 'Process')
        }
    }
}

function Get-CachedGitTemplateDir {
    param([Parameter(Mandatory = $true)]$Sandbox)
    if ($script:CachedGitTemplateDir -and (Test-Path -LiteralPath (Join-Path $script:CachedGitTemplateDir '.git\HEAD'))) {
        return $script:CachedGitTemplateDir
    }
    $tplDir = Join-Path ([System.IO.Path]::GetTempPath()) "handoff-git-tpl-$PID"
    if (Test-Path -LiteralPath $tplDir) { Remove-DirectorySafe -Path $tplDir }
    New-Item -ItemType Directory -Force -Path $tplDir | Out-Null
    $null = Invoke-TestGit -RepoDir $tplDir -GitArgs @('init') -Sandbox $Sandbox
    $null = Invoke-TestGit -RepoDir $tplDir -GitArgs @('symbolic-ref', 'HEAD', 'refs/heads/main') -Sandbox $Sandbox
    $cfgPath = Join-Path $tplDir '.git\config'
    $cfgExtra = "`n[user]`n`tname = Test User`n`temail = test@example.com`n[commit]`n`tgpgsign = false`n[core]`n`tautocrlf = false`n`tquotepath = false`n"
    [System.IO.File]::AppendAllText($cfgPath, $cfgExtra, (Get-Utf8NoBom))
    Write-Utf8NoBom -Path (Join-Path $tplDir 'README.md') -Content "# Sample`n"
    $null = Invoke-TestGit -RepoDir $tplDir -GitArgs @('add', 'README.md') -Sandbox $Sandbox
    $null = Invoke-TestGit -RepoDir $tplDir -GitArgs @('commit', '-m', 'chore: initial commit') -Sandbox $Sandbox
    $script:CachedGitTemplateDir = $tplDir
    return $tplDir
}

function Initialize-TestGitRepo {
    param(
        [Parameter(Mandatory = $true)]$Sandbox,
        [string]$RepoDir = $Sandbox.RepoDir,
        [string]$Branch = 'main',
        [switch]$NoCommit,
        [string]$RemoteUrl = ''
    )
    if (-not (Test-Path -LiteralPath $RepoDir)) {
        New-Item -ItemType Directory -Force -Path $RepoDir | Out-Null
    }
    if ($Branch -eq 'main' -and -not $NoCommit) {
        $tpl = Get-CachedGitTemplateDir -Sandbox $Sandbox
        Copy-Item -LiteralPath (Join-Path $tpl '.git') -Destination (Join-Path $RepoDir '.git') -Recurse -Force
        Copy-Item -LiteralPath (Join-Path $tpl 'README.md') -Destination (Join-Path $RepoDir 'README.md') -Force
        if ($RemoteUrl) {
            $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('remote', 'add', 'origin', $RemoteUrl) -Sandbox $Sandbox
        }
        return
    }
    $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('init') -Sandbox $Sandbox
    $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('symbolic-ref', 'HEAD', "refs/heads/$Branch") -Sandbox $Sandbox
    $cfgPath = Join-Path $RepoDir '.git\config'
    $cfgExtra = "`n[user]`n`tname = Test User`n`temail = test@example.com`n[commit]`n`tgpgsign = false`n[core]`n`tautocrlf = false`n`tquotepath = false`n"
    [System.IO.File]::AppendAllText($cfgPath, $cfgExtra, (Get-Utf8NoBom))
    if ($RemoteUrl) {
        $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('remote', 'add', 'origin', $RemoteUrl) -Sandbox $Sandbox
    }
    if (-not $NoCommit) {
        Write-Utf8NoBom -Path (Join-Path $RepoDir 'README.md') -Content "# Sample`n"
        $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('add', 'README.md') -Sandbox $Sandbox
        $null = Invoke-TestGit -RepoDir $RepoDir -GitArgs @('commit', '-m', 'chore: initial commit') -Sandbox $Sandbox
    }
}

function Invoke-Handoff {
    param(
        [Parameter(Mandatory = $true)]$Sandbox,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkingDirectory = $Sandbox.RepoDir,
        [string]$ScriptPath = (Join-Path (Get-HandoffRepoRoot) 'skills\handoff-save\scripts\handoff.ps1'),
        [hashtable]$ExtraEnv = @{},
        [string]$PowerShellExe = (Get-CurrentPowerShellExe),
        [switch]$Subprocess
    )
    $envMap = New-SandboxEnv -Sandbox $Sandbox -ExtraEnv $ExtraEnv
    if ($Subprocess -or ($PSBoundParameters.ContainsKey('PowerShellExe') -and -not [string]::Equals($PowerShellExe, (Get-CurrentPowerShellExe), [System.StringComparison]::OrdinalIgnoreCase))) {
        return Invoke-PowerShellScript -ScriptPath $ScriptPath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -Environment $envMap -PowerShellExe $PowerShellExe
    }
    return Invoke-PowerShellScriptInRunspace -ScriptPath $ScriptPath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -Environment $envMap
}

function Get-InfoField {
    param(
        [Parameter(Mandatory = $true)][string]$Output,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $pattern = '(?m)^' + [regex]::Escape($Label) + ':\s*(.+?)\r?$'
    $m = [regex]::Match($Output, $pattern)
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return $null
}

function Get-V2NoteBaseName {
    param([Parameter(Mandatory = $true)][string]$RootPath)
    $full = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/')
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash((Get-Utf8NoBom).GetBytes($full.ToLowerInvariant()))
    } finally {
        $sha.Dispose()
    }
    $hash = -join ($bytes[0..3] | ForEach-Object { $_.ToString('x2') })
    $name = (Split-Path $full -Leaf) -replace '[^\w.-]', '_'
    return "$name-$hash"
}

function New-ValidNoteDraft {
    param(
        [string]$Objective = '- Goal: implement feature X (status: partial)',
        [string]$Modified = '- `README.md:1` - initial sample file',
        [string]$Verified = '- Baseline tests pass locally',
        [string]$ActiveErrors = '- None',
        [string]$TriedAndFailed = '- None',
        [string]$WaitingOnYou = '- None',
        [string]$NextSteps = '1. Finish remaining task'
    )
    return @(
        '## Objective & Status'
        $Objective
        ''
        '## Modified Files & Key Changes'
        $Modified
        ''
        '## Verified Facts'
        $Verified
        ''
        '## Active Errors'
        $ActiveErrors
        ''
        '## Tried & Failed'
        $TriedAndFailed
        ''
        '## Waiting on You'
        $WaitingOnYou
        ''
        '## Next Steps'
        $NextSteps
        ''
    ) -join "`n"
}

function New-ValidFactsDraft {
    param(
        [string]$Decisions = '- Use UTF-8 without BOM (Why: PS 5.1/7 parity, 2026-12-04)',
        [string]$DontDo = '- Never commit handoff files into target repos',
        [string]$Environment = '- Test: `Invoke-Pester -Path ./tests`'
    )
    return @(
        '## Decisions'
        $Decisions
        ''
        "## Don't Do"
        $DontDo
        ''
        '## Environment & Commands'
        $Environment
        ''
    ) -join "`n"
}

function Get-RepoSnapshot {
    param([Parameter(Mandatory = $true)][string]$Dir)
    return @(Get-ChildItem -LiteralPath $Dir -Force -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '(\\|/)\.git(\\|/|$)' } |
        ForEach-Object {
            $rel = $_.FullName.Substring($Dir.Length).TrimStart('\', '/')
            if ($_.PSIsContainer) { "D:$rel" } else { "F:$rel|$($_.Length)" }
        } | Sort-Object)
}

# --- Pester 3 & Pester 5 compatible assertion helpers ---

function Assert-True {
    param([bool]$Condition, [string]$Message = 'Expected condition to be true.')
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-False {
    param([bool]$Condition, [string]$Message = 'Expected condition to be false.')
    if ($Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message = '')
    if ($Actual -ne $Expected) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected '$Expected', got '$Actual'."
    }
}

function Assert-NotEqual {
    param($Actual, $NotExpected, [string]$Message = '')
    if ($Actual -eq $NotExpected) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected value not equal to '$NotExpected'."
    }
}

function Assert-Match {
    param([AllowNull()][string]$Text, [Parameter(Mandatory = $true)][string]$Pattern, [string]$Message = '')
    if ($null -eq $Text -or $Text -notmatch $Pattern) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Text did not match regex '$Pattern'.`nActual text:`n$Text"
    }
}

function Assert-NotMatch {
    param([AllowNull()][string]$Text, [Parameter(Mandatory = $true)][string]$Pattern, [string]$Message = '')
    if ($null -ne $Text -and $Text -match $Pattern) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Text unexpectedly matched regex '$Pattern'.`nActual text:`n$Text"
    }
}

function Assert-Contains {
    param([AllowNull()][string]$Text, [Parameter(Mandatory = $true)][string]$Substring, [string]$Message = '')
    if ($null -eq $Text -or $Text.IndexOf($Substring, [System.StringComparison]::Ordinal) -lt 0) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected text to contain '$Substring'.`nActual text:`n$Text"
    }
}

function Assert-NotContains {
    param([AllowNull()][string]$Text, [Parameter(Mandatory = $true)][string]$Substring, [string]$Message = '')
    if ($null -ne $Text -and $Text.IndexOf($Substring, [System.StringComparison]::Ordinal) -ge 0) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected text NOT to contain '$Substring'.`nActual text:`n$Text"
    }
}

function Assert-FileExists {
    param([Parameter(Mandatory = $true)][string]$Path, [string]$Message = '')
    if (-not (Test-Path -LiteralPath $Path)) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected path to exist: $Path"
    }
}

function Assert-FileNotExists {
    param([Parameter(Mandatory = $true)][string]$Path, [string]$Message = '')
    if (Test-Path -LiteralPath $Path) {
        $prefix = if ($Message) { "$Message — " } else { '' }
        throw "Assertion failed: ${prefix}Expected path NOT to exist: $Path"
    }
}
