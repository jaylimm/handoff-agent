---
name: handoff-save
description: "Slash command /handoff-save [optional focus] (Codex: $handoff-save): validate and automatically save a fresh handoff note and lasting project facts outside the repo without confirmation prompts, then display the final saved note. Use /handoff-edit to adjust an existing note or facts."
disable-model-invocation: true
---

# Save a handoff note

Each project has two files stored strictly outside the repo, resolved from the current folder by the helper script:

- **Note**: this session's state (rebuilt on every save; optional `-Slot <name>` or `-Branch` for parallel tasks).
- **Facts**: lasting project knowledge (`Decisions`, `Don't Do`, `Environment & Commands`), shared across the repo and its git worktrees, surviving every save and updated conservatively alongside the note.

Run the helper script from the project's working directory. This form works in PowerShell, cmd, and Git Bash:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command> [options]
```

`<skill folder>` is the folder that contains this `SKILL.md` (in Claude Code: `${CLAUDE_SKILL_DIR}`).
Commands: `info`, `check`, `edit`, `save`, `changes`, `list`, `view`.
Key options: `-Facts`, `-WithFacts`, `-Slot <name>`, `-Branch`, `-Focus "<text>"`, `-Tool "<name>"`, `-ExpectedHash <sha256>`, `-AllowSecret <id>` (repeat per confirmed ID; `-AllowSecrets` overrides all), `-DiscardDraft` (with `edit`), `-SkipAccuracy` (with `check`/`save`).
Exit codes: `0` OK, `1` error / not savable, `2` possible secrets (not saved).

## Rules

- **Zero repo pollution:** NEVER create, edit, or suggest `agent.md`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, or any handoff file inside the user's project repository. All notes, facts, drafts, archives, and backups stay strictly outside the repo in `$env:HANDOFF_DIR` (default `%USERPROFILE%\.copilot\handoffs\`).
- **Never write the note or facts file directly.** Only write to the **Draft** / **Facts draft** paths returned by `info`, then run `save` (or `save -WithFacts` / `save -Facts`). The script adds the auto-generated header, rotates `.prev.1.md`..`.prev.3.md` backups, and atomically replaces the file.
- **Auto-save without double confirmation:** Save the validated note (and any conservative facts updates) automatically without asking the user to confirm first (`ask_question` / Save-Cancel buttons are NOT used for normal saves). Only pause to ask the user if `Repo match: NO` or if `save` blocks with exit code `2` (**POSSIBLE SECRETS**) on a string that cannot simply be redacted.
- **Ground in actual repo state, not chat memory alone:** Cross-check against the uncommitted files and recent commits printed by `info` (and inspect `git diff` or current file lines when a file was edited multiple times or outside chat) so file paths and `path:line` numbers match what is actually on disk right now.
- **Honest verification state:** Never claim tests, builds, or linters pass if code was edited *after* the last run — explicitly mark `(not re-run after latest edits to <file>)`.
- **Never put passwords, tokens, keys, or connection strings** in either file.
- Bullets, no prose, no filler. Be specific: names, numbers, `path:line`, exact commands. A new session must understand the full context without the user re-explaining anything.
- Note body: aim for under 150 lines (refused above 250). Facts body: aim for under 140 lines (refused above 150).
- Keep exact `##` headings, no duplicate headers, no empty sections (write `- None`), and no cross-file headers (`Decisions`, `Don't Do`, and `Environment & Commands` belong ONLY in the facts file).

## Steps

1. **Check inputs & run `info`.**
   - If the user only wants to add, remove, or fix a small part of the existing note or facts, stop and point them to `/handoff-edit`.
   - Note any optional focus text after `/handoff-save` (e.g. `/handoff-save finish OAuth refresh` -> `-Focus`), any requested `-Slot <name>` or `-Branch`, and your current tool name (`-Tool`, e.g. `Antigravity`, `Claude Code`, `VS Code Copilot`, `Copilot CLI`, `Codex`).
   - Run `info` (passing `-Slot <name>` or `-Branch` if requested). Record **Note**, **Draft**, **Note hash**, **Note layout**, **Facts**, **Facts draft**, **Facts hash**, **Auto-draft exists**, and review the **Uncommitted** file list and commits since save printed by `info`.
   - If **Repo match: NO** -> stop and tell the user which repo the note belongs to; do not overwrite.

2. **Write the note draft** to the **Draft** path.
   - Build it from this conversation **and** the ground-truth file/commit state from `info`. If a focus was given, tailor files, context, and next steps toward that focus and trim unrelated detours.
   - If a file's line numbers may have shifted since earlier turns, inspect the current file or `git diff` so every `path:line` reference is accurate.
   - If a saved note already exists (or a newer auto-draft exists), read it first; carry forward only what is still true and drop anything finished, resolved, reversed, or replaced. Never copy wholesale.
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

   - **Objective & Status:** goal, status (`done` / `partial` / `blocked`), exact stopping point (clearly distinguishing **committed this session** vs **uncommitted WIP**), and a `Done when:` bullet for acceptance/verification criteria not yet met (plus any task-only non-goals).
   - **Modified Files & Key Changes:** accurate `path:line` refs with what changed, why, and `(committed)` vs `(uncommitted)` when mixed. Add a snippet (`<=10` lines) only for changing signatures or code tied to an Active Error. Add up to 3-5 `[read]` key reference files (read-only files essential to the mental map) when helpful.
   - **Verified Facts:** what this session proved and how (exact command + observed output), noting `(not re-run after latest edits)` if files changed since that command ran. Prefix any unverified lead or debugging theory with `[hypothesis]` so it is never mistaken for a proven fact.
   - **Active Errors:** each unresolved error with the **exact message copied verbatim**, current `path:line`, and exact command that reproduces it.
   - **Tried & Failed:** approaches that failed and why, so the next session never repeats them.
   - **Waiting on You:** open decisions or answers pending from the user, recorded as context.
   - **Next Steps:** numbered potential next actions in priority order, with exact commands where applicable.
   - Don't add a `#` title or repo/branch/git header lines; the script generates them.
   - **Note layout: LEGACY** -> put still-true verified facts in `Verified Facts`, and migrate its inline decisions and `Don't Do` rules into facts in step 3.

3. **Prepare conservative facts updates** (shared across the repo and its git worktrees).
   - If **Facts** shows an existing file, read it.
   - Because facts are saved automatically alongside the note, **keep updates strictly high-precision**:
     - **Add ONLY:** explicit decisions confirmed in this session (each with `Why:` and `YYYY-MM-DD` date), explicit `Don't Do` rules (mark `(temporary)` if conditioned on an upcoming milestone), and verified build/test/run commands. Never record speculative agent choices or temporary task state here.
     - **Remove:** facts explicitly reversed or obsolete, including `(temporary)` rules whose condition is now met.
     - **Compaction / archival near limit:** If facts exceed 140 lines (or would exceed 140 lines after additions), compact superseded entries and move older low-frequency decisions to the sibling `.facts.archive.md` file (derive the path by replacing `.facts.md` on the **Facts** path from `info` with `.facts.archive.md` — strictly in the same external handoffs folder, never inside the repo).
   - Skip anything already in the facts file. If there is nothing to add, remove, or compact, skip to step 4.
   - Otherwise run `edit -Facts` (creates **Facts draft** from saved facts, or an empty template) and apply only those changes to **Facts draft**. Don't reword or reorder untouched facts unless compacting. Sections: `## Decisions`, `## Don't Do`, `## Environment & Commands`.

4. **Validate drafts with `check`.**
   - Run `check` (passing `-Slot`/`-Branch` if used) and `check -Facts` (if a facts draft was written).
   - Fix any `NOT SAVABLE` errors (missing/duplicate/empty/cross-file sections or over hard line limit).
   - If `check` prints **Accuracy** warnings (unmentioned changed files, unchanged files missing `[read]`, wrong paths, or out-of-bounds `path:line` numbers in `Modified Files` or `Active Errors`), inspect the repo/files, fix the draft so paths and line numbers match disk, and re-run `check`. Leave an accuracy warning only when genuinely intentional (e.g., an unrelated dirty file).
   - If `check` flags **POSSIBLE SECRETS**:
     - If the flagged value is an accidental credential, token, or example secret that does not need to appear verbatim, redact/mask it in the draft (`<redacted>`) and re-run `check` so saving succeeds cleanly.
     - Only if keeping a flagged value verbatim is genuinely required, stop before saving, show the masked `[id=xxxxxx]` finding(s) (**never print unmasked secret values**), and ask the user whether to redact it, allowlist that specific ID (`-AllowSecret <id>`), or cancel via `edit -DiscardDraft`. Never pass `-AllowSecrets` on your own.

5. **Save automatically.**
   - **When both note and facts changed:** Run `save -WithFacts` (passing `-Focus`, `-Tool`, `-Slot`/`-Branch`, and `-ExpectedHash "<Note hash>:<Facts hash>"` using the exact values from `info`, including `NONE`). Only **after** `save -WithFacts` succeeds, if older facts lines were compacted for archival in step 3, verify the archived lines contain no passwords/tokens/secrets and append them to the sibling `.facts.archive.md` file (strictly in `$env:HANDOFF_DIR`, never inside the repo).
   - **When only the note changed:** If a stale **Facts draft** file exists, discard it cleanly via `edit -DiscardDraft -Facts`; then run `save` (passing `-Focus`, `-Tool`, `-Slot`/`-Branch`, and `-ExpectedHash <Note hash>` using the exact value from `info`, including `NONE`).
   - If `save` reports a hash mismatch (another chat updated the file concurrently), re-run `info`, read the newer file, merge any concurrent changes, re-run `check`, and save again.
   - If `save` exits with code `2` (**POSSIBLE SECRETS**), redact in the draft and retry, or stop and ask the user whether to allowlist specific `[id=xxxxxx]` finding(s) or cancel (`edit -DiscardDraft`).

6. **Display the final saved note.**
   - Run `view` (passing `-Slot`/`-Branch` if used) or read the saved **Note** file, and show the **final saved note** in chat rendered as Markdown (everything after the `---` separator from `view`, including its auto-generated header and all 7 sections) so the user can review exactly what was saved.
   - If the facts file was updated, also show a compact `+ added` / `- removed` summary of the facts changes (and mention if older entries were archived to `.facts.archive.md`).
   - Finish with a concise status line showing the saved path(s) (plus any soft-limit or intentional accuracy warning):
     `✅ Saved handoff note to <Note path>. Run /handoff-edit <change> if you want to edit the note or project facts.`
