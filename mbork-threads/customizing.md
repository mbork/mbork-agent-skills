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

## Another code editor

The Elisp is two things at once, and moving to another editor means
rewriting both:

- **The user's commands**, on `C-c r` (`mbork-discussion-dispatch`,
  bound at the end of `mbork-discussion.el`): replying, closing,
  agreeing, asking, walking threads, items and findings, the hand-off
  that copies `/ping-pong <file>`, visiting reviews. `C-c r ?` and
  `mbork-threads.el` describe them; each workflow registers its own
  columns in `mbork-discussion-workflows`.
- **The batch commands the agent runs**, as `emacs --batch -l
  <skill-dir>/mbork-threads.el -f <command> <args>`. A rewrite must
  keep their output and exit codes (0 clean, 1 errors or something
  waiting, 2 the file has unsaved changes in an editor), since the
  prose relies on them:
  - `mbork-discussion-lint-batch`, `mbork-discussion-state-batch`,
    `mbork-discussion-live-batch`, `mbork-discussion-format-batch`;
  - `mbork-human-review-lint-batch`, `mbork-human-review-state-batch`,
    `mbork-human-review-untouched-batch`,
    `mbork-human-review-archive-names-batch`;
  - `mbork-blind-review-lint-batch`, `mbork-blind-review-state-batch`,
    `mbork-blind-review-rejected-batch`,
    `mbork-blind-review-stats-batch`.

  Their docstrings say exactly what each checks or changes. Every
  place that calls them: `rg -n 'emacs --batch'` in this directory.
- **The lock-file rule** (`threads.md`) checks for Emacs's lock files
  (`.#<file>`) and autosave files (`#<file>#`); another editor marks
  unsaved changes differently, and both the rule and
  `mbork-discussion--locked-p` must follow.
- **The file format** stays Org: the keywords, `#+TODO:` lines,
  properties and links are what both sides read. An editor without Org
  support needs at least the `#+TODO:` keywords and `file:` links with
  search strings.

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
  task notifications appear only in `harness/claude.md`; anything of
  the kind found elsewhere is a bug to move there.
