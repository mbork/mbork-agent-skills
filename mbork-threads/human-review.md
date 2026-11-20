# Human review

**Opt-in.** Apply this workflow only where it is enabled explicitly: a line in
the repo's `CLAUDE.local.md` ("This repo uses the `human-review` workflow"), or
mbork saying so during the session. Without that, present commits the usual way
and write no `human-review.org`.

mbork reviews claude's work before committing it, staging reviewed hunks in
Magit, and talks to claude through threads in
`mbork.local/human-reviews/human-review.org`.
The threads follow this skill's thread rules (`threads.md`); this file adds
what is specific to reviewing a commit. Archiving a finished review is in
`human-review-archive.md`. The same file also serves mbork reviewing commits
that already exist -- a teammate's branch, say (see "Reviewing existing
commits").

"Human" because the reviewer is mbork: `/code-review` and `/blind-review` are
the ones claude and its agents run, and an unqualified "review" in a repo that
uses this workflow would name all three.

## The index is the record

**Staged means reviewed, unstaged means not yet**, so a commit means fully
reviewed. The git index is the record of review state; `human-review.org` is a
reading order and a scratchpad, never a second record.

- **Never edit a file mbork is mid-review on without saying explicitly which
  files you touched**, so he can unstage and re-read them. An edit to an
  already-staged region silently marks unreviewed code as reviewed.
- **The lock-file rule of `threads.md` applies:** check
  `ls -a mbork.local/human-reviews/ | rg '^\.?#'` before every read and every
  edit of `human-review.org`.

## Writing the review file

Present **one commit's worth at a time**: when the work splits into several
commits, bring the file up to date for the first and stop until mbork has
committed it, unless he asks for all of them in one go.

When presenting a commit's worth of work, write
`mbork.local/human-reviews/human-review.org`, next to the archives of earlier
reviews, so that archiving it is a rename and its links never change. **If the
file already exists, stop and ask:** an earlier review is unfinished or was
never archived, and overwriting it destroys threads and progress that live
nowhere else. Otherwise create the directory if needed and copy this skill's
template with
`cp --no-clobber <skill-dir>/human-review.template.org mbork.local/human-reviews/human-review.org`
and fill it in place -- never retype it, which drops sections; the lint reports
a missing one.

The file has, in this order:

- **The header** -- what is reviewed (against which base, to be committed or
  amended into what; or the `Target:` of existing commits), the files, and a
  `Size:` line: lines added and removed in code, in comments and docstrings,
  and in tests, e.g. `Size: code +120/-40, comments +35/-10, tests +80/-0`.
  Code plus comments and tests come from `git diff --numstat`, split by path
  by the project's test layout; the comment share is your count from the diff
  (subtract it from the code), prefixed with `~` when estimated.
- **`* How this file works`** -- the legend, as the template has it: what the
  two TODO sequences and the thread keywords mean, for mbork and for a later
  reader of the *archived* file (see "The legend in the file" in `threads.md`).
  Never the rules.
- **`* Commit message`** -- the proposed message, in an example block. It lives
  here, and changes whenever the change does: a message that has stopped
  matching the diff is worse than none. Never put it in chat, not even its
  subject: a partial copy reads as the whole message. Its form follows the
  project: what its instructions (the files the harness loads as the
  project's instructions) say about commit messages, and failing that, the
  style of its recent `git log` -- subject length and form, prefixes, body
  wrapping. The skill imposes no rules of its own, and relies on no other
  skill's.
- **`* Reading order`** -- one level-2 `TODO` item per part of the change: core
  first, then its consumers, then tests. Each item has a link, a `Scope:` line
  and a line on what to check (below).
- **`* Changed since <the last round>`** -- only once mbork has started reading;
  see "Keeping the file up to date".
- **`* General discussion`** -- only what spans the whole change, such as the
  commit message or a design-wide question.
- **`* Checks`** -- the project's lint, type-check and test commands, each with
  its result: claude's evidence, already run.
- **`* Test plan`** -- when the change is user-visible: level-2 `TODO` steps for
  mbork to carry out, each saying what to do and what should happen. A sibling
  of `* Checks`, not part of it. A step needs no link or `Scope:`, may hold
  threads, and counts in the state check.
- **`* Org setup`** -- at the bottom: `#+STARTUP: content`, the thread keywords
  and the reading-order sequence `#+TODO: TODO(t) | DONE(d)`. That sequence
  tracks *reading* progress only; the index stays the record of review.

### Items: links and `Scope:` lines

**Links use search strings, not line numbers** -- they survive staging -- and
follow the link rules of `threads.md`. **Below an item's link, a `Scope:` line**
says what the item covers, and it **always carries a line range, names or
not**. Where the hunks are whole definitions, name them *and* give the range:
`~evict~ (24-41)`. Where names do not delimit it (`package.json`, a block of
constants, part of a function), the range alone carries it. Several disjoint
spans get several ranges. The dash in a range is the ASCII hyphen-minus
(U+002D), never an en dash: the Elisp reads only the former, and the lint
flags the latter.

Both, always, because each fixes the other's failure: a name survives an edit
but never says *how much* of the file the item means, and a range says exactly
how much but rots the moment anything above it moves. Together they
self-check: when the range no longer contains the name, the reader sees the rot
instead of silently reading the wrong lines. Line numbers are those of the
**working tree** mbork will open, not of the diff.

### Threads in the review file

A thread may go under any headline of the file (`threads.md`): under
what it is about. **A question about one specific change belongs under its
reading-order item**, as a level-3 thread, so it sits where mbork met it and
inherits the item's link:

```org
** TODO ~evict~
   [[file:../../src/cache.js::function evict]]
   Scope: ~evict~ (24-41)
   Eviction drops the oldest entry, not the least recently used one.

*** TO-CLAUDE why the oldest and not the least recently used?
- mbork [2026-09-19 Fri 11:40] ...
```

Likewise a question about a test-plan step goes under that step, one
about a check under `* Checks`, one about the commit message under
`* Commit message`, and one about the whole change under
`* General discussion`. Questions anywhere are found by the same keyword
search, so nothing is lost by scattering them; when mbork asks a question,
the Elisp puts it under the headline at point.

**Link a change that comes from a blind-review finding to the finding**, on its
own line in the item or `Changed since` entry: `From blind review:
[[file:../blind-reviews/<name>.org::#f3]]` -- by `CUSTOM_ID`, which never changes,
and which the lint checks.

## Keeping the file up to date

Bring the file up to date after every round of fixes (a blind review's
included), whenever mbork asks, and before presenting the next commit. Against
the current diff -- staged, unstaged and untracked -- go through, in order:

1. **Reading order**, item by item, by whether mbork has *seen* it: an item is
   seen when it is `DONE`, holds a thread with an entry of his, or has a staged
   hunk in one of its files.
   - Rewrite unseen items in place: `Scope:` line, position, or the item itself
     when it no longer applies.
   - Leave seen items as they are, and list their new hunks, linked, under
     `* Changed since <the last round>`.
   - Code no item covers becomes a new `TODO` item, not a `Changed since` entry.
   - Before mbork's first read nothing is seen, so the reading order is rewritten
     whole and the file has no `Changed since` section.

   The signals can only err towards "seen", which costs a log entry instead of
   a rewrite; the opposite error would hide a change in code he has already
   read.
2. **`Scope:` lines** -- every range still contains its names.
3. **Commit message** -- reread it against the whole diff: does the subject
   claim exactly what the diff does, and does the body still match?
4. **Test plan** -- steps for new user-visible behavior; drop the ones that no
   longer apply.
5. **Checks** -- run them again and update their results; update the header's
   `Size:` line too.
6. **Lint and state** (below), and report what is outstanding.

In chat, one line of counts and nothing of the file's content (its path never
changes, so it is not named):

    **Human review:** 2 items new, 1 changed; 3 threads answered; checks pass

## Reviewing existing commits

mbork may review commits that already exist, his teammates' or anyone's, with
the same file. Then:

- **The target** is a commit, a range `A..B` or a branch (as `A..B` against
  where it forked), named by mbork. **It must be checked out**, by mbork, in
  this repository or a `git worktree` he names: the links point into the
  working tree. If `HEAD` is not the target's last commit, or the working tree
  differs from it, stop and say so.
- **The header** says `Target: ~<A>..<B>~` (or `~<commit>~`) instead of what
  is to be committed; the lint reads the changed files from it.
- **No `* Commit message` section**: there is nothing to commit. Everything
  else is as above -- reading order, threads, checks, test plan.
- **The index is no record here**: nothing is staged, so `DONE` on the items
  is the only reading progress.
- **Threads stay private.** Turning them into comments for the author is
  mbork's, by hand.
- **Archiving** is as in `human-review-archive.md`, named after the target's
  last commit.

## Checks

**The shape rules are enforced by a lint.** Run it after every write to
`human-review.org` and before reporting:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-human-review-lint-batch mbork.local/human-reviews/human-review.org

It includes the checks of `threads.md`. Exit 1 means errors: fix every one in
your own entries, links and `Scope:` lines; an error in one of mbork's entries
is a state slip to report, never something to fix. Warnings are yours to fix
when the item is yours, and to mention otherwise; besides a `Scope:` name that
is no longer inside its range, they flag a changed file no item links to, and a
changed file modified after `human-review.org` was last written -- both signs
that the file needs bringing up to date.

**The state check** lists what is outstanding: threads in `TO-CLAUDE` or
`AGREED`, threads whose last entry is mbork's whatever their keyword, and
reading-order items and test steps still in `TODO`:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-human-review-state-batch mbork.local/human-reviews/human-review.org

Before presenting the next commit, report any thread still in `TO-CLAUDE` or
`AGREED`.

## Odds and ends

- `human-review.org` is **not versioned while the review is live** -- it churns
  too fast to version usefully; it becomes a record when archived.
- A question that turns out to be a finding is saved where the project keeps
  such work -- its instructions say where (a TODO file, an issue tracker); if
  they don't, ask mbork each time. Never leave it only in the review file: that
  is archived per commit, so a finding left in it is filed under a commit
  nobody will re-read looking for open work.
