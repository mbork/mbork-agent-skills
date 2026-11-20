# Customizing the skills

Read this file only when asked to adapt the skills to another user,
another code editor, or another harness or agent. It lists what is
specific to each and where it lives; it changes nothing by itself.
"The skills" are `mbork-threads` and its launchers (`ping-pong`,
`discuss`, `human-review`, `archive-human-review`, `blind-review`),
installed next to it.

## Another user

- **Names.** The user is "mbork", the agent "claude": in the Elisp
  (`mbork-discussion-user-name`, `mbork-discussion-peer-name`), in the
  entry prefixes they produce (`- mbork [...]`), in the prose of every
  `.md` file here and in the launchers, and in the skills'
  descriptions.
- **Keywords.** `TO-CLAUDE` and `TO-MBORK` carry the names too:
  `mbork-discussion-thread-keywords`, the `#+TODO:` lines of the three
  templates and of `threads.md`, and the prose. Existing discussion
  files keep their old keywords: rename the keywords in them as well,
  or they fail the lint.
- **The private directory**, `mbork.local/`:
  `mbork-discussion-private-dir`, plus the paths spelled out in the
  prose (`threads.md` says to grep for them), in the launchers and in
  the description in `SKILL.md`. It must stay out of version control
  (git-ignored).
- **The `mbork-` prefix** of the Elisp files, functions and variables
  is only a namespace; renaming it is optional and touches every `.el`
  file and every batch command in the `.md` files.
- **Preferences** baked into the prose: Org, not Markdown, in entries;
  RCS (`rcs-ci`) for settled records; the commit-message length
  (`mbork-human-review-max-subject-length`); the tags column
  (`mbork-discussion-tags-column`); the human review being opt-in per
  repository (`human-review.md`).
- **Settings** a user makes, not the skills:
  `BLIND_REVIEW_PRIVATE_PATHS`, `BLIND_REVIEW_MAX_TIER` and
  `BLIND_REVIEW_HARNESS` (`blind-review.md`).

**Renaming with `sed`.** Every lowercase `mbork` and `claude` in the
six skill directories, outside `harness/`, is the user's or the
agent's name or derived from it (`mbork-threads`, `mbork.local`,
`to-claude`), so a blind replacement is safe. The new name must be
lowercase letters only, since entries are matched by
`- <letters> [`. From the directory holding the skills, with `<new>`
the new name:

    rg --files-with-matches --null --glob '!**/harness/**' mbork \
       mbork-threads ping-pong discuss human-review \
       archive-human-review blind-review \
      | xargs --null sed --in-place 's/mbork/<new>/g'
    find mbork-threads -depth -name '*mbork*' \
         -execdir rename mbork <new> {} +

The second command renames the files and the directory, which the
Elisp and the launchers name. The same two for `claude` (with the
directory's new name) change the agent's name. Not covered, by
design:

- **Uppercase**: `TO-CLAUDE` and `TO-MBORK` stay, as do "Claude Code"
  and `CLAUDE.md`.
- **`harness/`**: its files describe a harness, not a name, and hold
  its paths (`~/.claude/...`).
- **Existing files**: discussion files keep `- mbork [...]` entries,
  which the lint and the state check then no longer take for the
  user's; run the same `sed` on them. Rename each repository's private
  directory and its git-ignore entry as well.
- **Pronouns**: the prose calls the user "he".

## Another code editor

The Elisp is two things at once, and moving to another editor means
rewriting both:

- **The user's commands**, on `C-c r` (`mbork-discussion-dispatch`,
  bound at the end of `mbork-discussion.el`): replying, closing,
  agreeing, asking, walking threads, items and findings, the hand-off
  that copies `/ping-pong <file>`, visiting reviews. `C-c r ?` and
  `mbork-threads.el` describe them; each workflow registers its own
  columns in `mbork-discussion-workflows`.
- **The batch commands the agent runs**: see "The batch commands"
  below.
- **The lock-file rule** (`threads.md`) checks for Emacs's lock files
  (`.#<file>`) and autosave files (`#<file>#`); another editor marks
  unsaved changes differently, and both the rule and
  `mbork-discussion--locked-p` must follow.
- **The file format** stays Org: the keywords, `#+TODO:` lines,
  properties and links are what both sides read. An editor without Org
  support needs at least the `#+TODO:` keywords and `file:` links with
  search strings.

### The batch commands

The agent runs them as `emacs --batch -l <skill-dir>/mbork-threads.el
-f <command> <args>`; every place that does: `rg -n 'emacs --batch'`
in this directory. A rewrite must keep their arguments, output and
exit codes, since the prose relies on them; their docstrings, and the
rules in the `.md` files the checks enforce, are the full spec.

**Shared conventions.** A finding is one line on stdout,
`<file>:<line>: <severity>: <message>`, severity `error`, `warning` or
`info`; with no findings, the command prints its clear message
instead. A command marked "locked: 2" below first checks the file for
unsaved changes in an editor (the lock-file rule) and, if it has any,
prints `<file>: <message>`, checks nothing and exits 2.

| Command | Argument | Does | Clear message | Exit |
|---------|----------|------|---------------|------|
| `mbork-discussion-lint-batch` | file | Lints any discussion file: sections, `#+TODO:` setup, entries (shape, blank lines, stamps, indentation), links (each search string matches exactly once), tag alignment | `Lint: clean` | 1 on an error, else 0; locked: 2 |
| `mbork-discussion-state-batch` | file | Lists unsettled threads: those in `TO-CLAUDE` or `AGREED`, and those whose last entry is the user's, whatever their keyword | `Threads: all settled` | 1 on any, else 0; locked: 2 |
| `mbork-discussion-live-batch` | dir | The same over every discussion file under the dir, plus whatever each file's workflow says waits on the agent; files with unsaved changes are skipped and named | `Threads: all settled` | 1 on any, else 0 |
| `mbork-discussion-format-batch` | file | Changes the file in place, only as its docstring lists (today: aligns headline tags); prints how many headlines changed | -- | 0; locked: 2 |
| `mbork-human-review-lint-batch` | file | The shared lint plus the human review's sections, items, `Scope:` lines and coverage of the diff | `Lint: clean` | 1 on an error, else 0; locked: 2 |
| `mbork-human-review-state-batch` | file | Lists what blocks archiving | `Clear to archive` | 1 on any, else 0; locked: 2 |
| `mbork-human-review-untouched-batch` | file | Lists every sign that the user worked on the file: an item or step out of `TODO`, an entry of his, a thread out of `TO-MBORK` | `Untouched` | 0 untouched, else 1; locked: 2 |
| `mbork-human-review-archive-names-batch` | dir [`--apply`] | Checks that archive names carry their commit's current time and a reachable hash, tracing rewritten commits; with `--apply`, renames the file and its `RCS/<name>,v`, all or nothing | `Archive names: all current` | 1 on any finding (with `--apply`: anything left unresolved), else 0 |
| `mbork-blind-review-lint-batch` | file | The shared lint plus `Findings` and `Counts` sections and each finding's shape (`FILED` needs a `Backlog` line) | `Lint: clean` | 1 on an error, else 0; locked: 2 |
| `mbork-blind-review-state-batch` | file | Lists unsettled threads and findings undecided, to fix, or to accept | `Settled` | 1 on any, else 0; locked: 2 |
| `mbork-blind-review-rejected-batch` | dir | One line per `WONTFIX`, `INVALID`, `LATER` or `FILED` finding in every review: file, line, keyword, headline, first link, `REASON` | -- | 0 |
| `mbork-blind-review-stats-batch` | dir | An Org table per lens and tier: fixed (`ACCEPTED`), wontfix, invalid, later, undecided, share of decided findings that were `INVALID` | -- | 0 |

## Another harness or agent

- **Blind reviews** keep everything harness-specific in
  `harness/<name>.md`: add one that defines the five entries listed in
  `blind-review.md`, "Harness", and select it with
  `BLIND_REVIEW_HARNESS` if the agent cannot tell which it runs in.
- **The launchers** are Claude Code slash commands: their frontmatter
  (`disable-model-invocation`, `argument-hint`) and `user-invocable:
  false` in `SKILL.md` are Claude Code's. Another harness needs its
  own way to start each of them by name only.
- **`<skill-dir>`** relies on Claude Code stating the skill's
  directory when it loads (`SKILL.md`); elsewhere, say how the agent
  finds it.
- **The hand-off** is the string `/ping-pong`
  (`mbork-discussion-hand-off`), which Claude Code runs only at the
  start of a message (`threads.md`); change both for a harness whose
  commands look or behave differently.
- **The agent's name** in entries and keywords is "claude": see
  "Another user", since the agent is the other participant.
- **Agent-specific prose**: the `Agent` tool, background agents and
  task notifications appear only in Claude Code's file in `harness/`;
  anything of
  the kind found elsewhere is a bug to move there.
