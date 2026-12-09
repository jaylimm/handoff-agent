# handoff-agent

Per-project session handoff notes for **VS Code Copilot**, **VS Code Insiders**, **Copilot CLI**, **Antigravity**, **Claude Code**, and **Codex**: save where you stopped with 1-click confirmation, read it back, and continue in a new chat without re-explaining.

- **Zero repo pollution.** Notes, facts, drafts, archives, and backups stay strictly outside your project repository (never committed, and `handoff-agent` never creates `agent.md`, `AGENTS.md`, `CLAUDE.md`, or any file inside your repos).
- **1-click Save / Confirm buttons.** Drafts and `+ added / - removed` facts diffs are shown in chat with clickable confirmation buttons (`Save`, `Save note only`, `Cancel`) — no typing `"save"`, and clicking `Cancel` cleans up temporary drafts automatically.
- **Worktree-shared lasting facts.** Decisions, `Don't Do` rules, and build/test commands live in a `.facts.md` file keyed by git common dir so `git worktree` checkouts share the same project knowledge.
- **Optional slots for parallel tasks.** One default note per checkout, plus opt-in `-Slot <name>` or `-Branch` notes when juggling parallel branches or chats.
- **Repo-checked & secret-scanned.** Resume verifies repo match, distinguishes branch switches/resets/rewrites, detects worktree drift, strips credentials from remote URLs, and blocks suspected secrets with per-finding allowlist IDs.
- **Accuracy check before saving.** `check` compares the note's "Modified Files" list with git and warns about changed files the note forgets, files it claims changed that didn't, and paths that don't exist. Tag read-only reference files `[read]`. Warnings never block a save.

## Project Structure

```
handoff-agent/
├── install.ps1                          # installs standalone skills, agents, Antigravity plugin & optional hooks
├── plugin.json                          # Agent Plugins manifest (VS Code)
├── .antigravity-plugin/plugin.json      # Antigravity plugin manifest
├── .claude-plugin/plugin.json           # Claude Code plugin manifest
├── hooks.json                           # Antigravity SessionStart hook config (disabled by default)
├── scripts/
│   └── handoff-hook.ps1                 # optional hook handler (Antigravity SessionStart, Claude PreCompact)
├── com.github.copilot/agents/
│   └── handoff.agent.md                 # @Handoff chat agent (VS Code, with Continue in Agent button)
├── agents/
│   └── handoff.md                       # Handoff agent (Antigravity)
├── skills/
│   ├── handoff-save/
│   │   ├── SKILL.md                     # /handoff-save [optional focus]
│   │   └── scripts/handoff.ps1          # core 7-command helper script
│   ├── handoff-edit/
│   │   ├── SKILL.md                     # /handoff-edit <change>
│   │   └── scripts/handoff.ps1          # standalone synced copy
│   ├── handoff-view/
│   │   ├── SKILL.md                     # /handoff-view [facts]
│   │   └── scripts/handoff.ps1          # standalone synced copy
│   └── handoff-resume/
│       ├── SKILL.md                     # /handoff-resume
│       └── scripts/handoff.ps1          # standalone synced copy
├── tests/                               # automated PS 5.1 + PS 7 test suite
└── .github/workflows/ci.yml             # Windows CI (PS 5.1 & PS 7)
```

## Prerequisites

- At least one of: VS Code / VS Code Insiders with GitHub Copilot Chat, GitHub Copilot CLI, Antigravity, Claude Code, Codex
- Windows PowerShell 5.1 or PowerShell 7 (Windows only; zero external dependencies)
- `git` (to clone the repo; enables worktree-shared facts and repo/branch drift checks; non-git folders also work cleanly)

## Install & Download

**Runtime requirements:** Windows PowerShell 5.1 or PowerShell 7 and `git` (no other dependencies).

### Easy Install (paste into your AI tool)

Want your AI tool to set it up for you? Copy this prompt and paste it into a chat in VS Code Copilot, Copilot CLI, Antigravity, Claude Code, or Codex:

```text
Install https://github.com/jaylimm/handoff-agent on this Windows PC: clone it to %USERPROFILE%\handoff-agent (or git pull if it already exists), run powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 from that folder, then run powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Doctor and tell me which tools it installed for and any warnings.
```

> [!TIP]
> After it finishes, **fully quit and reopen** each tool (check the system tray, not just the window close button), then start a new chat and type `/handoff` to see the four commands.

### One-command install (PowerShell)

```powershell
git clone https://github.com/jaylimm/handoff-agent "$HOME\handoff-agent"; powershell -ExecutionPolicy Bypass -File "$HOME\handoff-agent\install.ps1"
```

- **Update:** `git -C "$HOME\handoff-agent" pull; powershell -ExecutionPolicy Bypass -File "$HOME\handoff-agent\install.ps1"`
- **Health check:** `powershell -ExecutionPolicy Bypass -File "$HOME\handoff-agent\install.ps1" -Doctor`
- **Hooks (optional):** add `-WithHooks` to the install command. See [Environment Setup](#environment-setup) for every flag.

**Environment override:** `HANDOFF_DIR` (default `%USERPROFILE%\.copilot\handoffs`) moves where notes and facts are stored. `HANDOFF_HOOKS=0` turns hooks off without uninstalling.

## Environment Setup

The step-by-step manual install. Do this once per PC, in a normal PowerShell window (not inside an editor).

1. **Open each tool at least once**, so its settings folder exists. The installer skips tools it can't find (unless explicitly selected via `-Tools`).
2. **Clone the repo** anywhere; it doesn't need to be an editor project:
   ```powershell
   git clone https://github.com/jaylimm/handoff-agent "$HOME\handoff-agent"
   cd "$HOME\handoff-agent"
   ```
3. **Run the installer** (preview first with `-WhatIf` if you like):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```
   Optional installer flags:
   - `-WhatIf` — preview every change without writing or deleting anything.
   - `-Tools Antigravity, 'Claude Code'` — target specific tools only (accepts aliases like `agy`, `claude`, `vscode`, `vscode-insiders`, `copilot`, `codex`).
   - `-WithHooks` — opt in to lifecycle hooks (Antigravity 0-token `SessionStart` UI reminder; Claude Code `PreCompact` safety `.auto-draft.md` snapshot). Once enabled, later updates keep them on automatically. Disable at runtime any time with `HANDOFF_HOOKS=0`.
   - `-WithoutHooks` — disable previously enabled hooks (sets Antigravity `hooks.json` `enabled: false` and unwires Claude `settings.json` hooks) while keeping skills and agents installed. Cannot be combined with `-WithHooks`.
   - `-Doctor` — read-only health check for PowerShell, git, `HANDOFF_DIR` writability, detected tools, installed copies, hook freshness, in-repo script parity, and stale/duplicate files.
   - `-Uninstall` — remove installed skills, agents, plugin bundle, and wired hooks (saved notes and facts are always kept; with `-Tools`, shared `%USERPROFILE%\.agents\skills` are preserved if another installed tool still needs them).
4. **Fully restart each tool.**
5. **Open a project** (Antigravity: pick it from the **No Project** menu) and start a new chat.
6. **Check it works:** type `/handoff` (Codex: `$handoff`). You should see `handoff-save`, `handoff-edit`, `handoff-view`, and `handoff-resume`, each **once**.

**Update:** run `git pull`, then re-run `.\install.ps1` (previously enabled hooks stay on automatically; pass `-WithHooks` to enable them or `-WithoutHooks` to disable them).

All tools share one external notes folder, so a note saved in one tool can be resumed in another:

| What | Where | Used by |
|---|---|---|
| Skills | `%USERPROFILE%\.agents\skills\handoff-*` | VS Code, VS Code Insiders, Copilot CLI, Codex |
| Skills (+ optional hooks) | `%USERPROFILE%\.claude\skills\handoff-*` (`~/.claude/settings.json`) | Claude Code |
| Plugin bundle (skills, agent, optional hook) | `%USERPROFILE%\.gemini\config\plugins\handoff-agent\` | Antigravity |
| Agent (`@Handoff`) | `%APPDATA%\Code\User\prompts\handoff.agent.md` | VS Code |
| Agent (`@Handoff`) | `%APPDATA%\Code - Insiders\User\prompts\handoff.agent.md` | VS Code Insiders |
| Notes & Facts | `%USERPROFILE%\.copilot\handoffs\` (override with `HANDOFF_DIR`) | All tools |

The installer automatically cleans up legacy v0.1 copies in `%USERPROFILE%\.copilot\skills\handoff-*` and legacy v0.2 loose Antigravity files in `%USERPROFILE%\.gemini\config\skills\handoff-*` and `%USERPROFILE%\.gemini\config\agents\handoff.md` so commands never appear twice.

**Plugin install alternative:** In VS Code, use Command Palette -> **Chat: Install Plugin from Source** -> `https://github.com/jaylimm/handoff-agent` -> **User** (`.claude-plugin/plugin.json` is also included for Claude Code plugin loaders). Use either direct plugin installation or `install.ps1` for a given tool, not both, or commands may appear twice.

## Command Reference

All four skills use `disable-model-invocation: true`, so they are triggered explicitly as slash commands (`/handoff-*`, or `$handoff-*` in Codex) rather than auto-firing unexpectedly mid-chat. For plain-language requests (plus listing or deleting notes), use `@Handoff` in VS Code or Antigravity.

| Command | What it does |
|---|---|
| `/handoff-save [focus]` | Drafts a fresh session note (optionally focused on a next goal, or scoped to `-Slot <name>` / `-Branch`) plus proposed project facts updates, ends the preview with `⚠️ DRAFT NOT SAVED YET`, displays clickable **Save / Save note only / Edit draft / Cancel** buttons (or clear reply fallback if buttons don't render), cleans up drafts via `edit -DiscardDraft` on Cancel, and saves atomically. |
| `/handoff-edit <change>` | Changes only what you ask in the note or facts (passing `-SkipAccuracy` for targeted edits, or restoring the prior backup via `edit -Prev`), shows the diff with `⚠️ EDIT NOT SAVED YET` and clickable **Save / Edit draft / Cancel** buttons. |
| `/handoff-view [facts]` | Shows this project's saved note (or shared facts file, or a slot/branch note) verbatim, read-only. |
| `/handoff-resume` | Reads the note and shared facts, checks for unconfirmed drafts (including a first-time draft before any saved note exists), checks git/worktree drift (handling non-git/0-commit repos cleanly), summarizes, and offers clickable **Continue with Step 1 / Run verification check first / Review the unsaved draft first / Let me adjust priorities** buttons. |
| `@Handoff <request>` | Plain-language agent for all of the above, plus listing notes across all projects and deleting a note (with cleanup of `.prev*`/`.draft.md`/`.auto-draft.md`) after confirmation. VS Code (includes a static **Continue in Agent** button for continuing after resume) and Antigravity only. |

**Per tool:** VS Code, VS Code Insiders, Copilot CLI, Antigravity, and Claude Code use `/handoff-save`, etc. Codex uses `$handoff-save` (or `/skills`).

Each installed skill contains its own standalone copy of `scripts\handoff.ps1` (invoked as `powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command>`), keeping the helper lean at 7 commands (`info`, `check`, `edit`, `save`, `changes`, `list`, `view`). For detailed CLI options (`-Slot`, `-Branch`, `-WithFacts`, `-Prev`, `-DiscardDraft`, `-SkipAccuracy`, `-AutoDraft`, `-AllowSecret`, `-ExpectedHash`, `-Focus`, `-Tool`), run `Get-Help .\skills\handoff-save\scripts\handoff.ps1 -Detailed`.

## Note & Facts Format

Each checkout's default note is `<folder>-<hash>.md` in `<HANDOFF_DIR>` (named/branch slots use `<folder>-<hash>--<slot>.md`). Rolling backups keep up to 3 prior versions (`.prev.1.md`, `.prev.2.md`, `.prev.3.md`; a v0.2.0 `.prev.md` is renamed to `.prev.1.md` automatically).

**Note** (`<folder>-<hash>.md`): this session's state, rebuilt on every save. The script writes the auto-header (repo root, branch, full commit SHA, credential-redacted remote URL, optional `Focus`/`Tool`, uncommitted files with `+added/-removed` counts, timestamp, and worktree SHA-256 fingerprint). On resume, `info` detects commits ahead/behind, branch switches, history rewrites, and worktree drift; if nothing changed, resume trusts the note without re-reading source files. Aim for under 150 lines (hard limit 250):

```markdown
## Objective & Status               <- goal, status, where work stopped, "Done when:" criteria
## Modified Files & Key Changes     <- path:line refs + optional [read] key reference files
## Verified Facts                   <- proven observations (+ [hypothesis] prefix for unverified leads)
## Active Errors                    <- exact verbatim message, path:line, repro command
## Tried & Failed                   <- dead ends and why
## Waiting on You                   <- decisions/answers only the user can give
## Next Steps                       <- numbered; step 1 is the immediate next action
```

**Facts** (`<canonical-folder>-<hash>.facts.md`): lasting project knowledge shared across `git worktree` checkouts and surviving every save. Aim for under 140 lines (hard limit 150; `/handoff-save` proposes compacting or archiving older entries to `.facts.archive.md` outside the repo once facts grow past 140 lines):

```markdown
## Decisions                        <- each with "Why:" and YYYY-MM-DD date
## Don't Do                         <- "(temporary)" rules are proposed for removal once met
## Environment & Commands           <- build / test / run
```

## Troubleshooting

| Problem | Fix |
|---|---|
| Slash commands don't appear or appear twice | Run `.\install.ps1 -Doctor` to check installed paths, stale copies, and legacy duplicates. Fully restart the tool and start a new chat. VS Code plugin: check `chat.plugins.enabled` (don't combine the VS Code plugin with `install.ps1`). |
| Script fails with "running scripts is disabled" | Skills pass `-ExecutionPolicy Bypass`; if blocked by a machine GPO, ask IT or try `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`. |
| Antigravity, Codex, or Claude Code asks permission to save | Saving writes outside the project to `%USERPROFILE%\.copilot\handoffs`. Approve the command, or set `HANDOFF_DIR` to an allowed folder. |
| Want to disable optional hooks without uninstalling | Set environment variable `HANDOFF_HOOKS=0` (hooks immediately return `{}` with zero overhead). |
| "No saved note found" | Run `/handoff-save` first, or run `list` (or ask `@Handoff` to list notes) if using a slot or moved folder. |
| "Repo match: NO" | The note belongs to another folder; open that folder or save a new note here. |
| "POSSIBLE SECRETS (not saved)" | Each finding prints a masked `[id=xxxxxx]`. Remove the secret (recommended), or confirm specific safe IDs so the agent saves with `-AllowSecret <id>`. |
| Hash mismatch on save | Another chat saved while your draft was open. Re-run `info`, merge any concurrent changes, and confirm again. |

## Development & Testing

Run the automated test suite locally in Windows PowerShell 5.1 and/or PowerShell 7 (all tests run in isolated `$env:TEMP` sandboxes and never touch your real `%USERPROFILE%\.copilot\handoffs`):

```powershell
# Requires Pester 5 (one-time: Install-Module Pester -MinimumVersion 5.5.0 -MaximumVersion 5.99.99 -Scope CurrentUser -SkipPublisherCheck)
powershell -NoProfile -Command "Import-Module Pester -MinimumVersion 5.5.0 -MaximumVersion 5.99.99; Invoke-Pester -Path .\tests"
pwsh -NoProfile -Command "Import-Module Pester -MinimumVersion 5.5.0 -MaximumVersion 5.99.99; Invoke-Pester -Path .\tests"
```

Lint with the same rules CI uses: `Invoke-ScriptAnalyzer -Path . -Recurse -Settings .\PSScriptAnalyzerSettings.psd1`.
