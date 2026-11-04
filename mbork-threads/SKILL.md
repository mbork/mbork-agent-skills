---
name: mbork-threads
description: >
  Threaded discussions between mbork and claude in Org files: TO-CLAUDE /
  TO-MBORK / CLOSED threads with append-only, timestamped entries, their lint
  and state checks, and the "ping-pong" hand-off.  Use whenever reading,
  answering or writing threads in such a file (any Org file whose TODO
  keywords include TO-CLAUDE, usually under mbork.local/), and whenever mbork
  says "ping-pong".
---

# mbork-threads

mbork and claude talk through *threads* in Org files: a headline whose keyword
says whose turn it is, and append-only, timestamped entries under it. This file
is a map; the rules are in the files it points to, next to this one. Read the
one the task needs before acting, and only that one.

**`<skill-dir>`** in these files means the directory this `SKILL.md` is in; the
commands use it to find the Elisp.

## What is where

- **`threads.md`** -- the rules every discussion file shares: the shape of
  threads and entries, the keywords, state slips, "ping-pong", the lock-file
  rule, the lint and the state check. Read it before reading, answering or
  writing any thread.

## The Elisp

`mbork-threads.el` loads everything; every batch command in these files loads
it with `emacs --batch -l <skill-dir>/mbork-threads.el`. mbork loads the same
file in his Emacs, which gives him the commands on `C-c r`.
