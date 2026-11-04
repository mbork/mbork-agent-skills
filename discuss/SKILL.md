---
name: discuss
description: >
  Start a discussion file about a topic -- a plan, a design note, a draft --
  or continue an existing one.  A launcher for the mbork-threads skill.  Use
  on /discuss.
argument-hint: "<topic>"
disable-model-invocation: true
---

# /discuss

A launcher: the rules live in the `mbork-threads` skill, installed next to this
one. Read `../mbork-threads/SKILL.md` relative to this skill's directory, then
`threads.md` and `discuss.md` next to it, and start the discussion the argument
names -- or, if its file already exists, take your turn in it. In those files,
`<skill-dir>` is the `mbork-threads` directory.

If those files are missing, stop and say that `mbork-threads` is not installed
next to this skill.
