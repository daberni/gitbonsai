# GitBonsai

GitBonsai is a native macOS Git client built around the commit graph. It shows the whole history of a repository as one fast graph, puts branches, worktrees, tags and stashes side by side in a clear sidebar, and turns the things that usually need a sequence of git commands — rebasing a branch whose base moved, checking out with your changes carried along, cleaning up branches everywhere — into one action you can undo. It runs the `git` already installed on your Mac; nothing is reimplemented and nothing leaves your machine.

![GitBonsai, light](docs/screenshots/main-window-light.png)
![GitBonsai, dark](docs/screenshots/main-window-dark.png)

## Principles

- **Native.** A Mac app in AppKit, with the Mac's keyboard handling, menus, light and dark appearance and Liquid Glass.
- **Plain git.** Every read and write is a run of the `git` command line tool you already have. Your configuration, hooks and credentials apply as they do in a terminal.
- **No platform of its own.** No GitBonsai account, no GitBonsai cloud and no AI features. GitBonsai connects to what you already use, your remotes and, if you sign in, GitHub, and never makes you sign up for a service of its own.
- **You see what it runs.** The status bar names the git command that runs or ran last, how long it took or why it failed; a failure opens git's own output on request.
- **Worktrees are first class.** Every worktree of a repository is in the sidebar, one click away.
- **Fast on large histories.** The history streams in as git delivers it and is laid out in one pass; a repository with 100,000 commits shows its first rows almost at once.
- **Local actions just run, and can be undone.** Checkout, reset, merge, rebase, cherry-pick, revert, amend, dropping commits, deleting a local branch or tag and removing a remote run without asking and offer Undo in the status bar as long as nothing moved since. Actions that lose work or touch a remote ask first.

## Features

### History and graph

- One graph for the whole history: branches, merges and stashes in lanes, laid out in a single pass — 100,000 commits in about a tenth of a second.
- A graph wider than its column scrolls sideways, and author pictures of lanes out of view stay pinned at its edges.
- Three history orders: by commit date, by author date, or branches kept together. Choose it in the column header or in Settings.
- **Go to Ref…** (⇧⌘O) jumps to any branch, remote branch, tag, worktree or stash; ⌥⏎ checks a branch out or switches to the worktree.
- **Go to parent or child** with ⌘↓ and ⌘↑; a picker opens when there are several.
- **Search commits** (⌘F) by subject, body, author, co-author, ref name or SHA prefix, and step from match to match.
- **One pill per branch name.** A branch and its remote branches at the same commit share one pill without the remote's name: what is local leads (checked out, worktree), what is remote follows — the pull request, then the GitHub picture of each remote's owner. The sidebar's remotes show their owner's picture too.
- **Pull requests at their branches.** Signed in to GitHub, a branch pill and its row in the sidebar show the state of its pull request: draft, open, checks running or failed, conflicts, merged or closed; hovering the pill shows its number and title, and the commit's details have a button that opens it. Pull requests from a fork into the project are found through the project's remote.
- **Open on GitHub.** The menus of a commit and of a branch with a GitHub remote open its page on GitHub or copy its link.
- Select several commits with ⌘- or ⇧-click to compare them: two commits directly or from their merge base, a run of commits as one combined change. Select the working directory with one commit to compare it with all uncommitted changes, untracked files included. The detail panel shows the git command behind the comparison.
- **Remerge Diff.** The details of a merge commit switch from its changes to what was changed by hand, such as resolved conflicts: the commit compared with the merge git makes on its own.

### Index and working tree

- Staged and unstaged changes in separate lists, with the working directory as the first row of the history.
- File lists as full paths or as a folder tree: folders collapse, count their changed files and can be staged, unstaged or discarded as a whole, with the row's buttons, Space or the context menu; ← and → close and open them. The switch sits in the list header.
- Stage, unstage or discard single files, several selected files, single hunks, selected lines or everything; a right-click on a single diff line offers its line actions. Discarding all lines of an untracked file removes it after confirmation. The working directory’s “Discard all staged and unstaged changes…” can also remove untracked files. Several selected files show their diffs one below the other. The text of a diff and of a whole file can be selected and copied without its line numbers and signs.
- **Ignore** untracked files from the file list's context menu: the selected files, all files with their extension or their folder. The rule goes into the `.gitignore` at the root of the working directory.
- A commit form with subject and body, amend and sign-off. **Commit** ⌘⏎, **Commit all** (stages everything first) ⇧⌘⏎, **Amend** ⌥⌘⏎.
- Stash ⇧⌘S and pop ⌥⇧⌘S, with Undo right after stashing.

### Diff

- **Inline diff**, **Side by side** or **Whole file**, all with syntax colours. The mode is set per file and stays while it is selected; the next files start with the last choice. Invisible characters and **Ignore whitespace** apply to every diff. The whole file shows in a text viewer with old and new line numbers, syntax highlighting (Swift, C, C++, C#, Go, Rust, Java, Kotlin, JavaScript, JSX, TypeScript, TSX, Python, Ruby, PHP, Bash, JSON, CSS, SCSS, Less, HTML, XML, YAML, Java properties, Markdown, Diff/Patch), find in the file (⌘F, ⌘G, ⇧⌘G) and go to line (⌘L).
- **Side by side** shows the old version left and the new one right, with a band from each change to its counterpart. Where a change is longer on one side, the other side waits until both match again. Lines selected on one side are staged, unstaged or discarded together with those they replace. In a narrow view, and for added and deleted files, the inline diff shows instead.
- Long lines wrap at the view's width with **Wrap lines** at the top of the diff, the View menu or the command bar, or run on to the right and scroll sideways.
- **Edit in place:** the pencil in the header, E or Edit File in the file’s menu opens the changed file whole and lets you type, from the line you were on. ⌘S saves with the encoding, line endings and permissions the file had, Esc goes back to the diff. Leaving with unsaved edits asks first, and so does saving over a version that changed on disk. Commits and staged versions stay read-only.
- Select several files to see their diffs one below the other, up to 200, with find and the keys working across all of them.
- A hunk's header with its stage and discard buttons stays pinned at the top while you scroll through the hunk.
- The unchanged lines before, between and after hunks expand step by step from either side, as context that is never staged.
- The vertical scroll bar of the diff, the whole file and the conflict view marks added, removed and conflicted lines; click it to jump there.
- Keyboard staging: in the file list Space stages or unstages the selected files and ⌘⌫ discards them (asks first), letters select files by name; in the diff s, u, Space and d stage, unstage, toggle and discard the selected lines, else the current hunk, with j/k for the next and previous hunk and n/p for the next and previous file.
- Ignore whitespace, with hunks and lines still staged, unstaged and discarded one by one, and invisible characters (tabs, trailing spaces, CR, BOM, non-breaking spaces).
- **File history** in a window of its own: every commit that changed a file, followed through renames, with its diffs beside the list. Opened from an older commit it lists the newer ones too.
- **Blame** in the same window: author, date and commit beside each line; a click selects that commit, the context menu blames the version before it or shows the commit in the graph.
- Image diff side by side, as a swipe or as an onion skin, for PNG, JPEG, GIF, WebP, HEIC, TIFF, SVG, PDF and more.
- Open a file in your diff tool, editor or default app.

### Sidebar

The sidebar and the detail panel float over the history. Drag their edges to resize them, double-click an edge for the default width; the buttons at both ends of the toolbar, ⌃⌘S and ⌥⌘I hide and show them, and dragging an edge past its minimum width collapses the panel.

The sidebar is ordered by how often you need things:

- **Worktrees** — every worktree with its branch and how many changes it has; click shows its HEAD in the history, double-click switches to it. The + creates a new worktree.
- **Tags** and **Stashes** — lists in a popover with a filter, to jump to, check out, push, apply, pop or drop; tags switch between all, local only, remote only and diverging. A stash shows its staged and unstaged changes, untracked files included.
- **Local** — your branches with ahead/behind counts, grouped into folders by their prefix (`feature/`, `fix/`, …). A branch checked out in another worktree is marked. Click shows the branch, double-click checks it out. Its context menu lets you choose a remote branch as its upstream or remove the current upstream. The + creates a branch.
- **One section per remote** — its branches, likewise in folders, plus **Add Remote…**. Its header shows when the remote was last fetched, a small spinner while it is fetched, and a warning when its last fetch failed, with Git's message as tooltip; its menu fetches just that remote.

Every row has a context menu with what it offers: fast-forward, checkout, merge, rebase, pull, push, rename, upstream, create worktree, delete, fetch, edit or remove a remote, lock or remove a worktree, and more.

The sidebar works from the keyboard and with VoiceOver: arrows move and fold sections and folders, typing jumps to a name, space does what a click does, ⏎ what a double-click does, and ⌃⏎ opens the row's menu.

### Branches, remotes and tags

- Fetch all remotes ⇧⌘F, one remote, with pruning, or tags only; optional automatic fetching every time the app becomes active (switching back within a few seconds does not fetch again) and periodically, less often on battery and never in Low Power Mode. While a repository fetches, its tab glows, and the light moves across the tab as the fetch progresses.
- Pull ⇧⌘L as configured, fast-forward only, merge or rebase; pull a branch that is not checked out.
- Push ⇧⌘U, push and set the upstream — also for a branch that is not checked out, from its menu — push tags. A rejected push offers Pull & Push or Force Push, which overwrites with `--force-with-lease`.
- Fast-forward any local branch to its upstream or to HEAD without checking it out.
- Fast-forward and rebase carry uncommitted changes along, as pull does.
- **Delete Branches…** removes a branch everywhere at once, locally and on its remotes, and shows whether its commits exist anywhere else.
- Add, edit and remove remotes.
- Create lightweight or annotated tags, push, fetch and delete them; one Delete removes a tag here and, where a remote has it, offers to remove it there too. The tag panel and its menus offer the same remotes. If Git rejects a push because the remote tag already exists, GitBonsai asks before replacing it.

### Rebase, history editing and conflicts

- **Interactive rebase** in a sheet: reorder by drag or ⌥↑/⌥↓, pick, reword, edit, squash, fixup or drop with a single key, and watch the result in a live preview. The list starts as Git proposes it with your configuration, `fixup!` commits sorted in with `rebase.autoSquash`; dependent branches move along (`--update-refs`) and local changes are stashed for the rebase.
- **Rebase onto a commit with a detected base.** For a branch whose base was rewritten or merged, GitBonsai finds where its own commits start — the tip of the branch it was stacked on, commits that already arrived squashed upstream, or the fork point of a rewritten upstream — and rebases only those with `git rebase --onto`. When the base is ambiguous it falls back to a plain rebase; a toast names the commits it left out, and the interactive sheet shows every choice.
- **Edit Commit Message** (⌘E) in place, **Squash Commits…**, **Move up/down**, **Drop Commit…**, reset (soft, mixed, hard), cherry-pick onto the current branch and revert from the commit menu.
- A toast when an action stops on conflicts, naming how many files conflict, with the working directory selected to list them; while conflicts are open, the working directory row stands out in the history and the file list offers "Resolve all".
- A banner for a running rebase, merge, cherry-pick or revert with its step, its live conflict count, Abort and one button that leads on: Resolve Conflicts while conflicts are open, Mark resolved once all are resolved on disk, Continue, or Skip when the resolution left the step empty. At an edit stop the commit form turns Amend on by itself. Meanwhile menu entries that would move HEAD or rewrite history stay disabled and say why.
- A **conflict view** that steps through changes (⌥⌘↑/⌥⌘↓), merges simple conflicts by itself — also for several files at once from the file list's menu — resolves the remaining ones as ours, theirs or both in either order, shows the base, and marks files resolved — or a **merge window**: your branch and their branch as diffs against the base beside the editable result, with syntax colours, bands that show where each change goes, big buttons to take a change, add the other side below it or take it out again, and non-conflicting changes of one side or both at once — or your own merge tool.
- A conflicted file you resolved in your editor, or git's rerere resolved as you did before, shows as resolved with its result, to mark resolved or to bring its conflict back. No action on several files overwrites it.
- Conflicted files in the file list, one or several at once, and all of them from "Resolve all" in the Conflicts section: accept the version of a branch by its name, keep or delete a file one side deleted, mark as resolved or bring the conflict markers back, compare against the base or either side, and list the commits behind the conflict.
- **Status bar** with the running or last git command, the number of commits and the repository's size, and load times on request; a right-click chooses what it shows, and the View menu turns it off and on.
- **Undo** in the status bar for checkout, reset, merge, rebase, cherry-pick, revert, amend, branch and tag deletion, removing a remote and interactive rebases.

### Worktrees

- The Worktrees + starts at the commit currently shown as HEAD in this worktree. Enter a new branch name to check it out in the new worktree, or leave the name blank for a detached worktree. Choose a remote branch in the sidebar or a history pill that identifies a single remote branch to start the worktree there. The form suggests the branch name if it is available locally.
- Switching to another worktree keeps the tab and only changes what it shows, so it is instant; a tab that already shows that worktree comes to the front.
- The sidebar shows at a glance which branch is checked out where, and checking out such a branch switches to its worktree instead.
- Lock, unlock and remove worktrees, removing their branch along with them if you want; a worktree whose folder is gone is removed from its own menu.

### Command bar and keyboard

- The **command bar** (⇧⌘P) runs every command of the menus and the context menus by name.
- Tabs for several repositories (⌘T, ⌘W, ⌃⇥ and ⌃⇧⇥ or ⇧⌘] and ⇧⌘[, ⌘1…⌘9), Reopen closed tab ⇧⌘T, Open Repository ⌘O, Clone ⌥⌘N, New Branch ⌘B, Open in Terminal ⌥⌘T, Open in Editor ⇧⌘E, Show in Finder ⇧⌘R, also from the toolbar's Open Editor and Open In… buttons.
- A new tab shows your favourite and recent repositories beside one column per repository folder, with one search over all of them; the star on a row, or its menu, pins a repository to Favourites. New Repository… creates one with `git init` in a new or existing folder, and Clone… searches the signed-in GitHub account's repositories, its organisations' included.
- Shortcuts follow your keyboard layout.

### Settings

- **General:** appearance, history order, language, the folders whose repositories a new tab suggests, and the automatic update check.
- **Apps:** your editors and terminals, the default one, and which appear in the "Open with" choices.
- **Git:** which git binary to use, with the features it is too old for, the merge tool, and automatic fetching.
- **Accounts:** sign in to GitHub with a code entered in the browser; the token stays in the Keychain. Several accounts are possible, each shown with its profile picture; a repository uses the one named like its owner, otherwise the first.
- **Avatars:** initials only, pictures from the remote host (GitHub, GitLab), or also Gravatar. Signed in to GitHub, authors of private repositories get their pictures too.

## Quality of life

Things that usually take several git commands, done in one step:

- **Checkout carries your changes.** Switching branches stashes uncommitted work, switches and brings it back; if it conflicts, the stash stays and the app says so.
- **Checkout and fast-forward** a branch to its upstream in one go, or for a branch that diverged choose between resetting to the upstream and just checking out, with the number of commits that would be lost.
- **Checkout a remote branch** creates the tracking local branch.
- **Rebase an outdated branch** onto main after its base was merged or rewritten, without replaying commits that are already there.
- **Stash and try again** when local changes block an action.
- **Pull a branch you are not on**, and for a diverged one offer to check it out and pull, reset it to its upstream, or switch to the worktree that has it.
- **Delete a branch everywhere** — locally and on every remote — from one sheet.
- **Undo** the last checkout, reset, merge or rebase from the status bar.

## Logs and diagnostics

GitBonsai writes what it does to the macOS unified log: commands you start, every git call with its duration and exit code, history and diff loads, tab and worktree switches, settings changes and the failures it shows. To read the last hour in Terminal:

```bash
log show --predicate 'subsystem == "app.gitbonsai"' --last 1h --info --debug
```

Help → Export diagnostics… writes the same entries, the versions of GitBonsai, macOS and git, and settings that identify no one into a zip file for a bug report, optionally with repository paths and branch names replaced by placeholders. Nothing is sent anywhere. macOS shows paths, branch names, commit messages and git's output as `<private>`, in the export too, unless the Mac is set up to log private data.

## Install

Download the DMG from the [latest release](https://github.com/daberni/gitbonsai/releases/latest), open it and drag GitBonsai into Applications. GitBonsai needs macOS 26 and git 2.38 or later.

Builds that are not notarized are signed ad hoc. macOS then refuses the first launch: open **System Settings › Privacy & Security** and choose **Open Anyway** for GitBonsai once.

GitBonsai updates itself: it checks for a new release once a day, if you allow it on the second launch or in Settings, and **GitBonsai › Check for Updates…** checks right away. Each update is verified against the signing key built into the app before it is installed.

## License

GitBonsai is free for personal and other noncommercial use under the [PolyForm Noncommercial License 1.0.0](LICENSE). Use for work at or for a company needs a commercial license; see [COMMERCIAL.md](COMMERCIAL.md).

GitBonsai uses the `git` installed on your Mac as an external program; it does not bundle git. The text viewer bundles CodeEditTextView, tree-sitter and tree-sitter grammars under their MIT, BSD and Apache licenses; [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) lists them with their license texts, and the app carries the same file.

## Development

Building, testing, benchmarks, profiling and releases are described in [docs/development.md](docs/development.md).
