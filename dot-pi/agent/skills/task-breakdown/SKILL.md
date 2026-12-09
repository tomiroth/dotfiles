---
name: task-breakdown
description: Break the current task into small ordered steps, record them in an ephemeral Markdown task file, and work through them one step at a time with user check-ins. Manual use only.
disable-model-invocation: true
---

# Task breakdown

Use this skill to turn the current task into a step-by-step plan stored in a temporary Markdown file, then carry out the plan one step at a time.

## 1. Work out the task

- If arguments follow `/skill:task-breakdown`, treat them as the task.
- Otherwise, use the task currently under discussion in the conversation.
- If the task is still unclear, ask the user with `ask_questions` before planning.
- Inspect the relevant code, files, or docs so the steps are concrete. Don't guess.

## 2. Create the ephemeral task file

- Location: `.tasks/<short-kebab-slug>.md` at the repository root (or the current directory if this isn't a git repo).
- Keep it out of version control. If this is a git repo and `.tasks/` isn't ignored, append `.tasks/` to `.git/info/exclude`. Don't edit `.gitignore`.
- If a file for this task already exists, read it and resume from the first unchecked step instead of starting over.

Use this template:

```markdown
# <Task title>

> Ephemeral working file. Archived to `~/tasks-archive/` when the task is done.

## Goal
<1–3 sentences on what "done" means>

## Context
- <key files, constraints, decisions, open questions>

## Steps
- [ ] 1. <small, verifiable step>: <how to verify>
- [ ] 2. ...

## Notes / log
- <brief notes added as steps complete>
```

Guidelines for steps:
- Each step should be small enough to finish and check in one go, usually one logical change.
- Put them in dependency order and give each one a clear way to verify it (a test, a command, or a visible result).
- Aim for 3–10 steps. Split anything larger.

## 3. Confirm the plan

Show the user the file path and the list of steps. Wait for approval or changes before you start step 1, and update the file if the plan changes.

## 4. Execute step by step

For each step:
1. Say which step you're starting.
2. Do only that step.
3. Verify it.
4. Tick it off (`- [x]`) and add a one-line note to the log.
5. Stop and summarise what changed. Wait for the user to say continue before moving to the next step.

If a step turns out wrong or blocked, update the plan in the file and tell the user before carrying on.

## 5. Finish

When every step is ticked, summarise the outcome and ask whether to archive the task files. Archive them only if the user confirms. Don't delete them.

To archive:
1. Work out the archive name:
   - If the task has a ticket number (for example a Jira key like `ABC-123`, from the branch name, the conversation, or the task file), use `<TICKET>-<short-kebab-slug>`, e.g. `ABC-123-add-export-endpoint`.
   - Otherwise use `<short-kebab-slug>`.
   - If `~/tasks-archive/<name>` already exists, append a date suffix (`-YYYYMMDD`, adding `-HHMM` if needed) so nothing is overwritten.
2. Move the entire contents of `.tasks/` (all files and subfolders, including hidden ones) into `~/tasks-archive/<name>/`, creating the directory if needed:
   ```bash
   mkdir -p ~/tasks-archive/<name>
   find .tasks -mindepth 1 -maxdepth 1 -exec mv {} ~/tasks-archive/<name>/ \;
   ```
3. Remove the now-empty `.tasks/` directory (`rmdir .tasks`) and tell the user the archive path.
