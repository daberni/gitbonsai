# Changelog

User-visible changes of each GitBonsai release. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- The vertical scroll bar of the diff, the whole file and the conflict view marks where added, removed and conflicted lines sit in the file, under its knob; a click in its track scrolls there.
- Searching the command bar for an editor or terminal, such as "code" or "zed", lists "Open in editor — Visual Studio Code" and the like as entries of their own, which open the repository in that app at once.
- ⌘1 to ⌘8 select a tab by its place and ⌘9 the last tab, listed by name in the Window menu.
- Compare a commit with the working directory: ⌘-click the working directory row with one commit, or choose "Compare with Working Directory" in the commit menu or the command bar. The detail panel lists committed, staged and unstaged changes together and untracked files as added, with `git diff <commit>` shown.
- Reopen closed tab (⇧⌘T) brings back the most recently closed repository tab at its old place; repeated presses go further back.
- When the graph is wider than its column, author pictures of lanes out of view stay pinned, dimmed, at the left and right edge of the graph instead of scrolling away.
- The text of a diff's hunks and of the whole file can be selected and copied (⌘C, ⌘A, double and triple click) without line numbers or `+`/`-` signs; all hunks scroll sideways together.
- Selected lines can be staged, unstaged or discarded on their own: the hunk's buttons turn into "Stage Lines", "Unstage Lines" and "Discard Lines" while lines are selected, and the context menu of a selection offers them too.
- Diffs colour their hunks with syntax highlighting, taken from the whole file so strings and comments that start outside a hunk keep their colour.

### Changed

- The whole file and the conflict view stop scrolling at the last line instead of half a view below it.
- Deleting a tag is one Delete in the Tags list, on the tag's pill and in the panel, and asks by the same rule as deleting a branch: when no branch reaches the tag's commits, and when a remote has the tag, in which case the question offers to delete it on that remote too, with a checkbox per remote. The local tag can still be brought back with Undo, the remote one cannot. Any other tag is deleted at once, as before. The separate "Delete on <remote>…" entries of a local tag are gone.
- The context menu of a worktree's pill in the history offers the worktree's own menu, Remove Worktree… included, together with the commit's; a branch checked out in another worktree leads its pill menu with that worktree's menu as a submenu.
- Go to Parent and Go to Child show their shortcuts ⌘↓ and ⌘↑ in the View menu and the command bar; they work while the history has focus, and text fields keep ⌘↑ and ⌘↓ for moving to their start and end.
- A failed commit, amend or checkout is reported like every other failure, with git's output under the details, instead of in a plain alert.
- History labels, sidebar, ref picker, command bar and names in messages show a branch with the same glyphs: a branch checked out in a worktree keeps that worktree's bonsai, also when it is this tab's own checkout (check plus bonsai instead of check plus laptop), and the main worktree its own bonsai.
- The merge window shows your branch, the result and their branch as files with syntax colours, line numbers and invisible characters, joined by coloured bands from each change to its place in the result, scrolling together. Big buttons beside each change take it (`>>` / `<<`), add the other side below once one is taken (↘ / ↙) and take it out again (← / →); the result rebuilds from the base and the remaining choices, and lines typed into it stay unless their own change is taken or untaken. The header counts changes and open conflicts, steps between conflicts and applies non-conflicting changes of either side or both. "Show base" is gone.
- After a pull, a selection on the commit HEAD was on moves to the new HEAD, also when the history refreshed on its own while git was still pulling; any other selection stays where it was instead of jumping to HEAD.
- The edit pencil has a fuller, heavier shape, and the working directory row in the history colours its counts of changed and deleted files like their letters in the file list and marks untracked files with "?", as the file list does.
- Next and previous tab are ⌃⇥ and ⌃⇧⇥, as in Finder and Safari, and work wherever the focus is; ⇧⌘] and ⇧⌘[ keep working.
- Fast-forward and rebase carry uncommitted changes along (`--autostash`), as pull already does. Fast-forwarding the current branch can be undone from the status line.
- Local changes that conflict on their way back after a command say so in a toast with the number of conflicted files and select the working directory.
- Deleting a branch asks first only when no other local branch reaches its commits; before, git compared it only with the upstream or the checked-out branch.
- A merge, rebase, cherry-pick, revert, pull or stash that stops on conflicts says so in a toast with the number of conflicted files and selects the working directory, which lists them.
- While files have open conflicts, the working directory row in the history is tinted and leads with a warning and their number, and "Resolve all" moved from the operation banner to the Conflicts section of the file list, where it also serves a stash that applied with conflicts. The banner's buttons sit at its right end.
- The operation banner's conflict count follows staging and unstaging right away, for every kind of operation.
- The sidebar works with the keyboard like a native list: arrow keys, type-select, Space and Return, with VoiceOver support; expanded sections are remembered across launches.
- Open in Terminal moves to ⌥⌘T.
- The "Whole file" diff mode shows the file in a read-only text viewer with old and new line numbers and syntax colours, now also for SCSS, Less, XML (including property lists, SVG, Interface Builder and MSBuild files), Java properties and diff/patch files.

### Fixed

- The + in the sidebar's Local and Worktrees headers opens New Branch and New Worktree again on a mouse click, and shows the pointing hand.
- Another file selected in the diff starts at the left edge with its line numbers in place, also when its lines are shorter than the ones scrolled to before.
- A linked worktree with a detached HEAD shows in the history with its worktree pill, including commits made there that no branch contains, and follows that HEAD when it moves, instead of appearing only once the tab switched to it. A double click on the pill or its "Switch to Worktree" entry switches the tab to that worktree.
- Checking out a remote branch whose local branch is checked out in a worktree that another tab already shows now updates it in that tab, so its reset or join can be undone there; before, it ran from the first tab without any Undo.
- A commit, tag or stash whose message contains the control characters 0x1E or 0x1F no longer drops out of the history or garbles its labels.
- Editing a commit message starts from the message exactly as it is stored: a subject that runs over several lines no longer comes back joined into one.
- A double click into a diff hunk, the whole file or the merge window selects the word under the pointer and a triple click the line, also right after another click or with text already selected; dragging on extends by words or lines.
- Double-clicking a ref pill in the history acts on the pill that was clicked: the expanded labels no longer open between the two clicks, a double click on a tag no longer checks out a branch, and labels that do not fit on one line expand into a list with one label per line on a neutral ground.
- Resolving a conflict in the merge tool no longer leaves a `<file>.orig` backup in the working directory, unless `mergetool.keepBackup` is set in the git config, and while the merge tool is open the file list no longer shows the `_BASE_`, `_LOCAL_`, `_REMOTE_` and `_BACKUP_` copies git writes for it.
- Double-clicking a remote branch whose local branch has diverged, or is checked out in another worktree, no longer silently leaves the local branch behind: the local branch is checked out (or its worktree shown) and brought up to the remote branch like Pull does; conflicts go on in the conflict view, as after a pull. A remote branch that was rebased and force-pushed is followed like Pull does, replaying only the local commits. When the local branch has commits of its own, it asks whether to join them with the remote branch or reset to it and drop them; it never resets without asking. The same works for a remote branch that is an older state of the local one. Double-clicking a remote branch in the sidebar does the same. Every switch to another worktree names it in the status line.
- Diffs, file lists, line counts and the history read correctly whatever the git configuration sets for diff context, relative paths, submodules, blank context lines, rename following, commit message encoding or forced colours; diffs always use git's default algorithm.
- In a narrow history column the operation banner keeps its step and conflict count whole: branch names shorten in the middle first, then only the operation's name remains, and the full description shows as a tooltip.
- The Remove Worktree sheet shows the worktree and the “Also delete branch” checkbox on their own lines, and the message box of the Squash sheet opens at its first line with an inset, growing with the message before it scrolls.
- A branch whose upstream was deleted on the remote no longer offers Delete Branches…, which would only have deleted the local branch.
- Pressing Fetch, Pull or Push again, from the menu, the command bar or a context menu, while the same operation still runs no longer starts a second git run that fails on git's lock files; the command shows as running instead. A second action of a tab that writes while another still runs, a commit, checkout, pull, stash, rebase, conflict resolution or staging included, waits until the running one has finished instead of failing on the index lock; the same action started twice runs once.
- The "Reset to …" button of a branch whose own commits could not be counted says that it drops them, instead of looking like a reset that drops nothing.
- Rebase plans, squashing and moving commits report git's real error, such as a cancelled run, instead of claiming a root commit, a commit off the branch or nothing to rebase; the preview no longer over-counts commits when `git cherry` fails.
- Undo of a finished interactive rebase is no longer lost when its record could not be written; the remote tag check stops git as soon as it is cancelled.

## [0.2.0] - 2026-11-26

### Added

- Undo from the status line after amending, dropping a commit, deleting a tag or removing a remote; these local actions run without asking first.
- Conflicted files can be acted on directly, all changes discarded at once, and branches without an upstream pushed.
- A stash shows its staged and unstaged changes, and every row in the detail panel links to its parent.
- The detail panel's title line shows the SHA with a copy button and the parent links; edit and discard sit next to the texts they act on.
- The Tags popover filters with a switch in its title line.
- Every disabled context menu entry says why it is disabled.

### Changed

- Context menus reworked: actions per branch, tag, remote and worktree, safer defaults. Rebase leaves out commits that are already on the base when the base is unambiguous, and removing a worktree replaces pruning.
- The app fetches every time it becomes active (switching back within a few seconds does not fetch again) instead of every five minutes.
- After popping or applying a stash the working directory is selected.
- The co-author menu is gone from the commit form.
- Opening a repository is faster: the history starts off the main thread and shows a full first screen at once.
- Hunk buttons stay in view while scrolling, and disabled ones say why.
- The file list's section actions look and behave like links.

### Fixed

- The history stays in place after a fetch.
- The command bar opens below the banner when the history column shows a diff or the conflict view.
- A diff that cannot be read shows an error with Retry.
- Go to Ref shows refs that point at the same commit as one row.
- A tab moves off a worktree that was removed outside the app.
- Hover in lists stays on the row under the pointer while scrolling; diagonal scrolling keeps history and diff rows aligned.
- Reads and writes hold up against unusual git configuration, odd paths and concurrent changes.

## [0.1.1] - 2026-11-24

### Added

- **Squash Commits…** for several selected commits.
- Fast-forward another local branch to HEAD from its menu.

### Changed

- Ref and commit menus are ordered by group, and refs are drawn in one pill style everywhere.
- Go to Parent and Go to Child left the commit context menu; ⌘↓ and ⌘↑ remain.

### Fixed

- A layout loop when sizing commit message bodies.
- The rebase menu keeps its shape while it is open.
- The history row menu opens without the system outline around rows.

## [0.1.0] - 2026-11-24

First release: a native macOS Git client around the commit graph, with history, diff, staging and committing, branches, remotes, tags, stashes and worktrees, all running the `git` command line tool.

[Unreleased]: https://github.com/daberni/gitbonsai/compare/0.2.0...HEAD
[0.2.0]: https://github.com/daberni/gitbonsai/compare/0.1.1...0.2.0
[0.1.1]: https://github.com/daberni/gitbonsai/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/daberni/gitbonsai/releases/tag/0.1.0
