# Harness: Claude Code

- **Tiers -> models** (`model:` alias of the `Agent` tool): `cheap` = `haiku`,
  `average` = `sonnet`, `expensive` = `opus`, `very-expensive` = `fable`.
- **Spawning:** one `Agent` call per lens, all in a single message,
  `run_in_background: true`, `subagent_type: general-purpose`. Never
  `subagent_type: fork`: a fork inherits this conversation.
- **Waiting:** each background agent's result arrives as a task notification; the merge
  waits until a notification has arrived for every spawned agent.
- **Skills directory** (where the skills are installed, for loading the
  Elisp in Emacs): `~/.claude/skills/`.
- **Project instructions** (for the private-paths line): whatever Claude Code
  loads as the project's memory at the start of a session.
- **Settings:** environment variables (`BLIND_REVIEW_MAX_TIER`,
  `BLIND_REVIEW_PRIVATE_PATHS`) go in the `env` object of `~/.claude/settings.json`, e.g.
  `"env": {"BLIND_REVIEW_MAX_TIER": "very-expensive"}` on a plan with ample `fable` usage.
