# Archiving a human review

When the reviewed commit lands, `mbork.local/human-reviews/human-review.org`
becomes a record: its threads hold reasoning a commit message cannot carry (why
a cache evicts its oldest entry, why a parser rejects rather than guesses). Records are kept
and checked in to RCS with `<skill-dir>/rcs-ci '<file>' '<message>'`; never
delete one. The rest of the workflow is in `human-review.md`.

## When

**Offer the archiving; never do it unprompted** (`/archive-human-review` is
mbork's prompt), and never before the commit exists, since the archive's name
needs its hash.

**NEVER archive with anything outstanding**: a thread in `TO-CLAUDE` or
`AGREED`, a thread whose last entry is mbork's whatever its keyword says, or a
reading-order item or test step still in `TODO`. Check mechanically, never from
memory of the session -- the last-entry test in particular: a question of mbork's left on
`TO-MBORK` is exactly the state slip a search by keyword misses, and archiving
would bury it in a file nobody re-reads:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-human-review-state-batch mbork.local/human-reviews/human-review.org

Archive only on exit 0 ("Clear to archive"); otherwise say what is outstanding
and archive nothing -- with one exception.

**A review mbork committed without touching** may be archived: he read the
change elsewhere, and the commit says he accepts it. Check both mechanically:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-human-review-untouched-batch mbork.local/human-reviews/human-review.org

exits 0 ("Untouched") when every item and step is still `TODO`, no entry is
his, and every thread is still `TO-MBORK`; and the commit must hold the whole
reviewed change (`git status` shows none of it left). Then add a line under
the header, "mbork committed without touching this file", and archive. A file
he has partly worked on still blocks.

## How

1. Rename the file in place, in `mbork.local/human-reviews/`, to
   `human-review-<YYYY-MM-DD>-<HHMM>-<short-hash>-<subject-slug>.org`. It stays
   in its directory, so no relative link in it changes. The date and time are the commit's committer time in local time -- never the
   archiving time or the file's mtime -- so they can be rebuilt from the hash
   next to them, and they sort the archive in history order even with several
   reviews a day:

       git log -1 --format=%cd --date=format-local:%Y-%m-%d-%H%M <hash>

   The slug is the commit's subject, lowercase, with every run of characters
   other than letters and digits turned into one dash -- and without a leading
   tag of the form `word:` or `word(anything):` (`fix:`, `docs(api):`), if
   the subject starts with one, whatever convention it comes from.

   **A second review of the same commit** -- typically a change amended into a
   commit that already has an archive -- would get the same name. First bring
   the names up to date ("Names follow their commits", below, which renames
   the earlier archive to the amended commit), then give the new archive the
   first free suffix `--2`, `--3`, ...: `<...>-<subject-slug>--2.org`. A slug
   never holds two dashes in a row, so the suffix cannot be mistaken for part
   of it, and the checks below keep it through renames.
2. Add a header line naming the commit and saying the threads are settled.
3. Check it in: `<skill-dir>/rcs-ci '<archive>' '<message naming the commit>'`.

## Names follow their commits

A rebase, a deep amend, or a plain amend of `HEAD` after archiving gives the
commit a new hash and a new committer time, and the archive is renamed to
match. A stale name raises no error, so check mechanically:

    emacs --batch -l <skill-dir>/mbork-threads.el \
          -f mbork-human-review-archive-names-batch mbork.local/human-reviews

It lists every archive whose hash is on no branch or whose time is not the
commit's, traces a rewritten commit to its successor (by patch ID, then by
subject) and prints the name to rename to; exit 0 is "Archive names: all
current". It renames nothing. Run it after any rewrite mbork mentions or you
make, before presenting the next commit, before he opens a PR (after which
rebases are rare), and before and after archiving.

**Renaming an archive:** run the same command with `--apply` after the
directory. For every archive with a proposed name it moves the `.org` *and*
its `RCS/<name>,v`, and adds a dated `Renamed` line above the first headline,
naming the new commit and saying the old one below is the commit as reviewed.
It refuses to rename onto an existing name (give one of the two a suffix, as
above), leaves alone what it cannot resolve, and undoes a rename that fails
halfway, so an archive never ends up apart from its RCS file; each failure is
reported, the other archives are still renamed, and it exits 1. Then, by hand:

- Update references to the old *file name* elsewhere in `mbork.local/` (`rg`
  for it), but leave mentions of the old *hash* that record history ("landed as
  `abc1234`") as they are.
- Check in each renamed archive and every note touched, each with
  `<skill-dir>/rcs-ci '<file>' '<message>'`.

When the check finds no successor, or an ambiguous one, ask mbork rather than
guess. All this assumes PRs are merged with merge commits, which keep the
hashes; in a repo that squash-merges, every archived hash vanishes with its
branch -- decide that repo's rule (rename to the squash commit, or freeze at the
PR) before relying on the check.
