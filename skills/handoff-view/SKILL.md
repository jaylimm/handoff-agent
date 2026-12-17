---
name: handoff-view
description: "Slash command /handoff-view [facts | -Slot <name> | -Branch] (Codex: $handoff-view): show the current project's saved handoff note or shared project facts verbatim, read-only."
disable-model-invocation: true
---

# View a handoff note

Read-only. This skill only displays the saved note or facts file; it does not resume work, check git drift, or change anything.

Run the helper script from the project's working directory. This form works in PowerShell, cmd, and Git Bash:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill folder>/scripts/handoff.ps1" <command> [options]
```

`<skill folder>` is the folder that contains this `SKILL.md` (in Claude Code: `${CLAUDE_SKILL_DIR}`).

| User asks for | Run |
|---|---|
| This project's default note | `view` |
| A specific slot or branch note | `view -Slot "<name>"` or `view -Branch` |
| This project's shared facts (decisions, Don't Do, commands) | `view -Facts` |
| Another project's note | `list`, then `view -Note "<path from list>"` |

## Steps

1. Run the matching command from the table.
   - **ERROR: No saved note / facts file found** -> tell the user there is nothing saved for this target (show the path), run `list` (to reveal any slot notes or other projects), show the result, and stop.
2. Show the text (everything after the `---` line) to the user **exactly as printed**, rendered as Markdown. Don't summarize, reorder, or rewrite it.
3. After it, add one concise line with the file path plus `"Run /handoff-resume to load this context in a session, or /handoff-edit to change it."` When showing a note and the output above `---` includes a `Facts:` line, also mention `"/handoff-view facts to inspect project facts."`

## Rules

- **Zero repo pollution:** NEVER create, edit, or suggest `agent.md`, `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, or any handoff file inside the user's project repository.
- Never edit, save, or delete a note or facts file from this skill.
- Don't start any work listed in the note; viewing is not resuming.
- Only show another project's note when the user names it or picks it from `list`.
