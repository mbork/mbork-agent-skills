# Discussions

A discussion file is a discussion about any topic that is worth a written
record: a plan before implementing it, a design note, a draft under review, a
set of open questions about some code. The content and the questions about it
live in one file; the threads follow this skill's thread rules
(`threads.md`).

## Starting one

When mbork asks to discuss something in a file, or to put a plan, a design or a
draft "into a discussion":

- **Where:** `mbork.local/discussions/<topic-slug>.org` -- the slug lowercase
  letters, digits and dashes. If the file already exists, it is the same
  discussion: take your turn in it (`threads.md`) instead of writing a new one.
- **How:** `cp --no-clobber` this skill's `discussion.template.org` to the
  file, then fill it in place -- never retype it, which drops sections. One or two sentences on
  what the discussion should settle, then the content in sections, one headline
  per step, part or question area.
- **Your questions** go in as `TO-MBORK` threads under the section they are
  about; a question about the whole topic goes under `* General discussion`.
- **Lint** it after writing, and after every later write:

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-discussion-lint-batch '<file>'

## Content and threads

- **The content is a draft until the threads settle it.** When a thread changes
  what the content should say, update the section itself and say so in your
  entry, naming what changed; a settled plan should read as the plan, not as a
  list of corrections.
- **Edit only your own content.** Text mbork wrote outside the threads is his:
  propose a change in a thread rather than making it.
- **Links** into code go on the line below a thread's headline, as `threads.md`
  says; prose about the content needs none.

## Settling

A discussion is settled when `mbork-discussion-state-batch` on it exits 0: no
thread waiting on either side. Then say so, and offer to check the file in with
`<skill-dir>/rcs-ci '<file>' '<message>'` (RCS, keeping it locked and editable):
from then on it is a record of what was decided and why. Never delete a settled
discussion; one that is reopened later simply gets new threads.
