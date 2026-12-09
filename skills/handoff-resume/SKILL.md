---
name: handoff-resume
description: "Slash command /handoff-resume [optional -Slot <name> or -Branch] (Codex: $handoff-resume): read the current project's saved handoff note and shared facts, check git drift, summarize, and ask via clickable buttons before continuing."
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
- Don't start modifying code until the user confirms via the buttons or reply.

## Steps

1. Run `info` (pass `-Slot <name>` or `-Branch` if the user asked to resume a specific slot or branch note). Record **Note hash** and **Facts hash**.
   - **Check for unsaved drafts first (`Draft exists: yes` or `Facts draft exists: yes`)** — *before* stopping on `Note exists: no`! (The plain `Draft:` / `Facts draft:` path lines alone do NOT mean a draft exists.)
     - **If `Note exists: no` AND an unsaved draft exists:** warn prominently: `⚠️ No saved handoff note exists yet, but an unsaved draft from an earlier /handoff-save was found (written <time>).` Immediately offer clickable buttons (see step 5 tool list):
       1. `Review & save the unsaved draft (Recommended)` -> read and display `.draft.md` (and `.facts.draft.md` if present) verbatim (do **NOT** run `/handoff-save`, which would overwrite it from this empty chat!), run `check` (and `check -Facts` if present), then show 1-click buttons to `Save this draft` (`save` / `save -WithFacts` passing `-ExpectedHash`) or `Discard draft` (`edit -DiscardDraft`, plus `-WithFacts` if both drafts exist or `-Facts` for facts-only).
       2. `Discard unsaved draft` -> run `edit -DiscardDraft` (add `-WithFacts` if both exist, or `-Facts` for facts-only), confirm removal, and stop.
       3. `Start fresh (ignore draft)` -> run `list` and ask what to work on.
     - **If `Note exists: yes` AND an unsaved draft exists:** mention the unsaved draft (with its `written` time); do not treat it as the saved note or facts. If **either** `Draft exists:` says `NEWER than saved note` **or** `Facts draft exists:` says `NEWER than saved facts`, warn prominently: `⚠️ The last /handoff-save (or /handoff-edit) was never confirmed — the saved file is older than that draft.`
   - **Note exists: no** (and no unsaved draft exists) -> tell the user there is no saved note for this repo (show the path). Run `list` (in case slots exist or the folder was moved/renamed), show the result, ask what to work on, and stop.
   - **Repo match: NO or UNKNOWN** -> don't load it. Tell the user which repo the note belongs to and stop.
   - **Auto-draft exists: yes** -> if shown, mention there is a newer pre-compaction safety snapshot (path + timestamp) in case the user wants to inspect unsaved context from it; don't silently treat it as the approved note.

2. Read the file at the **Note** path, and the file at the **Facts** path if it exists. Read nothing else from the handoff folder (no `.prev*.md` backups, no `.facts.archive.md`, no other projects) unless the user asks.
   - If the user pasted a timestamped summary in this message and it conflicts with the saved note, the newer timestamp wins.

3. **Check the note against the repo**, using the `info` output:
   - **Not a git repo** (`Branch now: (not a git repo)`) -> state that this folder is not a git repo so automatic git drift checks aren't available, and proceed cleanly from the note (if needed, `changes` exits 0 safely without crashing).
   - **0 commits yet** (`(no commits yet)`) -> if **Since save: no commits yet** AND **Worktree: unchanged since save**, trust the note without reopening files; otherwise run `changes` (which safely compares current uncommitted files against the saved header) and report only differences relevant to step 1.
   - **Since save: HEAD unchanged** AND **Worktree: unchanged since save** -> files on disk match the save (including uncommitted work in the header). Trust the note; don't reopen source files just to verify it. Say `"Repo unchanged since the handoff."` *(Note: gitignored files such as `.env` are not fingerprinted.)*
   - **Otherwise** (commits ahead/behind, branch switch, `History: REWRITTEN`, `Worktree: changed`, or `UNKNOWN`) -> run `changes` (passing `-Slot`/`-Branch` if used). If any changed file is listed under **Modified Files & Key Changes**, run `changes -Preview`.
     - Clearly distinguish a **branch switch** (`<savedBranch> -> <currentBranch>: +A/-B`), **backward reset / behind commits**, and a same-branch **history rewrite** (rebase/amend/force-push — warn that commit references in the note may be stale).
     - Report only differences that matter for step 1. Open a source file only if step 1 needs it.
   - **Note layout: LEGACY** -> follow its inline `Don't Do` and decisions, and mention the next `/handoff-save` migrates them to the facts file.

4. **Reply briefly:**
   - **Objective & Status** in 1-2 lines (include `Done when:` criteria and any `Focus:` if present).
   - **Waiting on You** items first, as questions.
   - **Active Errors**, with the exact message, `path:line`, and repro command.
   - The **immediate next step** (step 1).
   - **Every `Don't Do` rule** from the facts file (and legacy note) as the rules you'll follow.
   - Only the **Decisions** and **Environment & Commands** from the facts file that matter for step 1 (mention if more exist in `/handoff-view facts`).
   - Any repo differences from step 3 or newer **Auto-draft** notice from step 1.

5. **Ask to continue via clickable 1-click buttons:**
   - Immediately invoke your host's interactive choice/button tool, using the first one that exists in your tool list (`ask_question` in Antigravity, `AskUserQuestion` in Claude Code, `vscode_askQuestions` [enable freeform input when supported] or `ask_user` in VS Code Copilot, `request_user_input` in Codex, `ask_user` in Copilot CLI; search for it first if tools are deferred; fall back to a plain-text prompt only if none exists):
     1. `Continue with Step 1 (Recommended)`
     2. `Run verification check first` *(include this option when an Active Error repro command or fast test/build command is available in the note or facts)*
     3. `Review the unsaved draft first` *(include only when a note draft or facts draft is NEWER than its saved file. On pick, read and display `.draft.md` / `.facts.draft.md` verbatim — **NEVER** run `/handoff-save`, which would overwrite them from this empty chat! Run `check` [and `check -Facts` if present], then show 1-click buttons: `Save this draft (Recommended)` -> `save` / `save -WithFacts` passing `-ExpectedHash`, `Discard draft` -> `edit -DiscardDraft` [add `-WithFacts` if both exist, or `-Facts` for facts-only], or `Keep saved note as-is`.)*
     4. `Let me adjust priorities`
   - Wait for the user's selection before changing any code.
