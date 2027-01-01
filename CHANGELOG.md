# Changelog

User-visible changes of each GitBonsai release. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Show File History in a file's menu and the command bar opens a window with every commit that changed the file, followed through renames, and its uncommitted changes.
- Blame shows author, date and commit beside each line of the file; a click selects that commit in the file's history.
- Ignore in the menu of untracked files adds them, all files with their extension or their folder to the repository's `.gitignore`.
- The status bar shows the git command while it runs, with its seconds, and the size of the repository; a right-click chooses what it shows, and View › Show status bar turns it off and on.
- Side by side shows the old and the new version of a file next to each other, with bands that connect the changes; lines are staged, unstaged and discarded from either side.
- The pencil in a diff, E or Edit File in the menu of a file edits a file of the working directory right there; ⌘S saves it, and unsaved edits are never lost without a question.
- Closing a tab or window, quitting or switching the worktree asks before conflict decisions and typed results that are not marked resolved are lost.

### Changed

- Diffs of long hunks and of many files open, scroll and resize without delay, and up to 200 selected files show their diffs one below the other instead of 12.
- Every file in a diff has the same header, alone or among others: it stays at the top while its file scrolls.
- Invisible characters and Ignore whitespace apply to every diff in all tabs and windows, as Wrap lines does; with several files they are in the bar above them, with the steps through the hunks of all files.
- Images among several files are as tall as the view.
- The history runs down to the window's bottom edge and fades out behind the status bar, which has no line above it any more.
- Undo stands beside the git command in the status bar; load times and lanes are hidden until you turn them on, and the number of stashes is only in the sidebar.
- Find, the single keys, the overview strip and Go to Line work across several files shown together; N and P go from file to file there and on through the file list.
- In diffs, files, Blame and the merge window, a selection of several lines and text scrolled sideways reach the line numbers instead of ending just before them.
- A selection in the diff can go on into the next hunk once every line between them is shown; staging and discarding then take the lines of both.
- Paths or folder tree for the file lists is chosen in the list header only; the settings no longer repeat it.
- The row after the last hunk of a diff tells how many unmodified lines follow, and is left out when none do.
- The header of a hunk shows only the function or type the hunk is in, without the `@@` line numbers, and ends before its buttons instead of running under them.

### Fixed

- Files with very long lines open, scroll and can be edited without stalling the app, in the diff as in the merge window.
- The scrollbar of the file list no longer covers the switch in the list header and the buttons of the rows.
- An error reading the refs stays in the status bar instead of vanishing at once.
- The bar for Find and Go to Line in a diff stands between the sidebar and the detail panel instead of running under them.
- The count of files and lines above a file list keeps its colours when it is clicked.
- The file list scrolls exactly to its last row after a folder in it was opened or closed.
- Wrap lines also wraps a diff that was scrolled when it was turned on.
- Typing in the result of the merge window keeps the caret, stays in view past the right edge and can be undone, and lines keep their own line endings.
- Mark resolved asks before it replaces a conflicted file that another program changed meanwhile.
- Loading and refreshing no longer stall for many seconds now and then while the Mac is busy.
- A commit message with Windows line ends shows its title and description apart instead of all as the title.
- Rows of the history keep their tooltips after the list was reloaded.
- VoiceOver names the picker of a branch by its caption instead of always "Start point".
- Pictures of authors show when any remote is on GitHub or GitLab, not only `origin`.
- The commit search no longer says "No matches" while it still reads a long history.

## [0.9.0] - 2026-12-27

### Added

- Wrap lines breaks long lines at the view’s width in diffs, the whole file and the conflict view; it is in the diff’s header, the View menu and the command bar.
- The Git settings list the features your git is too old for.
- Remerge Diff in a merge commit's details shows only what was changed by hand.

### Changed

- Modes, invisible characters and Ignore whitespace change only the file they are set on and stay while it is selected; files selected next start with the last choice.
- Invisible characters and Ignore whitespace are buttons in the diff’s header; Word diff, Ignore whitespace changes and Ignore blank lines are gone.
- Hunks and lines can be staged, unstaged and discarded while Ignore whitespace is on; the hidden whitespace changes stay as they are.
- Show sidebar and Show detail panel in the View menu keep their names and have a checkmark while the panel shows; the command bar calls them Toggle sidebar and Toggle detail panel.
- The conflict view's Resolve… is a labelled split button: it opens the three columns or git's merge tool, marks the file resolved, or marks it resolved ignoring its conflicts; once every conflict is decided it reads Mark resolved.
- A file one side deleted shows the other side's changes, and Resolve… offers only Keep File and Delete File.
- The operation banner's button reads Resolve Conflicts, and its menu marks every conflicted file resolved ignoring its conflicts.
- The merge window shows each side as its diff against the base, lets you edit the result and shows pending changes where they would land.
- Merge colours of their own: ours amber, theirs indigo, open conflicts hatched magenta, also in the history's conflict row.
- Non-conflicting changes are applied with Ours, Both and Theirs segments instead of a menu.
- Names the sidebar cuts off, and cut-off labels in the detail panel, rebase sheet and merge window, show their full text in a tooltip.
- Dialogs use native buttons and checkboxes, name the branch, tag, worktree or stash in their title, and confirm losing work in solid red.

### Fixed

- Open in editor opens the repository in Visual Studio Code and its forks also when the editor is not running yet.
- Dragging a selection past the edge of a diff scrolls along, dragging it over the line numbers keeps selecting, and Shift with the arrow keys extends or shrinks a selection in the diff, conflict and merge views.
- The diff's horizontal scroll bar no longer runs under the side panels.
- Tab and ⌘⏎ work in the message of a new tag or squash.
- Conflicts already resolved in your editor or by git's rerere are recognised and no longer overwritten.
- When the files of a commit or of compared commits can't be read, git's reason shows instead of an empty list.
- Line counts in the file list are no longer cut off when the panel gets narrower.
- Refreshing a large repository no longer stays slow after many files changed outside git, nor makes scrolling stutter far down the history.
- Builds writing into ignored folders no longer refresh the tab over and over.
- Updating or resetting a branch no longer joins or drops commits you weren't asked about.
- Undo no longer deletes a branch that couldn't be read before the operation, and undoing Remove Remote also restores where branches push to.
- Dropping a stash never deletes the others, even when git fails in between.
- Pulling a branch that isn't checked out no longer holds up staging, status and diffs.
- A GitHub remote that can't be reached no longer hides the pull requests of the others.
- After "Stash changes and try again" the history follows HEAD.
- A repository that can't be opened says why, and its saved tab stays, with a Retry button.
- A changed SVG in Whole file mode no longer shows its text on top of its image.
- Selected lines can still be staged when the lines around them can't be loaded.
- Go to line moves the cursor along.
- Scrolling after clicking a folder, or a slow search in the branch picker, no longer changes what looks selected.
- ⇧↓ from the working directory compares it with the next commit, as a ⇧-click does.
- The diff header keeps the file name and its buttons in narrow windows; the view modes turn into drop-downs.
- Warning triangles in the tabs, the sidebar and the history show their exclamation mark.
- The overview beside the diff of a new or deleted file is marked from the very top.

## [0.8.0] - 2026-12-17

### Added

- New Repository… on the new tab and in the File menu creates a repository and opens it.
- Favourites on the new tab: pin a repository with its star and drag it to reorder.
- With a GitHub account signed in, cloning lists the account's repositories as you type and fills in the HTTPS or SSH URL.

### Changed

- The new tab is laid out in columns: Favourites and Recent beside one column per repository folder.
- The clone sheet no longer asks for a branch; git checks out the remote's default branch.
- The menu of a branch checked out in another worktree offers Remove Worktree… next to deleting the branch.
- Removing a worktree together with an unmerged branch asks once: the Remove Worktree dialog says how many commits only that branch holds, instead of asking again afterwards. Deleting an unmerged branch names the same count.

### Fixed

- Double-clicking a remote branch that the local branch of the same name does not follow, such as `upstream/main` while `main` follows `fork/main`, now brings the local branch there: fast-forwarded when it can be, otherwise after asking whether to join, reset or keep it.
- The command bar no longer looks grey and muddy in light mode.
- The GitHub sign-in no longer runs out after eight hours: GitBonsai renews the token with GitHub's refresh token, and the account settings say so when the Keychain refuses the token instead of looking signed out.

## [0.7.2] - 2026-12-15

### Changed

- The glow on a fetching tab pulses faster while the remote is still preparing, so a running fetch is easier to notice.

### Fixed

- The side panels keep the right colour after switching the system between light and dark mode.
- A GitHub sign-in stays usable across app updates, and the account settings say so when the Keychain refuses the token instead of looking signed out.

## [0.7.1] - 2026-12-15

### Changed

- The glow on a fetching tab shows how far the fetch has come: its light moves across the tab with git's progress, lighting the tab's edge, and pulses gently while the remote is still preparing or the transfer stalls; it stays within the tab and is as visible in light mode as in dark mode.

### Fixed

- An automatic fetch shows in the toolbar's Fetch button like one you started, and its Cancel stops it; a manual Fetch while it runs no longer starts a second one.
- Quitting GitBonsai, closing its last window or ending it with `kill` stops every git it started, such as a hanging fetch, instead of leaving them running.

## [0.7.0] - 2026-12-13

### Added

- Open Editor and Open In… at the right end of the toolbar open the worktree in the default editor or terminal; their menus list every editor, every terminal and Finder; in a narrow window they shorten their titles and then leave the toolbar, while the menus and shortcuts keep them.
- File lists can show their files as a folder tree with a count per folder, switched in the list header or the settings; a folder stages, unstages or discards everything in it.
- Commits and branches on a GitHub remote have “Open on GitHub” and “Copy Link” in their menus.
- Each hunk starts with a row that shows 20 more unchanged lines above it and ends with one that shows 20 more below it, each saying how many are hidden.
- Help → Export diagnostics… writes the app's log of the last hour, its versions and non-identifying settings into a zip for bug reports, optionally with paths and branch names replaced; commands, writes, loads, tab switches, settings changes and failures now show in the macOS log.
- Buttons at both ends of the toolbar, the View menu, ⌃⌘S and ⌥⌘I hide and show the sidebar and the detail panel; dragging a panel's edge past its minimum width collapses it.

### Changed

- The commit search sits at the left end of the toolbar and narrows before anything else gives way, so the window gets as narrow as 900 pt.
- The copy entries of commit and branch menus read “Copy SHA a1b2c3d” and “Copy Name main”.
- Copying a SHA, name, path or link shows a toast that says what was copied.
- The operation banner has one button that leads on, Resolve, Continue or Skip as the state asks, next to Abort, with Skip Commit in Resolve's menu; it turns faintly persimmon while conflicts are open and shortens its text in a narrow window.
- At an edit stop the commit form turns Amend on by itself; the banner no longer has Amend Commit.

### Fixed

- Selecting a commit with many files and a very long message no longer stalls the window.
- An interactive rebase whose plan could not be handed to git still waits for its plan instead of continuing with git’s own list.
- Unstaging a renamed file takes the rename out of the index as a whole, its original path included.
- The detail panel can be resized by dragging its edge again.
- A click on empty space in the history keeps the selected commit and its details.
- The “Old” and “New” captions of the swipe and onion-skin image diff no longer overlap on narrow images.

## [0.6.0] - 2026-12-13

### Added

- The conflict view has a wand beside “Resolve…” that merges every simple conflict of the file at once.

### Changed

- Long names in confirmations stay on one line, shortened in the middle, with the full name as tooltip.
- The interactive rebase sheet starts from git's own todo list, with `fixup!` commits under their targets and squash-merged commits as drop.
- The sidebar and the detail panel are Liquid Glass panels with the history running underneath.
- Menu entries name what they act on, such as “Cherry-Pick a1b2c3d onto main” or “Push main”.
- A remote's last fetch time reads “now”, “5 minutes ago” or “3 weeks ago” instead of seconds and abbreviations.
- The history's menu on a worktree only offers switching there; the other worktree actions stay in the sidebar.
- The commit details stay in place above the scrolling files, with a message block of bounded height and one row for an author who also committed.
- A click on an editable commit message opens the editor in place, which shows what saving rewrites.

### Fixed

- “Merge words” no longer disappears for a conflict when git could not be asked once.
- Staging or unstaging a whole file moves the selection straight to the next file and shows its diff, instead of skipping a file or closing the diff.
- Closing the diff puts the focus back in the history.
- A click on empty space in the sidebar or the detail panel no longer selects the commit in the history underneath.
- A diff or whole file whose lines all fit shows no horizontal scroller.

## [0.5.0] - 2026-12-12

### Added

- A right-click on a diff line without a selection offers Stage, Unstage or Discard for that line.
- Sign in to GitHub in Settings › Accounts, which shows the account's picture; the token stays in the Keychain, and commit authors in private repositories get their GitHub pictures too.
- Branches with a GitHub pull request show its state on their pill, and the detail panel links to it.
- Branch pills end with the GitHub picture of each remote's owner instead of a cloud per remote, each picture as tall as the pill inside a ring that stands out from it, and the sidebar's remotes show it too, organisations included.

### Changed

- Creating a Worktree switches the tab to it.
- The app icon sits on a neutral grey that matches the app's system colours, darker in dark mode.
- Lines in the history graph that change lanes run level across at the row boundary with small rounded corners, instead of a wide S curve.
- Selecting a commit whose node is scrolled out of the graph column scrolls the graph sideways to centre it; a refresh keeps the sideways scroll.

### Fixed

- The sidebar keeps its scroll position and open folders when it refreshes or a checkout switches to another worktree.
- ⌘C copies text selected with the mouse in a diff or a file again.
- The Image | Text switch of an SVG diff stays in place when the text brings in the diff options.

## [0.4.1] - 2026-12-11

### Added

- GitBonsai updates itself: Check for Updates… in the app menu, and an automatic daily check in Settings › General.

## [0.4.0] - 2026-12-10

### Added

- Keyboard staging: Space stages or unstages the selected files and ⌘⌫ discards them, keeping the selection in place; in the diff s, u, Space and d act on the selected lines or the current hunk, j/k step through hunks and n/p through files.
- The hunk header at the top of a diff stays pinned while scrolling, with its buttons.
- Each remote in the sidebar shows its last fetch, a spinner while fetching and a warning when it failed; its menu fetches just that remote.
- “Merge simple Conflicts” in the menu of conflicted files and in “Resolve all”, without opening the conflict view.
- Copy Path in a worktree's context menu.

### Changed

- Colours follow macOS: system backgrounds instead of the warm paper tone, stronger text and separators, a clearer selection and active tab.
- A running fetch shows as a soft glow on its repository's tab instead of a spinner in the toolbar; the fetch state moved from the toolbar to the sidebar.
- Working directory: Conflicts come first, lists are sorted by path, and untracked files show like added files.
- Selected lines in a diff show a faint ⏎ for their line break, so selected blank lines are visible.
- Failed actions are always reported in a sheet, and changes left in a stash after an action are reported the same way everywhere.
- A hard reset says whether it loses commits or only changes, and asks before overwriting untracked files.
- Undo in the status line takes back a pull.
- Tag pushes ask about replacing the remote tag only after git refuses.
- Menus name their targets and scope more clearly, and work the same in the toolbar, command bar and context menus.

### Fixed

- “Rebase onto” no longer drops commits when another local branch points into the branch.
- Staging some lines of a new file keeps its diff open on what is left.
- “Delete Branches…” is offered for a branch checked out in another worktree, so its remote branches can go too.
- Several selected files show their diffs faster.
- Checkout: a checkout waiting for a running operation is no longer dropped, and a branch pill checks out the selected branch when several share a commit.
- Worktrees: “Create Worktree…” starts at the right commit, and fast-forwards, conflicts and opening work for linked worktrees during a Git operation.
- Rewording or amending HEAD refuses when HEAD moved while editing.
- Staging: quick successive actions are no longer dropped, Space no longer stages a conflicted file, and discarding untracked files asks first.
- Push uses the displayed upstream right away and sets an upstream when a local branch has the remote branch's short name.
- Diffs: line numbers and colours no longer stop after an emoji.
- History opens without waiting for other worktrees, and a stash's strand stays dashed to its base commit.

## [0.3.0] - 2026-12-01

### Added

- Diff scroll bar marks added, removed and conflicted lines.
- Command bar opens the repository in a named editor or terminal.
- ⌘1–⌘9 select tabs; ⇧⌘T reopens the last closed tab.
- Compare a commit with the working directory (⌘-click the working directory row, or the commit menu).
- Author pictures of off-screen graph lanes stay pinned at the edge.
- Select and copy text in diffs and the whole-file view.
- Stage, unstage or discard selected lines.
- Syntax highlighting in diffs.

### Changed

- Deleting a tag asks like deleting a branch and can delete it on remotes too; the local delete can be undone.
- Worktree pills offer the worktree's own menu.
- Go to Parent/Child (⌘↓/⌘↑) in menus and the command bar.
- Failed commit, amend or checkout reported like other failures.
- Branches show the same glyphs everywhere.
- New three-way merge window with per-change take buttons.
- After a pull, a selection on HEAD follows to the new HEAD; other selections stay.
- Refreshed edit pencil; the working directory row colours its counts like the file list and marks untracked files with "?".
- ⌃⇥/⌃⇧⇥ switch tabs; Open in Terminal moves to ⌥⌘T.
- Fast-forward and rebase autostash; fast-forward can be undone.
- Conflicts after any operation show a toast and select the working directory, which shows the conflict count; "Resolve all" moved to the file list.
- Deleting a branch asks only when no other local branch reaches its commits.
- Keyboard and VoiceOver support in the sidebar; expanded sections are remembered.
- Whole-file view with old and new line numbers and more languages (SCSS, Less, XML, properties, patches).

### Fixed

- Sidebar + buttons work on click again.
- Diff file switch keeps the left edge and line numbers.
- Linked worktrees with a detached HEAD show in the history and follow their HEAD.
- Double-clicking a remote branch brings a diverged or worktree-held local branch up to date like Pull, and never resets without asking.
- Messages with 0x1E/0x1F characters no longer break the history.
- Editing a message keeps multi-line subjects.
- Double and triple click select words and lines.
- Double-clicking a ref pill acts on that pill.
- Merge tool leaves no `.orig` or temp files.
- Diffs and history independent of the user's git config.
- Narrow operation banner stays readable.
- Remove Worktree and Squash sheet layout.
- No Delete Branches… for gone upstreams.
- Repeated Fetch/Pull/Push and concurrent writes no longer fail on locks.
- Reset button says when it drops commits.
- Rebase reports git's real errors; Undo record kept.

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

[Unreleased]: https://github.com/daberni/gitbonsai/compare/0.9.0...HEAD
[0.9.0]: https://github.com/daberni/gitbonsai/compare/0.8.0...0.9.0
[0.8.0]: https://github.com/daberni/gitbonsai/compare/0.7.2...0.8.0
[0.7.2]: https://github.com/daberni/gitbonsai/compare/0.7.1...0.7.2
[0.7.1]: https://github.com/daberni/gitbonsai/compare/0.7.0...0.7.1
[0.7.0]: https://github.com/daberni/gitbonsai/compare/0.6.0...0.7.0
[0.6.0]: https://github.com/daberni/gitbonsai/compare/0.5.0...0.6.0
[0.5.0]: https://github.com/daberni/gitbonsai/compare/0.4.1...0.5.0
[0.4.1]: https://github.com/daberni/gitbonsai/compare/0.4.0...0.4.1
[0.4.0]: https://github.com/daberni/gitbonsai/compare/0.3.0...0.4.0
[0.3.0]: https://github.com/daberni/gitbonsai/compare/0.2.0...0.3.0
[0.2.0]: https://github.com/daberni/gitbonsai/compare/0.1.1...0.2.0
[0.1.1]: https://github.com/daberni/gitbonsai/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/daberni/gitbonsai/releases/tag/0.1.0
