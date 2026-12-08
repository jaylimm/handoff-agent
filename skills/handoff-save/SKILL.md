---
name: handoff-save
description: "Slash command /handoff-save [optional focus] (Codex: $handoff-save): draft a fresh handoff note for the current project plus proposed project facts updates, show clickable Save/Cancel buttons, then save outside the repo. Use /handoff-edit to change only part of an existing note or facts."
disable-model-invocation: true
---

# Save a handoff note

Each project has two files stored strictly outside the repo, resolved from the current folder by the helper script:

- **Note**: this session's state (rebuilt on every save; optional `-Slot <name>` or `-Branch` for parallel tasks).
- **Facts**: lasting project knowledge (`Decisions`, `Don't Do`, `Environment & Commands`), shared across the repo and its git worktrees, surviving every save and changed only with the user's approval.

Run the helper script from the project's working directory. This form works in PowerShell, cmd, and Git Bash:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command> [options]
```

`<skill folder>` is the folder that contains this `SKILL.md` (in Claude Code: `${CLAUDE_SKILL_DIR}`).
Commands: `info`, `check`, `edit`, `save`, `changes`, `list`, `view`.
Key options: `-Facts`, `-WithFacts`, `-Slot <name>`, `-Branch`, `-Focus "<text>"`, `-Tool "<name>"`, `-ExpectedHash <sha256>`, `-AllowSecret <id>` (repeat per confirmed ID; `-AllowSecrets` overrides all).
Exit codes: `0` OK, `1` error / not savable, `2` possible secrets (not saved).

## Rules

- **Zero repo pollution:** NEVER create, edit, or suggest `agent.md`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, or any handoff file inside the user's project repository. All notes, facts, drafts, archives, and backups stay strictly outside the repo in `$env:HANDOFF_DIR` (default `%USERPROFILE%\.copilot\handoffs\`).
- **Never write the note or facts file directly.** Only write to the **Draft** / **Facts draft** paths returned by `info`, then run `save` (or `save -WithFacts` / `save -Facts`). The script adds the auto-generated header, rotates `.prev.1.md`..`.prev.3.md` backups, and atomically replaces the file.
- **Never put passwords, tokens, keys, or connection strings** in either file.
- Bullets, no prose, no filler. Be specific: names, numbers, `path:line`, exact commands. The next session must continue without the user re-explaining anything.
- Note body: aim for under 150 lines (refused above 250). Facts body: aim for under 140 lines (refused above 150).
- Keep exact `##` headings, no duplicate headers, no empty sections (write `- None`), and no cross-file headers (`Decisions`, `Don't Do`, and `Environment & Commands` belong ONLY in the facts file).

## Steps

1. **Check inputs & run `info`.**
   - If the user only wants to add, remove, or fix a small part of the existing note or facts, stop and point them to `/handoff-edit`.
   - Note any optional focus text after `/handoff-save` (e.g. `/handoff-save finish OAuth refresh` -> `-Focus`), any requested `-Slot <name>` or `-Branch`, and your current tool name (`-Tool`, e.g. `Antigravity`, `Claude Code`, `VS Code Copilot`, `Copilot CLI`, `Codex`).
   - Run `info` (passing `-Slot <name>` or `-Branch` if requested). Record **Note**, **Draft**, **Note hash**, **Note layout**, **Facts**, **Facts draft**, **Facts hash**, and whether **Auto-draft exists: yes** is shown.
   - If **Repo match: NO** -> stop and tell the user which repo the note belongs to; do not overwrite.

2. **Write the note draft** to the **Draft** path.
   - Build it from this conversation. If a focus was given, tailor files, context, and next steps toward that focus and trim unrelated detours.
   - If a saved note already exists (or a newer auto-draft exists), read it first; carry forward only what is still true and drop anything finished, reversed, or replaced. Never copy wholesale.
   - Use **exactly** these 7 sections (write `- None` if empty):

     ```markdown
     ## Objective & Status
     ## Modified Files & Key Changes
     ## Verified Facts
     ## Active Errors
     ## Tried & Failed
     ## Waiting on You
     ## Next Steps
     ```

   - **Objective & Status:** goal, status (`done` / `partial` / `blocked`), exactly where work stopped (including half-finished uncommitted changes), and a `Done when:` bullet for acceptance/verification criteria not yet met (plus any task-only non-goals).
   - **Modified Files & Key Changes:** `path:line` refs with what changed and why. Add a snippet (<=10 lines) only for changing signatures or code tied to an Active Error. Add up to 3-5 `[read]` key reference files (read-only files essential to the mental map) when helpful.
   - **Verified Facts:** what this session proved and how (command/output observed). Prefix any unverified lead or debugging theory with `[hypothesis]` so it is never mistaken for a verified fact.
   - **Active Errors:** each unresolved error with the **exact message copied verbatim**, `path:line`, and exact command that reproduces it.
   - **Tried & Failed:** approaches that failed and why, so the next session never repeats them.
   - **Waiting on You:** decisions or answers only the user can give.
   - **Next Steps:** numbered; step 1 is the immediate next action, with exact commands.
   - Don't add a `#` title or repo/branch/git header lines; the script generates them.
   - **Note layout: LEGACY** -> put still-true verified facts in `Verified Facts`, and propose its inline decisions and `Don't Do` rules as facts additions in step 3.

3. **Propose facts changes** (shared across the repo and its git worktrees).
   - If **Facts** shows an existing file, read it.
   - **Add:** decisions made in this session (with `Why:` and `YYYY-MM-DD` date), new `Don't Do` rules (mark `(temporary)` if conditioned on an upcoming milestone), and build/test/run commands used or discovered.
   - **Remove:** facts reversed or obsolete, including `(temporary)` rules whose condition is now met.
   - **Compaction / archival near limit:** If the facts file exceeds 140 lines (or would exceed 140 lines after additions), propose compacting superseded entries or moving older low-frequency decisions to `<factsBase>.facts.archive.md` (in the same external handoffs folder, never inside the repo) and include that proposal in step 5.
   - Skip anything already in the facts file. If there is nothing to add, remove, or compact, skip to step 4.
   - Otherwise run `edit -Facts` (creates **Facts draft** from saved facts, or an empty template) and apply only the proposed changes to **Facts draft**. Don't reword or reorder untouched facts unless proposing compaction. Sections: `## Decisions`, `## Don't Do`, `## Environment & Commands`.

4. **Validate drafts.**
   - Run `check` (passing `-Slot`/`-Branch` if used) and `check -Facts` (if a facts draft was written).
   - Fix any `NOT SAVABLE` errors (missing/duplicate/empty/cross-file sections or over hard line limit) before showing the user.
   - If `check` prints **Accuracy** warnings (the note's file list doesn't match git), fix the note: correct wrong paths, add changed files that matter, remove files you didn't actually change, and tag read-only references with `[read]`. Re-run `check`. Leave a warning only when it is intentional (for example an unrelated changed file), and list any remaining warnings in the preview in step 5 so the user sees them before saving.

5. **Review with clickable 1-click Save / Cancel buttons (no typing `"save"`).**
   - Show the preview in chat:
     - **First save (or short draft <= 60 lines):** show the full note draft.
     - **Updating an existing note (> 60 lines):** show a compact `+/-` diff of changed items per section plus a 1-line list of unchanged sections (or show the full draft if most sections changed).
     - **Facts changes (if any):** show `+ added` / `- removed` lines (and any proposed `.facts.archive.md` moves).
     - **Warnings (if any):** show soft-limit warnings and any **POSSIBLE SECRETS** exactly as `check` printed them (`[id=xxxxxx]` and masked text; **never print unmasked secret values**).
     - **End the preview with this exact status line** (always, even when buttons follow, so the user can never mistake the draft for a saved note):
       `⚠️ DRAFT NOT SAVED YET. Pick an option below. If no buttons appear, reply "save", "save note only", or "cancel".`
   - **Immediately invoke your host's interactive choice/button tool** so the user confirms with one click. Use the first one that exists in your tool list (tool names differ between hosts and versions):
     - Antigravity: `ask_question`
     - Claude Code: `AskUserQuestion`
     - VS Code Copilot: `vscode_askQuestions`, or `ask_user` (Copilot SDK / agent hosts)
     - Codex: `request_user_input`
     - Copilot CLI: `ask_user`
     - *(Always use the button tool here even if a generic guideline skips it for simple yes/no prompts — this is a multi-option confirmation gate before writing files. If the tool is deferred/hidden, search for it first.)*
   - Present these exact action options:
     - When **both note and facts** changed:
       1. `Save note & facts (Recommended)`
       2. `Save note only (skip facts updates)`
       3. `Cancel (discard draft)`
     - When **only the note** changed:
       1. `Save note (Recommended)`
       2. `Cancel (discard draft)`
     - If `check` found possible secrets, list the `[id=xxxxxx]` items and offer `Remove flagged secrets & re-check (Recommended)`, `Save keeping confirmed secret IDs`, or `Cancel (discard draft)`.
   - If the user picks the UI's free-text "Other" option to request edits, apply the edits, re-run `check`, and show the buttons again. Only fall back to a plain-text chat prompt if none of the interactive choice tools exists in your host; then stop and wait for the user's `save` / `save note only` / `cancel` reply (the status line above tells them what to type).

6. **Execute the user's choice.**
   - **`Save note & facts`:** Run `save -WithFacts` (passing `-Focus`, `-Tool`, `-Slot`/`-Branch`, and `-ExpectedHash "<Note hash>:<Facts hash>"` using the exact values from `info`, including `NONE`). Only **after** it succeeds, if facts archival was approved, append the archived lines to `<factsBase>.facts.archive.md` (strictly in the external handoffs folder, never in the repo).
   - **`Save note only`:** Immediately delete the **Facts draft** file, then run `save` (passing `-Focus`, `-Tool`, `-Slot`/`-Branch`, and `-ExpectedHash <Note hash>` using the exact value from `info`, including `NONE`).
   - **`Cancel (discard draft)`:** Immediately delete the temporary **Draft** file (and **Facts draft** file if present) so no stale drafts remain on disk, reply `"Handoff cancelled; temporary draft removed."`, and stop.
   - If `save` exits with code `2` (**POSSIBLE SECRETS**), show the masked `[id=xxxxxx]` findings and ask via buttons whether to remove them (recommended) or pass `-AllowSecret <id>` ONLY for the specific ID(s) the user confirmed as safe.
   - If `save` reports a hash mismatch (another chat updated the file concurrently), re-run `info`, read the newer file, merge if needed, and confirm again.

7. **Finish concisely.**
   - Report the saved path(s) in one line each (plus any soft-limit warning), starting with `✅ Saved` and ending with `Safe to start a new session.`
   - **Do NOT print a 300-word copy-ready summary automatically.** Only output a copy-ready summary (including the exact `Saved:` timestamp from the saved note header) if the user explicitly asks for one.
