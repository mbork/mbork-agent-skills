---
name: blind-review
description: >
  Run a blind multi-agent review of a git diff, commit or range, or of given
  files as they are (--files, space-delimited paths, last): parallel
  reviewers, one lens each, merged into an Org review file.  A launcher for
  the mbork-threads skill.  Use on /blind-review.
argument-hint: "[target] [--rounds N] [--thorough] [--max-tier TIER] [note] [--files PATH...] | --verify [FILE]"
disable-model-invocation: true
---

<!-- Rationale: disable-model-invocation, because a run spawns paid agents, so only the
     command starts it. -->

# /blind-review

A launcher: the rules live in the `mbork-threads` skill, installed next to this
one. Read `../mbork-threads/SKILL.md` relative to this skill's directory, then
`blind-review.md` next to it -- or `blind-review-findings.md` for `--verify` --
and follow it with this command's arguments. In those files, `<skill-dir>` is
the `mbork-threads` directory.

If those files are missing, stop and say that `mbork-threads` is not installed
next to this skill.
