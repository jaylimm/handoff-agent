---
name: handoff-edit
description: "Slash command /handoff-edit <change> (Codex: $handoff-edit): change only part of the current project's saved handoff note or project facts (or restore the previous backup via edit -Prev), confirm with clickable Save/Cancel buttons, then save outside the repo."
disable-model-invocation: true
---

# Edit a handoff note or the project facts

Changes only what the user asks for; everything else stays untouched. To rebuild the whole note from this chat, use `/handoff-save` instead.

Run the helper script from the project's working directory. This form works in PowerShell, cmd, and Git Bash:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command> [options]
```

`<skill folder>` is the folder that contains this `SKILL.md` (in Claude Code: `${CLAUDE_SKILL_DIR}`).

## Which file

- **Facts file** (add `-Facts` to `edit`, `check`, `save`): lasting decisions, `Don't Do` rules (including `(temporary)` ones), and build/test/run commands. Sections: `## Decisions`, `## Don't Do`, `## Environment & Commands`. Shared across git worktrees.
- **Note** (no `-Facts`; add `-Slot <name>` or `-Branch` if targeting a slot/branch note): current session state (`Objective & Status`, `Modified Files & Key Changes`, `Verified Facts`, `Active Errors`, `Tried & Failed`, `Waiting on You`, `Next Steps`).
- **Restore previous backup:** use `edit -Prev` (or `edit -Facts -Prev`) to seed the draft from `.prev.1.md` (the most recent backup) so the user can review and restore the prior version.
- If it's unclear which file the user means, ask.

## Rules

- **Zero repo pollution:** NEVER create, edit, or suggest `agent.md`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, or any handoff file inside the user's project repository.
- **Never write the note or facts file directly.** Only modify the draft file, then run `save` (or `save -Facts`).
- Change only what was asked. Don't reword, reorder, or "improve" other lines.
- Keep all required `##` sections, no duplicates, no cross-file headers; write `- None` if a section becomes empty.
- A new decision gets `Why:` and a `YYYY-MM-DD` date; a rule that only applies until a milestone gets `(temporary)`.
- Never put passwords, tokens, keys, or connection strings in either file.

## Steps

1. If the user didn't say what to change (just `/handoff-edit`), ask what to add, remove, fix, or restore (`edit -Prev`), and stop.
2. Run `info` (passing `-Slot <name>` or `-Branch` if targeting a slot/branch note). Record **Note hash** and **Facts hash**.
   - **Note:** if **Note exists: no** -> tell the user there is no saved note to edit and suggest `/handoff-save`. Stop.
   - **Repo match: NO or UNKNOWN** (or Facts shows **NO repo match**) -> don't edit it. Tell the user which repo it belongs to and stop.
3. Run `edit` (note), `edit -Facts` (facts), `edit -Prev` (restore previous note), or `edit -Facts -Prev` (restore previous facts) — adding `-Slot`/`-Branch` when editing a slot note.
   - **Legacy note layout** error -> tell the user to run `/handoff-save` once to migrate it, then edit. Stop.
4. Apply only the requested change in that draft file (unless restoring `-Prev` as-is). If the request is ambiguous (e.g., multiple lines could match), ask which one.
5. Run `check` (or `check -Facts`, plus `-Slot`/`-Branch` if used) and fix any `NOT SAVABLE` errors (and any unintended **Accuracy** path/line warnings if editing a note). Show what changed (`- removed` / `+ added` lines) plus any warnings (and any masked `[id=xxxxxx]` possible secrets — never print unmasked values).
   - End the preview with: `⚠️ EDIT NOT SAVED YET. Pick an option below. If no buttons appear, reply "save" or "cancel".`
   - **Immediately invoke your host's interactive choice/button tool**, using the first one that exists in your tool list (`ask_question` in Antigravity, `AskUserQuestion` in Claude Code, `vscode_askQuestions` or `ask_user` in VS Code Copilot, `request_user_input` in Codex, `ask_user` in Copilot CLI; search for it first if tools are deferred; fall back to a chat prompt only if none exists) with:
     1. `Save changes (Recommended)`
     2. `Cancel (discard draft)`
   - If the user picks "Other" to request more edits, apply them, re-run `check`, and show the buttons again.
6. **Execute the user's choice:**
   - **`Save changes`:** Run `save` (passing `-Slot`/`-Branch` and `-ExpectedHash <Note hash>`) or `save -Facts` (passing `-ExpectedHash <Facts hash>`), using the exact hash from `info` (including `NONE`).
     - If `save` exits with code `2` (**POSSIBLE SECRETS**), show the masked `[id=xxxxxx]` list and ask via buttons whether to remove them (recommended) or pass `-AllowSecret <id>` ONLY for the specific confirmed ID(s).
     - If `save` reports a hash mismatch (concurrent edit), re-run `info`, inspect the newer file, re-apply, and confirm again.
   - **`Cancel (discard draft)`:** Immediately delete the temporary draft file so no stale draft remains, reply `"Edit cancelled; temporary draft removed."`, and stop.
7. Report the saved path in one line, starting with `✅ Saved`.
