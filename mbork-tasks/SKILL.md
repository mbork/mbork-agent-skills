---
name: mbork-tasks
description: >
  Task tracking in plain Org files -- TODO.org, BACKLOG.org,
  CLOSED.org -- through the mbork-tasks CLI, for one person or a
  small team and their agents.  Use when the user asks for the
  project's status, what to work on next, to add, start, finish,
  review, block or cancel a task, to wrap up a session ("write
  everything down", "done for today") or to resume where the last one
  ended; and whenever a repository has these files, at its root or in
  a *.local/tasks/ directory.
---

# mbork-tasks

Tasks live in three Org files in a task directory, and only the CLI
writes them.  This file is the agents' manual for that CLI.

`<skill-dir>` below is the directory this `SKILL.md` is in; the CLI
is `<skill-dir>/mbork-tasks`.  Run it from anywhere in the project.

## Rules

- **Never write the task files yourself** -- `TODO.org`,
  `BACKLOG.org`, `CLOSED.org`, `notes/*.org` -- not even a one-word
  fix: every change goes through a command, which checks it, writes
  it and commits it.  Do not read them either when a command answers
  the question (`status`, `next`, `show`, `body`, `resume`).
- **Prose goes through a file.**  A description or a hand-off is
  written to a fresh temporary file (`mktemp`), whose path is passed
  to the command; never put prose on the command line.  It may hold
  no headline, no `:PROPERTIES:`/`:LOGBOOK:`/`:END:` line and no
  `#+KEYWORD:` line (some, such as `#+TODO:`, are settings of the
  whole file); blocks (`#+begin_src`) are fine.  The commands refuse
  the rest.  A
  task file holding a `#+KEYWORD:` line the template lacks, even in a
  task's body and even a harmless one such as a block's `#+NAME:`,
  stops every command, read-only ones too, until the human removes
  it.
- **`DONE` and `CANCELED` only when the human says so**, never on
  your own initiative, however finished the work looks: the human
  reviews it first.
- **Relay the output verbatim** when the user asks for the status or
  the next task; it is already formatted for them.
- **Exit codes.**  0 is success; 1 is a refused command or lint
  errors -- show them, and do not work around them; 2 means a task
  file has unsaved changes in Emacs: ask the user to save it, then run
  the command again -- or that another command held the task
  directory's lock for several seconds: run it again, and if the
  lock stays, tell the user.  A warning on stderr (the WIP limit, a
  commit that did not happen) is worth passing on.
- **Lint errors are the human's to fix** when they come from a hand
  edit or a merge; suggest the command that fixes them (`set`,
  `renumber`), or a hand edit for them to make.

## The files

- `TODO.org`: the work at hand, at most k(n+1) tasks for a team of n
  (k = 3: six tasks for one person), in any open state.
- `BACKLOG.org`: everything else, all `TODO`.
- `CLOSED.org`: `DONE` and `CANCELED` tasks.
- `notes/<ID>.org`: a task's hand-off notes, if any.

A task is a level-2 headline, `** STATE [#P] T42 Title`, with
`CREATED`, `CREATED_BY`, and optionally `ASSIGNEE` (a human),
`Effort` (the time a human needs to *review* the change, `H:MM`),
`SLOC` (estimated lines changed) and `BLOCKED_BY` (task IDs).  The
CLI adds `SLOC_ACTUAL` (lines changed on the task's branch, since it
left `main` or `master`, uncommitted changes and new files not yet
added included) and `SLOC_MEASURED` (when, and at which state, that
was measured).  Its
body is the description, ending with `Done when:` and what makes the
task done.

## States

The usual path is `TODO` -> `STARTED` -> `IN-REVIEW` -> `DONE`, back
to `STARTED` when a review asks for changes; `WAITING` is for
something outside the team.  Every allowed transition (`*`: a note is
required, as the rest of the command line):

| from \ to   | TODO | STARTED | IN-REVIEW | WAITING | DONE | CANCELED |
|-------------|------|---------|-----------|---------|------|----------|
| `TODO`      |      | yes     |           | yes*    |      | yes*     |
| `STARTED`   |      |         | yes       | yes*    | yes  | yes*     |
| `IN-REVIEW` |      | yes*    |           | yes*    | yes  | yes*     |
| `WAITING`   | yes  | yes     | yes       |         |      | yes*     |

`DONE` and `CANCELED` are final.  `state ID` lists where one task may
go.  Besides the state, a transition:

- to `STARTED`: assigns the task to the caller when nobody is;
- to `STARTED` or `WAITING`: moves the task from the backlog to
  `TODO.org`, since the backlog holds only `TODO` tasks;
- to `IN-REVIEW`: measures `SLOC_ACTUAL`, or says why it cannot;
- to `DONE`: measures it again when still on the task's branch and
  that is not merged yet;
- to `DONE` or `CANCELED`: adds a `CLOSED:` line and moves the task to
  `CLOSED.org`.

`demote` is not a transition but a move: it sends an open task back
to the backlog, resetting it to `TODO` with a logged note.

## Commands

| Command | Does |
|---|---|
| `init [--project NAME] [DIR]` | create the task files (default: `tasks/` in the repo's `*.local/`, `$USER.local/` when none) |
| `add [OPTIONS] TITLE` | add a task to the backlog; prints its ID |
| `show ID` | the whole task, wherever it is |
| `body ID` / `set-body ID FILE` | print / replace the description |
| `set ID FIELD [VALUE]` | title, priority, tags, scheduled, deadline, or a property; no value removes it |
| `state ID [STATE [NOTE]]` | change the state; with no state, list the allowed ones |
| `promote ID` / `demote ID` | move between the backlog and `TODO.org` |
| `status` | the board |
| `next [-n N] [WHO]` | the next N tasks (3), each with its reason |
| `wrap ID FILE` / `resume [ID]` | the session hand-off |
| `lint` | check everything; exit 1 on errors |
| `commit [MESSAGE]` | commit hand edits, once the lint passes |
| `renumber ID [NEW-ID]` | fix an ID two people both used |
| `completion bash\|zsh` | the shell completion script |

`add` options: `--todo` (straight to `TODO.org`), `--priority A|B|C`,
`--assignee HANDLE`, `--effort H:MM`, `--sloc N`, `--blocked-by "T3
T5"`, `--tags ui:db`, `--body FILE`.

`init --project NAME` names the project in the files' titles; the
default is the name of the repository's directory, which a team's
separate task repository needs to override.

## What the user asks, and what to run

- **"What's the status?"** -- `status`.
- **"What next?"** -- `next`; it is deterministic, so do not second-
  guess its order.  Offer to start the first task.
- **"Add a task ..."** -- a title of at most 40 characters, not
  ending in `:word:` (Org would read it as a tag: use `--tags`); a
  description in a file, with the why, the what, and `Done when:`;
  `--effort` and `--sloc` when you can estimate them; `--todo` only
  when the user wants it done soon.
- **Starting a task** -- `state ID STARTED`, and work on a branch
  named after the task: `t42`, or `t42` followed by `-`, `_` or `/`
  and a short slug (`t42-fix-login`).
- **Work ready for review** -- `state ID IN-REVIEW`, run in the
  project while on the task's branch, so that it can measure the
  lines changed; if it says it could not, pass that on.
- **Review asked for changes** -- `state ID STARTED "the reason"`.
- **"Mark it done"** -- `state ID DONE` (the task moves to
  `CLOSED.org`).
- **Changing the description** -- `body ID > "$file"`, edit the file
  with your editing tool, `set-body ID "$file"`; for a short or new
  description, write the file from scratch.

## Session hand-off

The hand-off belongs to the task: `notes/<ID>.org` has a `Current`
section, rewritten at every wrap, and a `History` of the earlier ones,
which the CLI keeps.  Work that is not a task stays out of it.

- **"Wrap up", "write everything down", "done for today"** -- for each
  task the session worked on, write its new `Current` to a fresh file,
  and run `wrap ID FILE`.  `Current` replaces the old one, so carry
  over what is still true.  Keep it short, Org markup, no headlines:

  ```org
  Next step: <the one concrete thing to do first>
  In progress: <what is half done, with files and functions>
  Open questions: <what needs deciding, by whom>
  Decisions: <what was decided and why, still relevant>
  ```

  If the session worked on no task, say so; offer to add one if the
  work deserves it.
- **"Resume", "where were we?"** -- `resume` (the task you wrapped
  last) or `resume ID`; summarize it in a few lines and propose the
  next step.

## Setup

- One person: `init` in the project creates `$USER.local/tasks/`
  under RCS; Git must ignore the directory (`.git/info/exclude`).
- A team: a separate Git repository holding the task files, cloned
  into (or symlinked as) each member's `<handle>.local/tasks/`; the
  handles are listed in `ASSIGNEE_ALL` in the files' `Config`, and
  each member sets `MBORK_TASKS_USER` to theirs.  Commits are
  automatic, pulling and pushing are not.
- Requires Emacs 30 or later (run with `emacs -Q --batch`).
