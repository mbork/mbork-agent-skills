# Threads

A discussion file is an Org file in which mbork and claude talk through
*threads*. Workflows built on it (a generic discussion, a human review, a blind
review) decide what the file is for, where it lives and what other sections it
has; this file is the rules for the threads themselves, which are the same
everywhere.

Discussion files live in **`mbork.local/`** at the repository root, always
(never in a subdirectory, never outside the repository): mbork's
private directory, never committed, holding reviews, notes and anything else
that is his and this machine's. The Elisp reads the name from
the constant `mbork-discussion-private-dir`; the text spells it out literally,
so a rename means changing that constant and grepping these files.

`mbork-discussion.el` holds the thread commands mbork uses (reply, close,
hand-off), the entry and link lint, the thread state check, and the menu on
`C-c r`; each workflow's Elisp registers its own checks and menu columns there.

## Shape of a thread

A thread is a heading with a state keyword, an optional link to the code on
the line below, and appended entries:

```org
** TO-CLAUDE why evict the oldest entry?
   [[file:../../src/cache.js::function evict]]
- mbork [2026-09-19 Fri 11:02] Why not evict the least recently used one?

- claude [2026-09-19 Fri 11:15] No entry is read twice here, so the oldest and
  the least recently used are the same; tracking reads would cost a write per hit.

- mbork [2026-09-19 Fri 11:40] What about the warm-up phase?
```

Questions are threads in the file -- not long chat prompts, and not comments
in the source (answering those would mean editing a file the user may be
staging).

**The stamp is a full inactive Org timestamp** — `[2026-09-19 Fri 11:02]`:
date, day name and time, in square brackets so it stays inactive and out of the
agenda. **Run `LC_ALL=C date '+[%Y-%m-%d %a %H:%M]'` to get it —
never guess it.** The thread is a record of who said what and when; a timestamp
from your head is a fabricated one, and it is the only field in the file nobody
can verify by reading the code.

**Exactly one blank line separates consecutive turns** — entries that touch
read as one person's paragraph, and two blank lines read as a break in the
conversation. One, never two, never none.

An entry that is the first of its thread sits directly under the headline (or
its link line) with no blank line at all; that is correct and not an exception
to the above.

**Never indent an entry.** The dash goes in column 0 regardless of the heading's
level, with continuation lines at two spaces — no indentation that lines the
text up under a `**` or `***` headline, and none inside a nested thread either
(a *nested thread* is one whose headline sits under a headline that is not a
thread -- a reading-order item, a finding -- one level deeper). This is
absolute: every part of the dialog starts at column 0.

The blank lines cannot be ensured by care, so the lint checks them. Appending
an entry is inserting before the *next heading*, and whether the text already
ends in a blank line depends on what the previous turn happened to leave behind
— so the same insertion code yields one blank line in some threads and two in
others, in the same batch. The lint also catches indented entries and a blank
line before a thread's first entry.

**Entries are Org, never Markdown.** Code and identifiers are `=verbatim=` or
`~code~`, never backticks; emphasis is `*bold*` / `/italic/`, never `**` or
`_`; lists are Org lists. The file is read in Org mode, where Markdown markup
renders as literal noise. This covers every word you write in the file, not
only thread entries.

**Every thread headline has exactly one blank line above it.**

**Links go on the line below the headline, never in it** — a headline is a
title, and an inline link makes it unreadable folded and in the sparse tree.

**Verify every link lands where it means** before writing it - `rg -c`
while choosing the string, and the lint afterwards, which fails on a link that
matches zero or several times. An interface and its implementation share a
signature, so `::render(` jumps to the declaration rather than to the method
meant — silently, and the reader only notices after reading the wrong code.
When no name is unique, use a unique nearby string (a docstring's first line) or,
failing that, a line number: `::1`. Precise-and-rotting beats wrong. A link into
another discussion file goes to a headline's `CUSTOM_ID` (`::#f3`), which the
lint checks too; a link to a headline's text (`::*...`) is not checked.

## Keywords: whose turn it is

The thread keywords are declared in the file's `* Org setup` section at the
**bottom** (Org reads in-buffer settings wherever they sit, and the top of the
file is for its content, not for boilerplate):

```org
* Org setup
#+STARTUP: content
#+TODO: TO-CLAUDE(c) AGREED(y) TO-MBORK | CLOSED(x)
```

Only the thread sequence is shared. A file whose content has items of its own
-- the human review's reading order, the blind review's findings -- declares
their keywords on another `#+TODO:` line above it (the template has it). Every
sequence must have its own line, or the other sequence's keywords stop being
keywords. A keyword only claude sets (`TO-MBORK`, a blind review's `FIXED` and
`FILED`) gets no fast-selection key in parentheses, so that mbork never sets it
by a slip of the finger. `#+STARTUP: content` opens the file, and lands every revert, on
headlines only — which matters because the user reverts the file often while
you write to it.

The keyword names **whose turn it is**, not who spoke:

- `TO-CLAUDE` = waiting on you (unanswered), `TO-MBORK` = waiting on the user
  (answered, unread), `CLOSED` = settled. **Only the user sets `CLOSED`**, and
  setting it means he agrees with the last entry, or considers the matter
  settled otherwise; nothing more. It says nothing about any item, finding or
  task the thread is under, which keeps its own keyword.
- `AGREED` = the user's go-ahead for what your last entry proposed, set
  without an entry of his (`C-c r y`). It waits on you like `TO-CLAUDE`: do the
  work, append what you changed and **which files you touched**, flip to
  `TO-MBORK`, and let the user close it. Start that entry with "Agreed by
  keyword; done:", since the keyword is the only trace of his agreement and
  your flip erases it. An agreement that leaves work for you
  is always `AGREED` or `TO-CLAUDE`, never `CLOSED`: a `CLOSED` thread must
  never hide an unfinished task.
- Append only: never edit or delete another participant's entry. Whoever writes
  flips the heading to the other's turn, and stamps a full inactive Org
  timestamp (see above).
- **The answers live in the file, not in chat.** Never repeat, summarize or even
  *list* the thread replies in the session: a count ("answered 7 threads") plus
  the files touched is the whole report. Two copies drift, and the chat one is
  the one nobody archives. The same holds whenever you write a discussion file
  of any kind (a review, a discussion, a reply): the chat message names the
  file and gives counts -- threads answered, findings, items -- and repeats
  nothing of its content, not even a list of headlines. Each workflow says
  which counts.
- **Point out a state slip**: a thread whose keyword disagrees with its last
  entry. Threads are found by keyword -- mbork's `C-c r w` lists the `TO-MBORK`
  ones across files, `C-c / T` searches one file -- so a slipped thread is
  missed and waits forever. The state checks (below) list both cases, which are
  mechanical tests rather than judgements about what an entry means:
  - an entry from the user left on `TO-MBORK`. Answer it in the file anyway - an
    entry from the user is a question whatever the keyword says - and report the
    missed flip instead of silently fixing it.
  - a `CLOSED` thread whose last entry is the user's. Agreement is closed
    *silently*, by flipping the keyword and writing nothing, so an entry plus a
    close in one move is content nobody was asked to read. Name the thread and,
    if there is something to answer, answer it *in chat*, and suggest that the
    user reopen the thread (flip it to `TO-CLAUDE`) and hand it back, for the
    reason under "Discussion of a thread" below. Never write into or reopen a
    `CLOSED` thread yourself, since only the user sets it and so only the user
    un-sets it.
- Do not poll the file. Read it when the user says so.
- Discussion of a thread happens in the file, however long it gets; keep each
  entry focused. When the user asks about a thread in chat, answer in chat, and
  suggest pasting the question into the thread and handing it over with
  `/ping-pong`, so that the answer also lands in the file, where it is kept.
- If an answer requires a code change, make it and **name the files touched** so
  the user can unstage and re-read them.
- **One commit's worth at a time.** When the changes asked for belong in
  several commits (several threads, several findings), make the first commit's
  worth and stop, so that mbork reviews and commits it before the next --
  unless he asks for all of them in one go.

## `/ping-pong` means: take your turn

mbork's command for handing a file over: `/ping-pong` is a launcher skill that
loads this one. Only the command counts, not the bare word in a message; and
Claude Code runs a command only when the message starts with it, the rest of
the message being its arguments. Two forms:

- **`/ping-pong <file>`** -- the form mbork's Elisp copies (`C-c r g`), with
  the path relative to the repository root. Take your turn in that file only;
  `mbork-discussion-state-batch` on it (below) lists what is waiting. The path
  goes into shell commands in single quotes, as `'<file>'` below; refuse one
  that contains a quote.
- **`/ping-pong` with no file** -- take your turn in every discussion file
  under `mbork.local/` that has something waiting. Find them mechanically, in
  one go:

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-discussion-live-batch mbork.local

  It lists, per file, what `mbork-discussion-state-batch` lists (below) -- so a
  state slip in a file with no `TO-CLAUDE` thread is found too, and anything
  else a workflow says waits on you.

"Take your turn" means: answer every thread still in `TO-CLAUDE` and every
entry of mbork's left unanswered, do the work of every `AGREED` thread, flip
each to `TO-MBORK`, do whatever else the
file's workflow says waits on you (its file in this skill says how), and report
the count per file only (plus files touched, and any state slip, named as such).
No other instruction is implied; any text after the file name that asks
something else means both.

A file with nothing waiting is no error: say "nothing waiting" for it (and
name any state slip the check found), then do whatever else the message
asks.

## The legend in the file

A discussion file carries a short `* How this file works` section. It is not
for you while you work on the file -- you have this skill -- but for mbork
reading it, and for an agent reading an *archived* file later, when the rules
may have changed since it was written. So it holds only what such a reader
needs to parse the file: what the keywords meant and how an entry is shaped,
in a few lines, and a pointer to this skill. Not the rules: those live in this
skill, which has one copy that can be corrected, rather than in a snapshot
frozen into every archived file. Never add a rule to a legend; change the rule
here.

## Writing safely

- **NEVER read or write a discussion file while an Emacs lock or autosave file
  for it exists** — `#<name>#` or `.#<name>` in the same directory. Either one
  means the buffer has unsaved changes, so the file on disk is stale: reading it
  misses what the user has just typed, and writing it loses their edits or forces
  a conflict resolution they did not ask for. Check with
  `ls -a <dir> | rg '^\.?#'` **before every read and every edit**; if one is
  there, stop and ask the user to save. The batch commands below refuse such a
  file (exit 2). For `/ping-pong` with no file, `mbork-discussion-live-batch`
  skips a locked file and names it: report it as skipped, and handle the other
  files.
- **The shape rules are enforced by a lint, not by care** -- all but one:
  Markdown in entries is not detected, so avoiding it is yours. Run the
  workflow's lint after every write and before reporting -- it includes these
  checks. A file with no workflow lint of its own gets this one:

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-discussion-lint-batch '<file>'

  Exit 1 means errors; fix every one in your own entries and links. An error in
  one of mbork's entries is a state slip to report, never something to fix:
  entries are append-only. **No lint ever changes the file**, so a lint run
  after mbork's edits shows him his slips to fix himself. The one automatic
  fix is a separate command, which only aligns headline tags (its docstring
  lists exactly what it changes); run it after you write a file with tagged
  headlines, before the lint -- never on a file you have not written to:

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-discussion-format-batch '<file>'
- **Thread state is checked mechanically**, never paraphrased from memory of
  the session:

      emacs --batch -l <skill-dir>/mbork-threads.el \
            -f mbork-discussion-state-batch '<file>'

  lists every thread in `TO-CLAUDE` or `AGREED` and every thread whose last
  entry is mbork's, whatever its keyword says; exit 0 is "Threads: all settled".
  Workflows with their own state check include it.
