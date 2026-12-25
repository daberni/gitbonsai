# One running git cat-file for reading blobs

Status: works, not integrated (2026-12-25). It is fast, but nobody notices it: files are opened one at a time.

## What it saves

- Opening one file: about 13 ms before, 0.5 ms after.
- Both sides of 50 files in a row: 665 ms before, 26 ms after.
- The diffs themselves come from `git diff`, one call per source for any number of files, and gain nothing. Only syntax colours (up to two processes per file), images (up to four) and conflicts read blobs. In the view of several files, colours load per file as it is shown, so the 50-file case does not occur today.

## What it costs

936 added lines, 346 of them tests, for a process that has to be looked after: restart after a crash or an index change, stop when idle, cancelled requests, a separate path before git 2.42. Mistakes there show as rare hangs or outdated content.

## The simpler way, if many reads ever become slow

One git call with the whole list, which ends by itself: `git cat-file --batch` with all names on stdin. No process outlives the operation, it cannot be shared by accident, and it fails as a whole with one error. 100 blobs one after another took 2.9 s as single processes and 0.08 s as one call; measured outside the app on a busy Mac, so only the order of magnitude counts.

It needs the list beforehand, and git batches only certain commands (`cat-file`, `diff-tree --stdin`, `update-ref --stdin`), not a mix. Candidates:

- Many separate commits selected: `ComparisonModel` starts at least one git process per commit, all at once. It also turns a failed read into "no files" without an error. The best fit, but a rare action.
- Many images selected.
- Colours of several files ahead of scrolling. The selection is known, but not which files will be looked at.

## When to pick it up

When a view really reads many blobs at once and is measurably slow. Try the single call first. The commit is based on an older `main` and needs a rebase.
