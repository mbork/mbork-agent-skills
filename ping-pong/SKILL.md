---
name: ping-pong
description: >
  Take claude's turn in a discussion file: answer the threads waiting on
  claude, and whatever else the file's workflow says waits.  A launcher for
  the mbork-threads skill.  Use on /ping-pong.
argument-hint: "[file]"
disable-model-invocation: true
---

# /ping-pong

A launcher: the rules live in the `mbork-threads` skill, installed next to this
one. Read `../mbork-threads/SKILL.md` relative to this skill's directory, then
`threads.md` next to it, and take your turn as its `/ping-pong` section says:
in the file given as the argument (the form mbork's Elisp copies), or, with no
argument, in every discussion file with something waiting. Read the file of the
discussion's workflow too, when it has one. In those files, `<skill-dir>` is
the `mbork-threads` directory.

If those files are missing, stop and say that `mbork-threads` is not installed
next to this skill.
