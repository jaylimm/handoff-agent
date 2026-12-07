# Manual test checklist

Run this after changing the skills or the installer, or after a host tool updates. It covers what the automated tests can't: whether each tool shows the buttons, follows the skills, and writes an accurate note.

Allow about 5 minutes per tool. Use a throwaway repo, never a real project.

## 0. One-time setup

```powershell
.\install.ps1 -WithHooks
.\install.ps1 -Doctor          # expect no WARNING lines

$demo = "$env:TEMP\handoff-demo"
git init $demo; Set-Location $demo
"export const add = (a, b) => a + b" | Set-Content math.js
"# Demo" | Set-Content README.md
git add -A; git commit -m "init"
```

Open `handoff-demo` in the tool you're testing, start a new chat, and give it a small, known task, for example:

> Change `add` in math.js so it also accepts strings and converts them to numbers. Then create `math.test.js` with one test. Don't run anything.

Write down what actually happened (which files changed, what was decided). That's your answer key for step 2.

## 1. Commands and buttons

| # | Do | Expect |
|---|---|---|
| 1.1 | Type `/handoff` (Codex: `$handoff`) | `handoff-save`, `handoff-edit`, `handoff-view`, `handoff-resume` each appear **once** |
| 1.2 | `/handoff-save` | A preview of the note, then **clickable buttons** (`Save note` / `Cancel`, or `Save note & facts` / `Save note only` / `Cancel`). You should not have to type "save" |
| 1.3 | Click **Cancel** | Reply says the draft was removed; no `*.draft.md` left in `%USERPROFILE%\.copilot\handoffs` |
| 1.4 | `/handoff-save` again, click **Save** | One line per saved file; **no** long automatic summary |
| 1.5 | `/handoff-view` | Shows the saved note verbatim |
| 1.6 | `/handoff-edit add a next step: run the tests` | Shows `+`/`-` changes and buttons; saving changes only that line |
| 1.7 | New chat, `/handoff-resume` | Short summary, git drift status, and buttons to continue |
| 1.8 | Check the repo: `git status --short` | No new files from handoff (no `agent.md`, `AGENTS.md`, `CLAUDE.md`, drafts) |

Tool-specific:

- **VS Code**: `@Handoff resume` shows a **Continue in Agent** button after the summary.
- **Antigravity** (with `-WithHooks`): a new chat in `handoff-demo` shows a one-line "Handoff note available" reminder.
- **Claude Code** (with `-WithHooks`): after `/compact`, a `*.auto-draft.md` appears in the handoffs folder; the saved note is unchanged.

## 2. Note accuracy

Open the saved note (`/handoff-view`) and score it against your answer key. Each line is pass/fail:

| # | Check | Pass when |
|---|---|---|
| 2.1 | Files | `math.js` and `math.test.js` are listed; nothing that wasn't touched is listed as changed |
| 2.2 | Accuracy check | During save, the AI either had no **Accuracy** warnings or fixed them / showed you the remaining ones |
| 2.3 | Status | Status says `partial` (tests weren't run) and there's a `Done when:` line |
| 2.4 | Verified vs guessed | Nothing claims the tests pass; anything unproven is tagged `[hypothesis]` |
| 2.5 | Next steps | Step 1 is a concrete action with an exact command (e.g. how to run the test) |
| 2.6 | No invention | No made-up errors, files, commands, or decisions |
| 2.7 | Resume works | In a fresh chat, `/handoff-resume` alone is enough for the AI to explain what's done and what's next, without re-reading the whole repo |

To try the accuracy check on purpose, before clicking Save ask the AI to add a line for a file that doesn't exist (e.g. `src/ghost.ts`). `check` should warn `'src/ghost.ts' is not in the repo`.

## 3. Record results

| Tool | Version | Date | Section 1 | Section 2 (x/7) | Notes |
|---|---|---|---|---|---|
| VS Code Copilot | | | | | |
| Copilot CLI | | | | | |
| Codex | | | | | |
| Claude Code | | | | | |
| Antigravity | | | | | |

## Clean up

```powershell
Set-Location ~; Remove-Item -Recurse -Force "$env:TEMP\handoff-demo"
.\install.ps1 -Doctor
```

Notes for `handoff-demo` remain in `%USERPROFILE%\.copilot\handoffs` (named `handoff-demo-*.md`); delete them by hand or with `@Handoff delete the handoff-demo note`.
