---
name: handoff-resume
description: "Slash command /handoff-resume [optional -Slot <name> or -Branch] (Codex: $handoff-resume): load the current project's saved handoff note and shared facts, check git drift, and present a compact context readout without asking for decisions or starting work."
disable-model-invocation: true
---

# Resume from a handoff note

Run the helper script from the project's working directory. This form works in PowerShell, cmd, and Git Bash:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command> [options]
```

`<skill folder>` is the folder that contains this `SKILL.md` (in Claude Code: `${CLAUDE_SKILL_DIR}`).

## Rules

- **Zero repo pollution:** NEVER create, edit, or suggest `agent.md`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, or any handoff file inside the user's project repository.
- **Context-only load (passive):** The handoff note is strictly a detailed, compact briefing for this session to understand project state and history. Do **NOT** modify files, do **NOT** run build/test/repro commands from the note, do **NOT** invoke interactive choice/button tools (`ask_question`, `AskUserQuestion`, `vscode_askQuestions`, `ask_user`, `request_user_input`), and do **NOT** ask the user to make decisions, confirm Step 1, or choose what to do next. Users will decide and state their own next instruction.

## Steps

1. Run `info` (pass `-Slot <name>` or `-Branch` if the user asked to resume a specific slot or branch note). Record **Note hash** and **Facts hash**.
   - **Check for unsaved drafts (`Draft exists: yes` or `Facts draft exists: yes`):** (The plain `Draft:` / `Facts draft:` path lines alone do NOT mean a draft exists.)
     - **If `Note exists: no` AND an unsaved draft exists:** report neutrally that no saved note exists yet, but an unsaved draft was found (show its path and `written` time; never run `/handoff-save` over it, and mention it can be inspected or removed via `edit -DiscardDraft`), then stop.
     - **If `Note exists: yes` AND an unsaved draft exists:** note neutrally that an unsaved draft exists (with its `written` time; if `Draft exists:` says `NEWER than saved note` or `Facts draft exists:` says `NEWER than saved facts`, include `⚠️ Note: an unsaved draft exists that is newer than the saved file`; if the user later asks to discard it, use `edit -DiscardDraft`). Do not treat an unsaved draft as the saved note or facts.
   - **Note exists: no** (and no unsaved draft exists) -> state that there is no saved note for this repo (show the path), run `list` (in case slots exist or the folder was moved/renamed), show the result, and stop.
   - **Repo match: NO or UNKNOWN** -> don't load it. State which repo the note belongs to and stop.
   - **Auto-draft exists: yes** -> if shown, note neutrally that a newer pre-compaction safety snapshot exists (path + timestamp); don't treat it as the saved note.

2. Read the file at the **Note** path, and the file at the **Facts** path if it exists. Read nothing else from the handoff folder (no `.prev*.md` backups, no `.facts.archive.md`, no other projects) unless the user asks.
   - If the user pasted a timestamped summary in this message and it conflicts with the saved note, the newer timestamp wins.

3. **Check the note against the repo**, using the `info` output:
   - **Not a git repo** (`Branch now: (not a git repo)`) -> note that this folder is not a git repo so automatic git drift checks aren't available.
   - **0 commits yet** (`(no commits yet)`) -> if **Since save: no commits yet** AND **Worktree: unchanged since save**, trust the note without reopening files; otherwise run `changes` (which safely compares current uncommitted files against the saved header) and note relevant differences.
   - **Since save: HEAD unchanged** AND **Worktree: unchanged since save** -> files on disk match the save (including uncommitted work in the header). Trust the note; don't reopen source files just to verify it. State `"Repo unchanged since the handoff."` *(Note: gitignored files such as `.env` are not fingerprinted.)*
   - **Otherwise** (commits ahead/behind, branch switch, `History: REWRITTEN`, `Worktree: changed`, or `UNKNOWN`) -> run `changes` (passing `-Slot`/`-Branch` if used). If any changed file is listed under **Modified Files & Key Changes**, run `changes -Preview`.
     - Clearly distinguish a **branch switch** (`<savedBranch> -> <currentBranch>: +A/-B`), **backward reset / behind commits**, and a same-branch **history rewrite** (rebase/amend/force-push — note that commit references in the note may be stale).
     - Summarize relevant repo differences since save; do not open source files yet unless the user asks.
   - **Note layout: LEGACY** -> internalize its inline `Don't Do` and decisions, and mention that the next `/handoff-save` will migrate them to the facts file.

4. **Present a compact, neutral context readout (and stop):**
   - **Objective & Status:** 1-2 lines (including stopping point, `Done when:` criteria, and any `Focus:`).
   - **Key Changes & Verified Context:** concise summary of `Modified Files & Key Changes`, key `Verified Facts` (preserving `[hypothesis]` or unverified-edit caveats), and any `Tried & Failed` dead ends to avoid repeating.
   - **Active Errors & Recorded Open Items:** exact `Active Errors` (`path:line` + repro command, as context) and any `Waiting on You` items listed neutrally as recorded open items (**do NOT turn them into questions asking the user to answer now**).
   - **Recorded Next Steps:** list the note's `Next Steps` as recorded reference context (not as a prompt asking permission to run them).
   - **Project Constraints & Facts:** list active `Don't Do` rules you will follow in this session, plus key `Decisions` and `Environment & Commands` from `.facts.md` (mention `/handoff-view facts` if additional entries exist).
   - **Repo Status Since Save:** state `"Repo unchanged since the handoff."` or summarize the git/worktree differences from step 3 (plus any newer draft / auto-draft notice from step 1).
   - End with a single passive line such as `"Handoff context loaded."` — **do NOT ask what to work on next, do NOT ask to proceed with Step 1, and do NOT render choice buttons.**
