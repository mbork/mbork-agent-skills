---
name: mbork-threads
description: >
  Threaded discussions between mbork and claude in Org files: TO-CLAUDE /
  TO-MBORK / CLOSED threads with append-only, timestamped entries, their lint
  and state checks, and the /ping-pong hand-off. Use whenever reading,
  answering or writing threads in such a file (an Org file whose TODO
  keywords include TO-CLAUDE), on /ping-pong (also mid-message), and when
  he asks to discuss something in a file -- a plan, a design note, a
  draft, open questions (mbork.local/discussions/). In a repo that opts in
  to the human-review workflow (its CLAUDE.local.md says so, or mbork does
  during the session), also when presenting a commit's worth of work for
  review, bringing mbork.local/human-reviews/human-review.org up to date
  (reading order, commit message, test plan), or archiving it. Also for
  blind reviews: running one when mbork asks (/blind-review), and
  everything after it -- findings in FIX to fix, REASON, settling a review
  in mbork.local/blind-reviews/, verifying fixes, statistics on the lenses.
user-invocable: false
---

# mbork-threads

mbork and claude talk through *threads* in Org files: a headline whose keyword
says whose turn it is, and append-only, timestamped entries under it. This file
is a map; the rules are in the files it points to, next to this one. Read the
one the task needs before acting, and only that one.

**`<skill-dir>`** in these files means the directory this `SKILL.md` is in (Claude
Code states it when the skill loads, as "Base directory for this skill"); the
commands use it to find the Elisp.

## What is where

- **`threads.md`** -- the rules every discussion file shares: the shape of
  threads and entries, the keywords, state slips, `/ping-pong`, the lock-file
  rule, the lint and the state check. Read it before reading, answering or
  writing any thread.
- **`discuss.md`** -- discussion files about any topic in
  `mbork.local/discussions/`: starting one, content vs threads, settling. Read
  it with `threads.md` when starting or continuing such a discussion.
- **`human-review.md`** -- mbork reviewing claude's work before committing it,
  through `mbork.local/human-reviews/human-review.org`: writing the file,
  keeping it up to date, its checks. **Opt-in per repo**; the file says how a repo opts in.
- **`human-review-archive.md`** -- archiving a review once its commit lands,
  and keeping archive names in step with rewritten commits.
- **`blind-review.md`** -- running a blind review: parallel reviewer agents,
  each with one lens, merged into a review file in `mbork.local/blind-reviews/`.
  Run one only when mbork asks; it uses `harness/<runner>.md` and
  `blind-review.template.org`.
- **`blind-review-findings.md`** -- what follows a blind review: fixing `FIX`
  findings, `REASON`, settling the file, `--verify`, lens statistics.
- **`customizing.md`** -- adapting these skills to another user, code
  editor, or harness or agent. Read it only when asked to.

## The Elisp

`mbork-threads.el` loads everything; every batch command in these files loads
it with `emacs --batch -l <skill-dir>/mbork-threads.el`. mbork loads the same
file in his Emacs, which gives him the commands on `C-c r`. The parts:
`mbork-discussion.el` (threads, the shared checks, the menu),
`mbork-human-review.el` and `mbork-blind-review.el` (the two review workflows).

## Versioning records

A settled file becomes a record, checked in to RCS with this skill's `rcs-ci`:
`<skill-dir>/rcs-ci '<file>' '<message>'`. It keeps the file locked and editable,
and creates `RCS/` next to the file if needed.
