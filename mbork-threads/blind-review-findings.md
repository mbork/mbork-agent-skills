# Blind-review findings

What happens to a blind review's findings after the run (`blind-review.md`):
fixing them, settling the file, checking fixes, and statistics over many reviews.
The review file follows this skill's thread rules (`threads.md`) like any
discussion file.

## Deciding and fixing

mbork decides each finding by its keyword, and only he sets these: `FIX` (fix it),
`WONTFIX`, `INVALID`, `LATER` (valid, not now), and `ACCEPTED` (your fix is fine).
The reason for a decision, if he gives one, is the finding's `REASON` property -- not a thread, where an entry plus a
closed thread would be a state slip.

**Fix only `FIX` findings** -- never a `TODO` one unasked, whatever its
recommendation -- and one commit's worth at a time (`threads.md`). A finding with
several fixes (`Fix A`, `Fix B`, ...) gets the one its `CHOICE` property names, which
mbork's `C-c r f` sets; with no `CHOICE`, ask in a thread rather than guess. A thread is
also where he says that none of them will do. A `FIX` finding waits on you like a `TO-CLAUDE` thread, so
`/ping-pong` covers it (`threads.md`). When you have fixed it, set it to `FIXED` and
add a line at the end of its body, `Fixed <timestamp>: <files touched>`, with the timestamp
taken as `threads.md` says. `FIXED` is not done: it waits on mbork, who sets
`ACCEPTED` when the fix is fine, or `FIX` again, with a thread saying why, when it is
not. If the fix moved the code its working-tree link points
at, repoint the link; the `As reviewed:` link stays as it is.

**When the reviewed code is already committed**, a fix can become a new commit, a
`fixup!` commit for `git rebase --autosquash`, or an amend; which one varies per repo.
Follow the project's instructions; if they say nothing, ask mbork before the first fix of
this review, and record his answer in the review file's header as `- Fixes go in ::
<new commits | fixup! commits | amends>`. Ask again for every other review: the answer
belongs to one review file, never carried over from another, nor from earlier in the
session.

**A `LATER` finding waits on you too**, until it is in the project's backlog:
file it where the project keeps deferred work -- its instructions say where (a
TODO file, an issue tracker); if they don't, ask mbork, each time -- then set it
to `FILED` and add a line at the end of its body, `Backlog <timestamp>:
<where>` (the lint checks that a `FILED` finding has one). The review file is
a record, not a backlog: nobody re-reads it looking for open work.

**In a repo that uses the human-review workflow**, a fix is a change like any
other: once a commit's worth of findings is fixed, bring
`mbork.local/human-reviews/human-review.org` up to date (`human-review.md`,
"Keeping the file up to date") -- reading order, commit message, checks -- and
link each change to its finding (`From blind review:`).

## Settling

A review is settled when

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-blind-review-state-batch mbork.local/blind-reviews/<name>.org

exits 0 -- no finding in `TODO`, `FIX`, `FIXED` (every fix accepted) or `LATER` (every
deferred one filed), no thread waiting. Only then check the three
files in, each with `<skill-dir>/rcs-ci '<file>' '<message>'`: from then on they are a
record.

## Verify fixes (`/blind-review --verify [FILE]`)

A check that `FIXED` findings are fixed. Not blind, on purpose: each checker is told what
was wrong and what was claimed.

- `FILE` is a review file; default: the newest in `mbork.local/blind-reviews/`.
- Take every `FIXED` finding with no `Verified` line after its last `Fixed` line.
- Spawn one fresh agent per finding, all at once (the harness file of
  `blind-review.md`), at tier `average` (the cap applies). Give it: the finding's
  headline, problem and fix, its working-tree link, the files the `Fixed` line names,
  and this task: "Is this fixed in the current code? Did the fix break anything next
  to it? Answer `fixed`, `partly` or `not fixed`, and one line why." The
  private-paths rule holds as in `blind-review.md`, "Spawn the reviewers".
- Wait for all, then record each verdict at the end of its finding's body:
  `Verified <timestamp> (<tier>): <verdict> -- <why>`. A `partly` or `not fixed` finding goes
  back to `FIX`: mbork already decided it should be fixed. Then lint the file.
- In chat: the counts per verdict, nothing else.

## Statistics

When mbork asks how useful the lenses are, run

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-blind-review-stats-batch mbork.local/blind-reviews

and show the table it prints: per lens and tier, how many findings ended `ACCEPTED`,
`WONTFIX`, `INVALID` or deferred (`LATER` or `FILED`), or are open (`TODO`, `FIX` or
`FIXED`), and the share of decided ones that were `INVALID`. A lens whose findings are
mostly `INVALID` at one tier is a candidate for a higher base tier (`blind-review.md`,
"Pick a cost tier") -- or for dropping, if it stays noisy there too.
