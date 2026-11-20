---
name: human-review
description: >
  Write mbork.local/human-reviews/human-review.org for the current change, or bring it up to
  date: reading order, Scope lines, commit message, test plan, checks.  A
  launcher for the mbork-threads skill.  Use on /human-review.
argument-hint: "[what to focus on]"
disable-model-invocation: true
---

# /human-review

A launcher: the rules live in the `mbork-threads` skill, installed next to this
one. Read `../mbork-threads/SKILL.md` relative to this skill's directory, then
`human-review.md` next to it. In those files, `<skill-dir>` is the
`mbork-threads` directory.

The command itself enables the human-review workflow for this session. Then:

- if `mbork.local/human-reviews/human-review.org` does not exist, write it for the current
  change ("Writing the review file");
- if it exists, bring it up to date ("Keeping the file up to date"), every step
  of the list, in order.

An argument naming a commit, a range or a branch means reviewing existing
commits ("Reviewing existing commits"); any other arguments say what to pay
special attention to.

If those files are missing, stop and say that `mbork-threads` is not installed
next to this skill.
