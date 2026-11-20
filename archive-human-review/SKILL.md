---
name: archive-human-review
description: >
  Archive mbork.local/human-reviews/human-review.org as a record once its commit has
  landed, and keep archive names in step with rewritten commits.  A launcher
  for the mbork-threads skill.  Use on /archive-human-review.
disable-model-invocation: true
---

# /archive-human-review

A launcher: the rules live in the `mbork-threads` skill, installed next to this
one. Read `../mbork-threads/SKILL.md` relative to this skill's directory, then
`human-review-archive.md` next to it, and archive `mbork.local/human-reviews/human-review.org`
as it says -- the state check first, and nothing archived while anything is
outstanding. In those files, `<skill-dir>` is the `mbork-threads` directory.

The command itself is mbork's request to archive, which the skill otherwise
only offers.

If those files are missing, stop and say that `mbork-threads` is not installed
next to this skill.
