# GitBonsai — Architecture

See also: [Feature overview](feature-overview.md) · [Screens](screens.md) · [Flows](flows.md) · [Git operations](git-operations.md)

## 1. Layers

| Layer | Target | Depends on | Responsibility |
|---|---|---|---|
| Engine | `GitEngine` | Foundation | Process runner, models, parsers, the `Repository` and `Worktree` facades, file watching |
| Layout | `GraphLayout` | `GitEngine` | Incremental lane layout of the commit graph, row diffs for in-place refreshes; pure functions over `Commit` values |
| Hosting | `Hosting` | Foundation, Security | Hosting services the app signs in to: accounts with their tokens in the Keychain (`HostingAccounts`, `TokenStore`) and one `HostingProvider` per service for sign-in, the token's login and pull requests (`PullRequest`, `PullRequestSource`). `GitHubProvider` is the first: device-flow sign-in and the GraphQL API; GitLab and Bitbucket join as further providers on the same account model. Not git, so not in `GitEngine`; every request goes through one `HTTPTransport` that logs it |
| Avatars | `Avatars` | Foundation, `Hosting` (remote URLs, `HostingAuthorization` to read a repository with the signed-in account) | Author avatars from the remote host (GitHub, GitLab) or Gravatar, and GitHub owner pictures by login (remotes, signed-in accounts), with memory and disk caches |
| Text | `TextViewerModel` | Foundation, swift-tree-sitter, tree-sitter grammars, `TreeSitterScanners`, the vendored `TreeSitterSCSS`, `TreeSitterXML` and `TreeSitterProperties` | The text viewer's model: decoding and line index (`TextDocument`), line/column selection, find, syntax highlighting by file extension (`SyntaxLanguage`, `SyntaxHighlighter`, an actor that parses once, then again only around each edit, and answers highlights per range) |
| Core | `GitBonsaiCore` | `GitEngine`, `GraphLayout`, `TextViewerModel`, `Hosting` | Everything that decides what happens in a tab, without AppKit or SwiftUI: tab state (`RepositoryState`, `RepositorySnapshot`, `HistoryModel`, `WriteQueue`, `UndoHistory`), repository reads coordinated by `RepositoryLoader`, use cases with their delegate protocols and `ActionRunner`, the values a sheet is asked with and answers (`CreateWorktreeUseCase.Target`, `RebasePlan`, …), the rules for what can run now (`CommandRules`, `CommandRules.Blocker`), the panel view models |
| App | `GitBonsai` | all of the above, CodeEditTextView, AppKit | Windows and tabs, repository presentation (`RepositoryViewModel`, `CommitSearchViewModel`, `SidebarModel`), history, diff, sheets, preferences (`AppSettings`, stored through `Persistence`) and their window, command bar, and every menu and command with its title, glyph and shortcut: everything that shows what Core decides; the app's string catalog and assets; `main.swift` builds the `AppContext` |
| Benchmarks | `Benchmarks` | `GitEngine`, `GraphLayout`, `TextViewerModel` | The performance budgets: engine work in process, the app's paths from its signposts in a launched app |

Rules: `GitEngine`, `GraphLayout`, `Avatars`, `Hosting`, `TextViewerModel` and `GitBonsaiCore` import neither AppKit nor SwiftUI; the compiler keeps Core from naming any app type. Core marks `package` only what the app uses; `package` keeps it out of any product's public interface. Where a Core type needs AppKit, the AppKit part is an app-side extension or a separate app type: `UndoButton` shows `UndoHistory`, `NSImage+Icons.swift` gives a `Worktree` and a pill’s `RefKind` their icon, `RefText` draws a `RefString`, `AppDelegate` applies the stored appearance, `ExternalApps` finds and opens the apps. Tests reach the app through `@testable import GitBonsai` and Core through `@testable import GitBonsaiCore`; nothing links the app. Every repository read and write is a `git` command run by `GitRunner`; nothing is reimplemented that git itself provides. [git-operations.md](git-operations.md) lists the command behind every operation.

The app is AppKit with SwiftUI for self-contained forms and panels; section 1.1 states the rule.

Text in the app shows through `TextViewer`: CodeEditTextView (MIT) lays out, draws only the visible lines, read-only unless a caller lets it be edited; the gutter with line numbers or a caller's side column (`TextViewerSideColumn`) and the washes, marks and invisibles behind the text (`TextViewerDecoration`) are views of their own that follow its line positions, so copy never takes them along. `LinePositions` is the one source for where a line stands and how tall it is, also far from what is laid out: whatever sits beside the text, scrolls to a line or stacks several texts asks it instead of multiplying a line number. While lines wrap, the rows of each line that may not fit are counted without laying the text out, plain ASCII by its columns and everything else by CodeEditTextView's typesetter, and the viewer hands these heights to CodeEditTextView, which would otherwise learn a line's height only when it scrolls into view. The merge columns never wrap: their bands, connectors and synchronised scrolling need the lines side by side. CodeEditTextView comes from our fork, based on upstream's unreleased branch `update-main`, which we maintain and release ourselves: upstream has had no release since 0.12.1 in July 2025. That branch draws the text in tiles instead of a view per row; the fork looks up and draws only the part of a row that is in view, so a line of several hundred thousand characters shows whole and can be edited, and asks for colours as it draws. Colours never go into the text storage, since each change there lays the line out again: `TextViewerHighlighting` keeps them beside the text. Highlighting parses the file off the main thread and colours the lines in view plus a margin as they scroll in. An edit updates only what it touched: the text storage reports it once the text view counts the same lines, `TextDocument.replace` and `LinePositions` take over the changed lines, and tree-sitter parses again around the edit, so typing costs little more in a long file than in a short one. `TreeSitterScanners` compiles the external scanners of the CSS, JavaScript, Python and YAML grammars, whose manifests leave them out when built as a dependency; `TreeSitterSCSS` vendors the SCSS grammar, which ships no Swift package; the grammars' highlight queries are copied into `TextViewerModel/Resources/queries` at the pinned versions. Third-party licenses are in `THIRD_PARTY_NOTICES.md`, which the app bundle carries.

The diff is one such text, whether it shows one file or two hundred. `DiffFile` holds what one file shows (its read, modes, expanded lines, colours), `DiffText` lays all files out as one document, and `DiffTextView` shows it. The header of the file at the top stands above the text; the next file’s header slides up, pushes it out and takes its place, so jumps never have to allow for it, and one file is only a list of one. What applies to every file (invisibles, whitespace, wrapping, the steps through hunks, closing) stands in the topmost row: the header of a single file, or the bar over several. The other file headers, hunk headers, the rows over hidden lines, notices, images and messages stand over spacer lines: lines of the text without content whose height (`TextViewer.Content.spacers`) keeps the room. Only the views in sight exist, reused while scrolling, and a file's syntax colours are asked for when it comes into view, so opening, scrolling and resizing cost what is on screen. A selection stays among lines that follow each other in the file: it ends where lines are hidden and at the end of the file. The conflict view, the merge window and the history window use the same `TextViewer`.

Editing a file does not change that text. `FileEditor` lays a second `TextViewer` with the whole file, without its changes, over the diff until editing ends; the tab creates it for each edit. The document carries what the text leaves out (encoding, byte order mark, which lines end with CR LF, the final newline) through every edit; `EditableText` writes the bytes back with it and refuses files that would not come back the same; `EditFileUseCase` reads and saves them, and `Worktree.write` replaces the file only when it still holds the bytes that were read. Whatever would close the editor (another file or commit, a worktree switch, closing the tab or window, quitting) goes through `FileEditor.leave` or `settle`, which ask about unsaved edits. Conflict decisions and lines typed into the merge window live in the `ConflictSession` of the file until it is marked resolved; what closes the tab or changes its worktree asks about them through `ConflictViewController.settle`, and the session keeps the bytes the file held when its conflict was read, so the result replaces nothing else without a question.

Side by side, a hunk is one spacer line of that text (`DiffText.Part.sides`), as tall as its taller side. `DiffSidesView` lies over the text and shows two more texts there, the old and the new version (`DiffPane`, a `TextViewer` with the lines it shows), and between them the bands. Headers, gaps, jumps and the overview therefore work as for an inline diff, and files of all modes mix in one selection. `DiffSides` holds the lines of both sides and which ones are opposite each other (`ChangedRange` in Core). The main text scrolls, the sides follow. Where a change is longer on one side, `DiffSlide` works out from the scroll position how far the shorter side is moved down; the spacers above and below the hunk take up the difference, so nothing else moves. Below `Theme.Diff.sidesMinimumWidth` the file is laid out inline while its mode stays chosen.

### 1.1 AppKit and SwiftUI

Decided after the settings spike (`docs/spikes/settings-swiftui.md`).

**AppKit** for the main window and everything inside it: window, tab row in the title bar, toolbar, sidebar, history table and graph, detail panel and file lists, diff and conflict views, popovers with custom rows, the command bar and the interactive rebase sheet. These need custom CoreGraphics drawing, virtualized lists of up to 100k rows, precise focus, key and click handling. The main window is expected to stay AppKit.

**SwiftUI**, hosted in AppKit through `NSHostingController`, for self-contained forms and panels that are mostly standard controls: the settings window today; candidates are the welcome page, form sheets (clone, new branch, failure) and future side panels.

Rules for SwiftUI surfaces:
- The window, its lifecycle and its toolbar stay AppKit; SwiftUI fills the content (the app starts through `main.swift` and `AppDelegate`, so SwiftUI scenes are not used).
- State goes through a small `@Observable` model that reads and writes the existing stores (`AppSettings`, controllers); no second copy of state.
- Design tokens come from `DesignTokens+SwiftUI.swift`; no literal sizes or colours, as in AppKit.
- Text is `LocalizedStringResource("key", defaultValue: "…", bundle: .module, comment: …)` with semantic keys.
- Every interactive control has an accessibility identifier, so GUI tools can find and press it through the accessibility tree.
- Content-sized windows measure the form (`onScrollGeometryChange`) and cap the height.

Never mix the two inside one surface beyond a hosted view; a SwiftUI view per commit or per list row in the main window is ruled out.

### 1.2 Contexts

`AppContext` exists once per launch. Each open tab has a `TabContext` for the app and a `RepositoryContext` in Core for repository actions.

Dependencies are passed by initializer, never looked up: there is no shared instance, service locator or global mutable service state. Static constants and pure helpers are fine.

| Created by | Service | Passed to |
|---|---|---|
| `main.swift` (composition root) | `AppContext`: `Persistence` (the defaults domain), `AppSettings`, `Pasteboard`, `Trash`, `AvatarStore` (cache folder and network transport), `AccountsModel` (around `HostingAccounts` with the Keychain store and the network transport; tabs pass it to their loader as the `PullRequestSource`), `TraceSink` (`os.Logger`), `SessionStore`, `RepositoryDiscoveryStore` | `AppDelegate` |
| `AppDelegate` | `SettingsWindowController` (on first use) | `MainWindowController` gets a closure that opens it |
| `MainWindowController` | `CommandBarController`, the current `CloneSheet`, `WelcomeView`; per repository tab its `RepositoryViewModel` and one `TabContext` around it | `RepositoryViewController(context:)`, which also gets the command bar |
| `TabContext` (app) | `TabLifecycle`, `Toast`, the tab's `Prompting` (`ActionPrompter`), and `repositoryContext` | every controller of the tab, by `init(context:)` |
| `RepositoryContext` (Core) | the tab’s `RepositoryState`, shared write queue, undo offer and settings | the tab's use cases, by `init(context:)` |

- A use case decides the flow and shows nothing. What it has to ask and tell is its delegate protocol, declared beside it in Core (`PullDelegate`, `CreateStashDelegate`, …): decisions are `async` methods that return a domain value (`…Should…` a `Bool`, otherwise an enum of choices or an optional value, nil when the user left it), outcomes are `…Did…` methods. Methods carry no sender and start with the type's name, so one object can answer for all of them. A type with several small operations reports their failures through one `…DidFail(_ operation:, _ failure:)` with an `Operation` enum; a way forward a dialog offers arrives as a closure (`retry:`, `undo:`). A use case that starts another one refines that one's delegate (`PushDelegate: PullDelegate`).
- `RepositoryViewController` wires the tab’s use cases and answers their delegates in `RepositoryViewController+<Subject>.swift`. A controller that owns an interaction can handle its outcome directly. For example, `ConflictViewController` catches a failed resolution. Delegates choose the UI for each decision or outcome.
- `Prompting` is the app's one way to ask and tell in a tab: forms (`FormSheet`), confirmations, save locations, failure reports and toasts. Its convenience methods cover shared interactions such as a confirmation with one action and Cancel. A question of a tab in the background waits until the tab is shown again. A confirmation is a `Confirmation` value (title, names, info, buttons each with the choice it stands for, Return key, optional checkbox) answered with the chosen button's choice, and `ActionPrompter` shows it in a `DialogSheet`, the app's own sheet in place of `NSAlert`, whose buttons accept no colour. Failures and forms use the same sheet: a failure adds a warning glyph and git's output, `FormSheet` adds the fields. A sheet gets its options from a value and runs on the tab’s window from `TabLifecycle`. Rebase, remote and branch deletion return an answer. The branch and worktree entries open the same sheet. On submit, the repository controller routes branch creation to `CreateBranchUseCase` and worktree creation to `CreateWorktreeUseCase`. The latter runs one `git worktree add` for an existing branch, a new branch or a detached HEAD.
- `CommitFormController` owns the commit form and passes the selected operation, message and sign-off to `CommitUseCase`. `TagPanelSource` and `StashPanelSource` supply rows and actions to `PanelController`. The repository controller wires each list to its context menu.
- Use cases take the repository, the target worktree, the live `RepositoryState`, or the write context their operation needs. The repository loader publishes its reads into the shared state and is told of action outcomes through the `RepositoryContext` and reads again. The app builds its history search and sidebar from that state. Fetch uses one observer for toolbar, automatic and push-initiated requests.
- Writes requiring serialization run through `RepositoryContext.write`, queued in the tab's `WriteQueue`: one at a time, so two writes never race for git's index lock or record each other's undo point; one started meanwhile waits its turn. The same operation already waiting is not queued twice, and a waiting write can be cancelled; both end with `CancellationError`, which `Prompting` does not report. A decision is never awaited inside a write. With an undo scope `write` records the undo point the status line offers. A normal checkout, branch creation with checkout, and checkout before a pull all use the tab’s `CheckoutUseCase`. It stashes local changes, switches and restores the stash within one queued write. A switch failure and a subsequent restore failure retain their own diagnostics. A retry in `ActionRunner` leaves its stash in place when the retried operation is still in progress. When checkout switches to an existing tab, that tab handles the checkout workflow. Fast-forwarding another worktree’s branch in place uses the initiating tab’s queue and the target worktree’s Git runner.
- `ActionRunner` is the usual way an action writes: through the gate, then a refresh, and a failure handed to the caller as an `ActionRunner.Failure` value: git's error, with a closure that stashes and retries when local changes block the command, or a stop on conflicts with the conflicted files. The caller passes it to its delegate. GitEngine reports plan errors as `RebasePlanError`. The app supplies their text. A failed Git process carries its original output in `GitError`. Changes left in a stash are one value, `ChangesLeftInStash`, wherever they arise. Each use case that can leave them (checkout, pull, upstream update, fast-forward, rebase, interactive rebase) tells its delegate through its own method; the retry with the changes stashed tells whoever started it, which is the failure sheet's button. The app tells them all in one place. A use case that does not write through `ActionRunner` (pull, push, checkout) tells its delegate the plain `Error`. Fetch returns its error directly to the interactive caller, automatic scheduler or push recovery. `performOrForce` asks its `shouldForce` closure before overriding a refusal git allows to override (an unmerged branch, a worktree with changes). A use case whose write returns more than success or failure (a pull, an update after a checkout, a commit, an interactive rebase) calls `write` itself and tells its delegate its own outcomes.
- `TabLifecycle` owns visibility and the end of a tab: it holds the file watcher's `TabReconciler` and the `AutoFetchScheduler`, and `close()` stops both, the view model's loading and observers, and answers every waiting question with no window.
- Names say what a type owns. `…Controller` (and `…ViewController`, `…WindowController`) owns views or windows. `…UseCase` runs one git operation and leaves its questions to its `…Delegate` (`FastForwardUseCase`, `PullUseCase`, `PushUseCase`, `CheckoutUseCase`). `…ViewModel` holds state that views show (`RepositoryViewModel`, `CommitSearchViewModel`); a plain noun holds shared state (`RepositoryState`, `UndoHistory`).
- Core says what is the case as a value; the app words it. Why something cannot run (`CommandRules.Blocker`, `InteractiveRebaseUseCase.Blocker`), what a sheet or list notes (`InteractiveRebaseUseCase.BaseNote`, `RewordUseCase.Note`, `RemoteTagNote`, `RefCatalog.Item.Note`) and which of several values is meant (`DiffMode`, `OperationProgress.Kind`, the engine's `HistoryOrder` and `RebaseBase.Reason`) are enums and structs below the app; the title, tooltip or sentence is an app-side extension near the UI that uses it, with its key in the app's catalog. Core provides typed status and operation results, and errors with their original data. The app builds the status line, summaries and failures.
- Custom sheets share AppKit presentation and sizing helpers. Each dialog owns its input, result and dismissal. Clone and branch/worktree creation show progress and recoverable failures in the open form.
- Each repository snapshot includes the configured remotes and their fetch URLs. Fetch, upstream status, the sidebar and tag comparison share that list. Tag comparison queries remote tags when the panel needs them.
- `RepositoryLoader` reads the current `OperationProgress` with the repository snapshot. The banner renders that state, commands use its operation kind and the conflict view gets its sides from the same model. The banner delegate forwards tab interactions such as opening Amend or selecting HEAD when the operation ends.

### 1.3 Commands and menus

Core owns Git workflows and their availability rules. A use case contributes UI entries through extensions compiled into the app target. For example, the Fast-Forward command bar choices and context menu entries ask the same model whether a target is eligible and bind the same use case action. The app decides whether an unavailable target is hidden or shown with a reason.

- **Command bar.** `RepositoryViewController.allCommands()` builds one `CommandRules.State` and asks its list of `CommandProvider`s in order: the use cases and views that can answer alone, and the tab itself. The tab provides the commands that need more than one of its parts, such as Go to Ref, Edit Commit Message or the panel toggles. The window adds its own commands. The main menu looks up commands by ID.
- **Context menus.** The controller assembling a branch, commit, tag, stash or worktree menu lists its contributors at that call site. Each implements the subject’s protocol and returns `MenuSections`. Combining sections preserves contributor order within groups such as navigation, integration and removal. A use case can contribute to several subjects.
- **History.** Row and pill menus share the same composition. Commit contributors receive a `CommitMenuContext`: the commit, its pills, the selected pill if any, and the tab's `RepositoryState`. Branch contributors use `BranchMenuContext` to share reachability and account for a remote branch displayed on the same pill. Tag and worktree contributors take their inputs directly.
- **Other surfaces.** Toolbar and remote menus ask their owners directly. `FileMenus` combines file operations for the selection. `MenuAdapter` renders the resulting entries as native AppKit menus.

## 2. GitRunner

`GitRunner` is an actor per repository path. Each worktree gets its own runner, because `git -C <worktree>` decides the working tree.

### 2.1 Environment

| Variable / option | Reads | Writes | Purpose |
|---|---|---|---|
| `GIT_TERMINAL_PROMPT=0` | ✅ | ✅ | No hang on credential or passphrase prompts; credentials come from the credential helper or the SSH agent |
| `GIT_OPTIONAL_LOCKS=0` | ✅ | – | Reads take no optional index locks, so they do not disturb writes; index-refreshing reads (below) take them |
| `LC_ALL=C` | ✅ | ✅ | Stable English messages that error matching can rely on |
| `-c core.quotepath=off` | ✅ | ✅ | Unicode paths unescaped |
| `-c color.ui=never`, `-c color.<command>=never` | ✅ | ✅ | No ANSI sequences in parsed output or in the messages error matching reads |
| `-c log.showSignature=false` | ✅ | ✅ | No signature output in `log` |

The git binary is `GIT_BONSAI_GIT` if set, else the one chosen in Settings › Git, else the first of `/opt/homebrew/bin/git`, `/usr/local/bin/git`, `/usr/bin/git`. Aliases are never used; every command is a built-in git command with its full name.

### 2.2 Concurrency

- **Reads** (`run`, `stream`) run concurrently.
- **Writes** (`runWrite`) run one at a time per working tree through `IndexLockQueue`, whichever runner or tab starts them.
- **Index-refreshing reads** (`runRefreshingIndex`): `git diff` against the working tree rewrites stale stat information under `index.lock` and ignores `GIT_OPTIONAL_LOCKS`, so these reads wait in the same queue as writes. `git status` runs there as well, without `GIT_OPTIONAL_LOCKS=0`: it writes back refreshed stat information and the untracked cache (with `-c status.showUntrackedFiles=all`, since git uses the cache only for the configured mode), which keeps status fast on large working trees.
- **Streams**: `stream(_:)` yields stdout chunks as `AsyncThrowingStream<Data, Error>`. Cancelling the consuming task terminates git; a non-zero exit ends the stream with `GitError` carrying the full stderr.
- **Timeouts**: none, except the remote tag status, which gives up after 10 s.

### 2.3 Command log

Every invocation is recorded as a `GitCommandLogEntry` (arguments, exit code, duration, stderr), the last 500 per runner. The app shows the command of each action and its duration in the status bar; a panel that lists the whole log is planned (backlog: "Command log").

## 3. Formats

Parsers consume machine formats only, and each has fixture tests against real repositories built in the tests.

| Data | Command | Parser |
|---|---|---|
| History | `git log --format=<each field ended by NUL> [--topo-order] --branches --remotes --tags [HEAD]` plus the stash commits | `LogParser`, incremental per chunk; fields are hash, parents, author name, email and date, committer name, email and date, subject, body |
| Refs | `git for-each-ref --format=…` | `RefsParser` into a `RefListing` |
| Status | `git status --porcelain=v2 -z --branch --untracked-files=all` | `StatusParser` (ordinary, renamed, unmerged and untracked entries, branch headers) |
| Diff | `git diff -p --no-color --no-ext-diff -M …` | `DiffParser`, hunks with lines and "No newline at end of file" |
| Worktrees | `git worktree list --porcelain -z` | `WorktreeParser` |

Hunk staging sends the file header and one hunk to `git apply --cached [--reverse] --whitespace=nowarn -` on stdin; discarding a hunk uses `git apply --reverse`. The interactive rebase writes its own todo list through `GIT_SEQUENCE_EDITOR` and its prepared messages through `GIT_EDITOR`, both small scripts in `git rev-parse --git-path gitbonsai-rebase` (see [Flows › Interactive rebase](flows.md#9-interactive-rebase)).

## 4. File watching and refresh

- **Sources**: `RepositoryWatcher` runs FSEvents on the working tree and the common git directory, found with `git rev-parse --absolute-git-dir`. `WatchScope` ignores objects, lock files and reflogs other than the stash. The watcher reports which working tree files a burst touched; `TabReconciler` drops the burst when `git check-ignore` ignores all of them (`Worktree.ignoresAll`), checking bursts one after another, so a build writing into `target/` or `node_modules/` refreshes nothing, with the ignore rules as they are at that moment.
- **Bursts**: events are gathered until 0.2 s pass without a relevant event, and for 1 s at most after the first one, so a long build cannot hold changes back.
- **Own writes**: a burst that falls inside one of the app's own writes (`WriteActivity`), or within 0.5 s after it, is dropped; the write refreshes the tab itself.
- **Reconcile**: a tab is reconciled when it becomes visible, when the app becomes active, after a burst and after every fetch. `TabReconciler` and `RefreshCoalescer` gather triggers that arrive together into one refresh. The refresh reads status, refs, stashes and worktrees side by side and runs `git log` only for commits that are not loaded yet; `HistoryRowDiff` applies the difference to the shown rows instead of reloading the table.
- Only the visible tab is reconciled; hidden tabs catch up when they become visible.

## 5. History pipeline

```
git log (stream) ─▶ LogParser.feed ─▶ GraphLayout ─▶ LogLoader batches ─▶ RepositoryLoader (main actor)
                                                                                  │
                                                               NSTableView (virtualized, HistoryViewController)
                                                                                  │
                                                               GraphRowView draws lanes, nodes and labels with CoreGraphics
```

1. `Worktree` streams `git log`; `LogParser` yields `Commit` values as soon as a record is complete.
2. `GraphLayout` keeps only the active lanes and returns a row per commit with its lane, colour and edges to the next row. Memory per row is constant. A lane keeps its colour from fork to merge.
3. `LogLoader` hands rows over in batches: the first after a screenful (300 commits) or 50 ms, later ones after 500 commits or 100 ms. On opening, status, stashes and the log start off the main actor while the window is still being built. The table inserts them and asks only for visible rows.
4. `GraphRowView` draws lanes, edges, nodes, ref pills and text directly. There is never one view per commit.
5. Refs, avatars and worktree HEADs come from separate queries and are merged into the rows by commit.
6. The working directory row is a synthetic first row with HEAD as parent; it appears only when `git status` reports changes. Stashes appear as nodes on the commit they were made on.

There is no on-disk cache: every open streams the history from git.

## 6. Concurrency model

| Level | Isolation | Content |
|---|---|---|
| `GitRunner` | actor per worktree path | Processes, command log |
| `IndexLockQueue` | one per resolved working tree, process-wide | Order of writes and index-refreshing reads |
| `Repository` | `Sendable` facade | Runs what all worktrees share (refs, remotes, stashes, config, fetch, push) in the common directory, where `HEAD` names no worktree's checkout |
| `Worktree` | `Sendable` value | Runs what needs a working tree (HEAD, index, files: status, log, commit, checkout, rebase, stage) on that worktree's runner; its `repository` is shared |
| `RepositoryWatcher` | own dispatch queue | FSEvents and bursts |
| `RepositoryViewModel` and controllers | `@MainActor` | Loaded history, status, refs and worktrees of a tab; the controllers own one interaction each |
| Views | main actor | AppKit |

Operations are `Task`s; streams are cancelled when a tab closes or switches worktree.

## 7. Errors

- `GitError` carries the arguments, the exit code and the full stderr.
- A failed action shows a failure sheet with a short sentence and the complete git output behind "Git Output". Known cases get actions: conflicts show the operation banner and the conflicting files; local changes that block a cherry-pick, revert, merge or rebase offer to stash them and retry; a non-fast-forward push offers `--force-with-lease` after asking.
- A failure is never silent: the status line shows the failed command.

## 8. Performance

Budgets are benchmarks, not tests: `swift run -c release Benchmarks` (see [development.md](development.md)).

| Measure | Benchmark | Where | Budget |
|---|---|---|---|
| Opening a 100k-commit repository until 300 history rows are laid out | `history.open300` | app, signpost `repository.open` | 100 ms |
| `GraphLayout` over 100k synthetic commits | `layout.100k` | in process | 2 s |
| A commit search that matches nothing in 100k commits | `search.100k.miss` | in process | 300 ms |
| The file list handed 10,000 rows until it draws them | `files.10k.firstRows` | app, signpost `files.load` | 100 ms |
| The diffs of 200 files, of one 5,000-line hunk and of 1,000 hunks, inline and side by side, from selecting the files until the first screen draws | `diff.open.200files`, `diff.open.hunk5k`, `diff.open.1000hunks`, each also as `diff.open.sides.…` | app, signpost `diff.show` | 500 ms |

The app cases launch `GitBonsai Dev.app` isolated through `scripts/launch-dev.sh` once per iteration and read the interval from `log stream --signpost`; they include a real launch's cold caches.

Long-running work emits signpost intervals through `Signposts` (subsystem `app.gitbonsai`, Points of Interest): `repository.open` (until the first 300 rows), `history.load`, `history.refresh`, `diff.load`, `diff.show` (until the diff draws), `files.load` (until the list draws), `fileHistory.load`, `blame.load`, `fetch`, `pull`, `push`, `clone`, `rebase`, `rebase.interactive`, `search`, `discovery`, `avatar.lookup`, `commitGraph.write`, `pullRequests.load`. They are production telemetry for Instruments and the benchmarks; details that name paths or refs are private. `GitRunner` writes one unified-log line per git call (category `git`).

`Benchmarks/baseline.json` holds medians from a developer machine; `--compare` checks against it only locally, while CI measures and uploads its JSON.

`scripts/make-synthetic-repo.sh <folder> 100000` creates a 100k-commit repository with branches and merges for checks by hand in the app.

## 9. Verification

The app holds no code for verification; checks reach it through its ordinary dependencies or from outside.

- Snapshot tests render the main screens and sheets off screen in light and dark and compare them with references recorded locally on the machine (`SnapshotTests`, `Snapshot`; [development.md](development.md), Tests and verification).
- `GitBonsaiCoreTests` exercises the repository loader against real Git repositories. App integration tests use `TabFixture` to build a `RepositoryViewController` and drive its command and menu providers. Tests inject answers where the tab would present a prompt.
- Changes are checked in the real app with a GUI tool (Accessibility tree, screenshots) against an isolated launch from `scripts/launch-dev.sh`: a copy of the dev bundle with its own defaults domain, a throwaway home and a fixture repository, in the background by default. The app's traces are in the unified log (subsystem `app.gitbonsai`, `TraceSink`).
- Engine and layout logic is covered by XCTest against fixture repositories that `Tests/GitBonsaiTestSupport/FixtureRepo.swift` builds with git in a temporary folder.
