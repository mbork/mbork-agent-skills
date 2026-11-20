# Blind review

Run up to 6 blind reviewers in parallel, each a different lens, then merge their findings
into one Org file that mbork answers in, through threads ("Merge", "Write the review file").
"Blind" = each agent gets only the diff (plus an optional one-line task note);
no plan, no prior findings, no other agent's output.

**Run one only when mbork asks for it** -- the `/blind-review` command, or an
explicit request: it spawns paid agents. What follows a review (fixing findings,
`--verify`, statistics) is in `blind-review-findings.md`.

Everything specific to the agent harness (model names, how to spawn agents, where settings
live) is in a separate harness file. **Before step 1, read it** (see **Harness** at the end);
the rest of this file does not depend on it.

**Hard rule — private paths are off limits.** Reviewers must neither receive nor read
anything under a private path ("Parse args & resolve the target"). Such paths hold plans and decisions the review exists to
re-derive independently; a reviewer that reads them rubber-stamps them instead of checking
them. Never quote, summarize, or paraphrase their contents into a prompt, and never hand over
a path into them. This is not negotiable, and a task note can add private paths but never
remove one; the only exception is a path mbork names after `--files`.

## 1. Parse args & resolve the target

`--verify [FILE]` is a different run, in `blind-review-findings.md`. Otherwise
`--rounds N` (default 1), `--thorough` and `--max-tier <tier>` ("Pick a cost tier") may appear
anywhere; strip them first. The rest is the target, optionally followed by a short
task note; keep the note.

**`--files <path>...`** is a target of its own: the named files as they are now, not a
change. The paths are space-delimited, like command-line arguments, and every word after
`--files` up to the next `--` option or the end is a path; quote a path with spaces in it
in double quotes. So a task note goes *before* `--files`:

    /blind-review a throw-away import script --files bin/import.js "mbork.local/old notes/plan.org"

A path may be a file, a directory or a glob, which you expand. A directory means its files,
recursively, except git-ignored ones -- untracked files included:
`git ls-files -z --cached --others --exclude-standard -- <dir>`. A glob expands the same
way, to files only. A file named directly is always reviewed, even if git ignores it. Stop
and ask mbork to list the files instead when a named directory or a glob's directory is
git-ignored itself (`git check-ignore -q <dir>` succeeds; anything under `mbork.local/`,
for one) or outside a Git repository: there is no telling which of its files he means.
Binary files are skipped; say so in the header.

**Private paths.** The union of:
0. `mbork.local`, always: the review files live there, and a reviewer that read an
   earlier review would not be blind;
1. the environment variable `BLIND_REVIEW_PRIVATE_PATHS`: a colon-separated list of
   private paths that holds for every repository on this machine -- names mbork keeps
   private everywhere, such as a notes directory (check with
   `printenv BLIND_REVIEW_PRIVATE_PATHS`; the harness file says where it is set);
2. a line `blind-review private paths: <path>, <path>, ...` in the **project
   instructions** -- whatever files the harness loads as the project's instructions at
   the start of a session (the harness file says which) -- for paths private to this
   project;
3. any paths the task note declares private.

An entry without a slash (e.g. `mbork.local`) matches a file or dir of that
name at any depth; an entry with a slash (e.g. `docs/decisions`) is relative to the repo root.

**The one exception: a path named after `--files`.** Naming it is mbork's explicit choice,
so it is reviewed even under a private path -- that path only (for a directory, its files),
nothing else private. A private path *inside* a named directory that is not itself under a
private path stays excluded: `--files src` never hands over `src/mbork.local/`.

<!-- Rationale: two sources, because the environment variable sets a per-machine default
     for every repo and the instructions line adds project-specific paths. -->

**Scratch dirs.** Create two fresh dirs with `mktemp --directory`: `$D` for the code diff,
`$M` for commit messages. Two dirs, not one, so a reviewer listing the diff's directory
finds nothing else. Write the diff to `$D/blind-review.diff` and any messages to
`$M/blind-review.messages.txt`. Pass absolute paths to reviewers.

**Git flags.** In the commands below, `$G` = `--no-ext-diff --no-color` (an external diff
driver or forced color corrupts the patch) and `$X` = `-- ':(top)'` followed by two
excludes per private path `p`:
- without a slash: `':(top,exclude,glob)**/p' ':(top,exclude,glob)**/p/**'`;
- with a slash: `':(top,exclude,glob)p' ':(top,exclude,glob)p/**'`.

| Target              | Code diff                                                         | Commit message(s)                               |
|---------------------|-------------------------------------------------------------------|-------------------------------------------------|
| none (working tree) | `git diff $G HEAD $X`, plus untracked files (below)               | none yet — skip                                 |
| commit, tag, ref    | `git show $G --diff-merges=first-parent --pretty=format: <rev>^{commit} $X` | `git log -1 --format=%B <rev>^{commit}` |
| range `A..B`        | `git diff $G A..B $X`                                             | `git log --no-color --format='%h %s%n%n%b' A..B` |
| range `A...B`       | `git diff $G A...B $X`                                            | `git log --no-color --format='%h %s%n%n%b' A..B` |
| `--files <path>...` | `git diff $G --no-index -- /dev/null <file>` per file (exit 1 is normal) | none -- skip                     |

<!-- Rationale: why the commands look like this:
     - The code diff must carry no commit or tag message: `--pretty=format:` drops the
       commit header (and keeps root commits working), `^{commit}` peels an annotated tag,
       whose message `git show` would otherwise print.
     - `--diff-merges=first-parent`: a clean merge's default combined diff is empty.
     - `A...B` diffs merge-base..B, but `git log A...B` is the symmetric difference and
       would list commits that are not in the diff; `A..B` lists exactly the right ones.
     - `:(top)` makes the pathspecs repo-relative; with plain `.`, running from a subdir
       silently narrows the diff to that subdir.
     - Two excludes per private path: with `glob` magic, `**/p` matches a file named `p`
       but not the files inside a dir named `p`; `**/p/**` matches those.
     - `--no-index` instead of `git add --intent-to-add`: no index state to restore if
       the run is interrupted.
     - `--files` as a diff from `/dev/null`: the reviewers, the `.diff` copy and the
       links into it work as for any other target, and it works on files git ignores. -->

Two additions for a working-tree target, which can both apply at once:

- **Untracked files** -- new files not yet added, which `git diff` never shows. They are
  part of the change, so always add them: list them with
  `git ls-files --others --exclude-standard -z $X` and append
  `git diff $G --no-index -- /dev/null <file>` for each (exit status 1 is normal there).
- **No commits yet** -- a fresh repository, where `git rev-parse --verify --quiet HEAD`
  fails, so there is no `HEAD` to diff against: diff the staged files with
  `git diff $G --cached $X` instead of `git diff $G HEAD $X`, and add the untracked files
  as above.

Messages go to their own file, seen by one lens only ("Spawn the reviewers"), so the other
lenses stay blind to stated intent. If the diff is empty, stop and say so. As a safety net,
check the written diff for any private path anyway (other than the paths named after
`--files`), and strip such hunks before spawning; say so in the review file's header if
you stripped anything.

## 2. Classify the change & pick lenses

Skim the diff and classify it, then run only the lenses that can find something.
Cap at 6. Say in the review file's header which lenses you ran and why.

- **Pure refactor** (no behavior change): correctness, DRY, style, generalist. Drop security
  & tests.
- **Bug fix, no new feature**: security (if input/auth touched), correctness, DRY, style,
  generalist. Drop tests.
- **New feature / behavior change** (performance-only changes included): all six.
- **Tests only**: correctness, tests, style, generalist.
- **Config / docs only**: style + generalist only.
- **Mixed or unclear**: treat as a behavior change.

For `--files`, classify what the files are, as if all of them were new: code is a new
feature, tests are tests only, config or docs are config or docs.

Agent prompts, skills, CI pipelines and build scripts count as code, not as config or docs:
they look like prose or settings but they behave like programs.

Lenses:
1. **Security** — injection, auth, secrets, unsafe input, overflow/precision (money: rounding
   direction), reentrancy (calling untrusted code before state is updated).
2. **Correctness** — logic errors, off-by-one, null/undefined, error handling, races.
3. **Test coverage & edge cases** — missing/weak tests, uncovered branches, boundary inputs.
4. **DRY & reuse** — reinvented helpers, duplication, existing lib/module ignored (check the repo).
5. **Coding style & comments** — naming, structure, project conventions, readability,
   dead code, plus **historical narrative in comments/docstrings**: prose that describes
   how the code got here rather than what it is now. Flag phrases like "used to",
   "previously", "changed to", "renamed from", "now returns X", "no longer", "moved from",
   "as of <version>", and negative-contrast wording ("does B, **not** C") where C is only
   meaningful against an older version. The diff usually shows the old side — if the
   "not C" only makes sense next to the removed code, it is history. Fix: rewrite in the
   present tense describing current behavior, or delete; *why* the design is as it is may
   stay, in the present tense.
6. **Generalist** — anything the focused lenses would miss; overall soundness. Sole owner of
   **commit message vs diff** when a messages file exists: subject claiming a change the diff
   does not contain (or silent about one it does), body contradicting the code. Check
   message format only against a convention the project itself documents (e.g. in
   CONTRIBUTING or a commit-lint config); impose none of your own. An overclaiming subject is
   often the visible end of an incomplete refactor — chase it into the diff before reporting
   it as a mere wording nit.

## 3. Pick a cost tier per lens (match cost to difficulty)

The tier ladder, lowest to highest; capability and cost both rise along it:

**cheap < average < expensive < very-expensive**

"Bump" and "lower" below mean one step along this ladder. The harness file maps each
tier to a model.

**Cap.** The highest allowed tier, from the first of these that is set:
1. `--max-tier <tier>` in the args (a one-off override);
2. the environment variable `BLIND_REVIEW_MAX_TIER` (check with
   `printenv BLIND_REVIEW_MAX_TIER`);
3. default: `expensive`.

An unknown value is an error: stop and say so rather than guess.

<!-- Rationale: the default is expensive, not very-expensive, so that a missing setting fails safe:
     on some plans the top model's usage is severely limited and one review could spend
     the whole allowance. Raise the cap per machine where the plan allows it. -->

Compute each selected lens's tier with these steps, in order:

1. **Base tier:**

   | Lens        | Base      | Rationale                            |
   |-------------|-----------|--------------------------------------|
   | Security    | expensive | high stakes, subtle                  |
   | Correctness | expensive | subtle logic                         |
   | DRY & reuse | expensive | must reason about the wider codebase |
   | Test cov.   | average   | mostly mechanical coverage gaps      |
   | Generalist  | average   | broad but shallow                    |
   | Style       | cheap     | shallow, mechanical                  |

2. **Size / risk** (changed lines in the diff); risk wins over size:
   - **high-risk** (auth, secrets, money, persisted schema or migrations, concurrency,
     untrusted input) **or large** (> ~800 lines): bump security, tests and generalist;
     bump correctness and DRY too if the logic is genuinely gnarly.
   - otherwise, **small** (< ~150 lines): lower DRY, tests and generalist.
   - otherwise: no change.
3. **Comment-heavy** (roughly 15+ added or reworded comment/docstring lines, or any
   docstring rewritten wholesale): bump style.

   <!-- Rationale: judging whether prose still matches the code, and whether it narrates history, is
        reading comprehension, not pattern matching; the cheap tier waves it through. -->

4. **`--thorough`**: bump every lens. Note in the review file's header that thorough mode
   ran.
5. **Clamp**, in this order:
   - not below `cheap`;
   - generalist not below `average` when a messages file exists (it owns message-vs-diff,
     and spotting an overclaiming subject needs more than pattern matching);
   - not above the cap. The cap wins over the generalist floor: with `--max-tier cheap`
     the generalist runs on `cheap`. Name every lens the cap lowered in the review file's
     header.

   <!-- Rationale: the cap is a budget limit the user set; the floor is a quality preference, so the
        cap wins. -->

If the harness rejects a tier's model, use the next lower tier and say so in the review file's
header.

## 4. Spawn the reviewers (one batch, parallel)

One reviewer agent per selected lens, all spawned at once and run in parallel, each on its
lens's model ("Pick a cost tier", "Harness"). Fresh agents only: a reviewer must not inherit this
conversation's context. Shared instruction plus the lens:

> You are a blind code reviewer. Read the diff at `$D/blind-review.diff` (and, only if
> needed to judge a finding, the surrounding files). Task note: `<note or "none">`.
> **Never read anything under these private paths: <list>.** If a file you want is
> there, skip it and state the finding as a hypothesis to verify instead.
> Do not run git history commands (`log`, `show`, `blame`, `reflog`) and do not list or
> read anything else in the diff's directory or other temporary dirs: judge the code as it
> is, not as its history or commit messages describe it.
> Focus on **<LENS>** — <paste the lens's full bullet text from "Classify the change",
> verbatim; for the generalist, omit the commit-message sentences when no messages file
> exists>.
> Report only real issues you are fairly confident about —
> no praise, no summary. For each: `SEVERITY` (critical/major/minor),
> `file:line`, one-line problem, one-line fix. If nothing, say "no findings".
> Severity: **critical** — loses or corrupts data, opens a security hole, or breaks the
> main use (a crash or a wrong result on the common path); **major** — wrong behavior in
> a plausible case, or a defect likely to cause bugs (a misleading interface, a missing
> check); **minor** — the rest: style, naming, readability, rare cases with harmless
> effects.

Omit the private-paths sentences when there are no private paths. For `--files`, add: "The
diff adds each file whole: review the files as they are, not a change." List the private
paths as usual, and when a named path is under one of them, add right after the list:
"Except the files in the diff: you may read those."

**Generalist only**, and only when a messages file exists: drop the git-history sentence
and append one line pointing it at `$M/blind-review.messages.txt`. Never mention `$M`, or
the message text, to any other lens — that is what keeps them blind to stated intent.
Message findings use the commit's subject in place of `file:line`.

If `--rounds N > 1`: for the remaining rounds, re-run only the **repeatable lenses** that
"Classify the change" selected: security, correctness, DRY and generalist, minus any it
dropped. Style
and tests rarely gain from repetition.

## 5. Merge

Merge only after every spawned reviewer, in every round, has reported. Then merge all
agents and rounds into ONE set of findings:
- Dedupe overlapping findings; a finding raised by >1 lens/round is higher-confidence.
- **Severity** is the reviewers', checked against the definitions in "Spawn the reviewers" when they
  disagree or one looks off; you decide, and the review file shows only your call.
- Each finding: `file:line`, problem, fix, severity, effort, the two costs of deferring
  it (risk and cost), and a recommendation.
- **Effort** is your estimate of fixing it: a coarse time bucket (`<5 min`, `~15 min`,
  `~1 h`, `half day+`) and the SLoC touched. Estimate it yourself at merge time, not in the
  reviewers: you see the deduped final fix, they see only their own. False precision helps
  nobody. Write `0` SLoC for a comment-only or deletion fix, and `unknown` when the fix
  needs a design decision first, with a half-line saying what has to be decided.
- **Deferring it** is judged on two independent counts. Getting a name or a default wrong
  is cheap today and expensive the moment it has callers — that gap is the whole point of
  both.
  - **Risk** (`DEFER_RISK`): fixed now, before this lands, is it a free change — but fixed
    later, once the code has shipped, does it break someone? Write `breaking` or `safe`,
    plus, for `breaking`, a half-line naming what breaks. Say `breaking` when the fix would
    change a public function signature or return shape, a wire or serialized format, a
    persisted schema, an external API, a published package export, or a config key someone
    already sets.
  - **Cost** (`DEFER_COST`): does fixing it later cost more than now, even when nothing
    breaks? Write `flat` or `grows`, plus, for `grows`, a half-line on why — more callers
    to update, more data to migrate, more code built on the mistake. A rename is `safe` but
    `grows` with every new caller.
- **Several fixes**: when more than one fix is reasonable and choosing is a judgement call,
  list them all, `Fix A`, `Fix B`, ..., the recommended one first, and name it in the
  recommendation (`FIX (A)`). Never several fixes for show: one obvious fix is just `Fix`.
- **Recommendation**: the keyword you would have mbork set -- `FIX` (fix it now), `LATER`
  (valid, but not now) or `WONTFIX` (not worth fixing) -- with a half-line of why. Weigh
  severity against effort: call out any critical/major finding that is a `<5 min` fix, and
  flag a minor one that turns out to be `half day+`. Every `breaking` finding gets `FIX`
  regardless of severity: a nit that is free now and a migration next month is the
  cheapest thing in the review to fix and the most expensive to skip. A `grows` finding
  leans the same way: recommend `LATER` for it only with a reason.
- **Rejected or deferred before**: list what mbork decided against in earlier reviews,

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-blind-review-rejected-batch mbork.local/blind-reviews

  (one line per `WONTFIX`/`INVALID`/`LATER` finding: file, keyword, headline, link, its
  `REASON` property). A new finding about the same problem in the same place as a
  `WONTFIX`/`INVALID` one goes to the dropped list as "rejected in `<file>` `#<id>`
  (`<keyword>`): `<reason>`" — unless the code changed in a way that undermines the reason;
  then keep it, with a line `Rejected before:` linking the old finding
  (`[[file:<file>::#<id>]]`), its reason, and why it is back. `LATER` is no rejection: keep
  the finding, with `Deferred before:` and the link. Reviewers never see earlier reviews.
- **Order** the findings by recommendation: the order is the "what to fix first" list.
  First every `FIX`, then every `LATER`, then every `WONTFIX`. Within each: by severity
  (critical, major, minor), then by effort, smallest first; within `FIX` and `LATER`, a
  `breaking` finding goes ahead of the others of its severity, and a `grows` one next.
- Move anything speculative or contradicted by another agent to the dropped list, with the
  reason, so a suppressed real bug stays visible as text, not just as a number.
- Count per lens: raw findings, kept, dropped.

## 6. Write the review file

Threads and entries follow this skill's thread rules; read `threads.md` first.
`mbork-blind-review.el` holds the lint and state check below, and mbork's commands for
reading a review, on `C-c r`.

**Files**, in `mbork.local/blind-reviews/` (create the dir if needed), all sharing one
`<name>` = `blind-review-<YYYY-MM-DD>-<HHMM>-<target-slug>`, the time from
`date +%Y-%m-%d-%H%M` -- the prefix says what the file is wherever its name turns up:
- `<name>.org` — the review: `cp --no-clobber` this skill's `blind-review.template.org`,
  then fill it in place (the lint reports a missing section);
- `<name>.diff` — a copy of `$D/blind-review.diff`, exactly what the reviewers saw (a later
  run adds its own, below);
- `<name>.raw.txt` — every reviewer's report, verbatim, each under a line naming its lens,
  tier and round, so the dedup can be checked when a count looks suspicious.

`<target-slug>`: `wt-<short HEAD>` for the working tree, `<short hash>` for a commit,
`<short A>-<short B>` for a range, `files-<slug of the first path's base name>` for
`--files`.

**A later run on the same work goes into the same file.** Before writing, look for an
earlier review of it: a file in `mbork.local/blind-reviews/` with the same `<target-slug>`
(add the run to it without asking), or else the newest review that is not settled (ask
mbork whether this run follows up on it, unless his request says). Run `<k>` of a file --
not to be confused with `--rounds`, the repeats within one run -- then:
- writes its diff and raw reports next to the earlier ones, as `<name>-run-<k>.diff` and
  `<name>-run-<k>.raw.txt`; nothing earlier is replaced, and `<name>` stays the first run's;
- adds a header line for itself: its date, target, base, diff and raw links, lenses and
  options;
- appends its new findings at the end of `* Findings`, in the order of "Merge" among
  themselves, numbered on from the highest `CUSTOM_ID` in the file (`f<N>` continues
  across runs and never restarts), each with a `RUN` property; earlier findings keep their
  places, which mbork may already have read;
- does not repeat a finding an earlier run raised: it updates that finding's `RAISED`
  instead and adds `Raised again in run <k>.` to its body; one already `FIXED`, `ACCEPTED`
  or rejected comes back only as "Merge" says for rejected findings, linked to the old one;
- adds its rows to `* Counts`, with the run in a column of its own.

**The header** is a definition list at the very top, so that the run's options are the
first thing mbork reads: the target and its base (below), the lenses with their tiers, the
cap and the lenses it lowered, the number of rounds, whether thorough mode ran, what was
stripped, why these lenses were chosen, and the links to `<name>.diff` and
`<name>.raw.txt`. Its `Lenses` entry names lenses by tag (`dry`) with the tier in
parentheses: the statistics read it.

**Base**, in the header: what the diff applies to — `HEAD`, a commit's first parent, or `A`
(`A...B`: the merge base). For a commit or range, if `git diff $G --quiet <last commit> $X`
fails, the header says the working tree differs and the `As reviewed:` links are reliable.
For `--files` there is no base: the header lists the named paths instead.

<!-- Rationale: the patch makes the review a record: links into it show the code as
     reviewed. -->

**Each finding** is a level-2 headline under `* Findings`, in the order of "Merge":
- keyword `TODO`; priority `[#A]` critical, `[#B]` major, `[#C]` minor; the headline is the
  problem in a short phrase, at most ~40 characters, so that it reads at a glance and the
  tags keep their distance (the body has room for the detail); tags are the lenses that raised it (`security`, `correctness`, `tests`,
  `dry`, `style`, `generalist`), plus `breaking` and `grows` for those costs of deferring;
- directly below the headline, a property drawer (Org reads it nowhere else): `CUSTOM_ID`
  (`f1`, `f2`, ... in file order; links from other files use it, and it never changes once
  written), `Effort` as an Org duration (`0:05`, `0:15`, `1:00`, `4:00` for the four
  buckets; omit it for `unknown`), `SLOC`, `DEFER_RISK`, `DEFER_COST`, `RAISED` (how many
  lenses and rounds);
- below the drawer, a link to the working tree and, on the next line, `As reviewed:` and a
  link into `<name>.diff`. Both follow the link rules of `threads.md`: search strings that occur
  exactly once (in the diff, a hunk header or an added line usually is). A commit-message
  finding has no links;
- an Org definition list: `- Problem ::` and `- Fix ::` (or `- Fix A ::`, `- Fix B ::`,
  ...), a sentence or two each, then
  `- *Recommendation* ::` -- the term in bold, so it stands out -- with its keyword and
  reason. Lines added later (`Fixed`, `Verified`, `Backlog`, ...) go below the list.

A question you have is a `TO-MBORK` thread under what it is about -- a finding, or any other
headline (`threads.md`). `* Dropped`
lists the dropped findings, one line each with the lens and the reason; `* Counts` is the
per-lens table, the one table in the file.

**Format, then lint** after writing, and fix every error in what you wrote:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-discussion-format-batch mbork.local/blind-reviews/<name>.org
    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-blind-review-lint-batch mbork.local/blind-reviews/<name>.org

**In chat**, three lines and nothing else -- never the findings themselves, not even their
headlines; they live in the file, and a chat copy would drift:

    **Blind review:** mbork.local/blind-reviews/<name>.org
    **Run:** <wt | hash | A..B> vs <base>; lenses correctness, dry, style; cap expensive
      (lowered: none); rounds 1; thorough no
    **Findings:** 7 (critical 0, major 3, minor 4); recommended FIX 4, LATER 2, WONTFIX 1;
      dropped 3


## Harness

Everything specific to an agent runner lives in `harness/<name>.md`, in this skill, one
file per runner; its title names the runner. Pick the file:
1. `harness/$BLIND_REVIEW_HARNESS.md` if that environment variable is set;
2. otherwise the file for the runner you know you are running in.

If no file matches, stop and say so; never guess model names or spawning mechanics.

Each harness file must define:
- **Tiers -> models:** the model for each of `cheap`, `average`, `expensive`,
  `very-expensive`.
- **Spawning:** how to start fresh agents (no inherited conversation) in parallel, each on
  a given model.
- **Waiting:** how to tell that every spawned agent has reported.
- **Project instructions:** which files the runner loads as a project's instructions.
- **Settings:** where the user sets the environment variables this skill reads.

To port the skill to another runner, add a file that defines all five; do not edit the
rest of this file.
