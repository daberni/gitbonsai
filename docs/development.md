# Developing GitBonsai

How to build, run, test, measure and package GitBonsai. The engine design is in [architecture.md](architecture.md), the git command behind every operation in [git-operations.md](git-operations.md), and the working rules for contributors and agents in [AGENTS.md](../AGENTS.md).

## Build and run

```bash
swift build
swift test --parallel
swift run GitBonsai /path/to/repo
```

To build and run only the repository-loading tests on macOS, use the Core test bundle directly:

```bash
swift build --target GitBonsaiCoreTests
xcrun xctest .build/debug/GitBonsaiCoreTests.xctest
```

The loader tests run against real Git repositories. App integration tests live in `GitBonsaiTests`.

## Benchmarks

`scripts/make-synthetic-repo.sh bench/synthetic 100000` creates a 100k-commit repository with branches, merges and a commit-graph for checks on a large history. `swift run -c release Benchmarks` measures the performance budgets and prints median, min and spread next to each budget; `--filter <text>` picks benchmarks by name, `--json <path>` writes the results, and `--compare Benchmarks/baseline.json` fails when a median is more than 20 % slower than the baseline (`--threshold`; changes under 1 ms, `--min-delta`, never count). The baseline comes from a developer machine, so compare only locally. Laying out and searching 100k commits run in process against `GraphLayout` and `GitEngine`; so do opening a 100k-line file (`text.open100k`: decoding and indexing its lines) and colouring its first 300 lines (`text.highlight100k.first300`: tree-sitter parse plus query) against `TextViewerModel`. Opening a 100k-commit repository until 300 rows are laid out and the file list of a commit with 10,000 files are measured in the app, and so are the diffs of 200 files, of a 5,000-line hunk and of 1,000 hunks until their first screen draws (`diff.open.*`; the app is launched with `-opensChangedFiles YES`, which selects every changed file, and for `diff.open.sides.*` with `-diffMode sideBySide`): the benchmark builds `GitBonsai Dev.app`, launches it isolated through `scripts/launch-dev.sh` once per iteration and reads the `repository.open`, `files.load` and `diff.show` signpost intervals the app emits from `log stream --signpost`, so the numbers include a real launch's cold caches. Fixture repositories are generated once into `.build/benchmark-fixtures`. CI runs the benchmarks nightly and on manual dispatch with `--engine-only` (its runners have no window server), apart from the tests, and only uploads the JSON. To refresh the baseline after an intended change, run `swift run -c release Benchmarks --json Benchmarks/baseline.json`.

## App bundle and releases

```bash
scripts/make-app-bundle.sh
open ".build/app/GitBonsai Dev.app"
```

The script builds the `GitBonsai` release binary and assembles `GitBonsai Dev.app` (bundle id `app.gitbonsai.dev`, its own defaults, macOS 26.0 or later) in `.build/app`, or in the directory given as its argument; `--release` builds `GitBonsai.app` with `app.gitbonsai` instead. Signing, notarization, packaging and the GitHub workflows are in [docs/release.md](release.md). It compiles the app icon `docs/design/app-icon/AppIcon.icon` with `actool` into `Assets.car` (the layered icon macOS 26 renders in every appearance) and writes a classic `AppIcon.icns` with 16–512 pt at @1x and @2x for older surfaces, embeds `Sparkle.framework` in `Contents/Frameworks` with an rpath to it, then signs the framework and the bundle (ad hoc unless `GITBONSAI_SIGN_IDENTITY` is set). It needs Xcode for `actool`.

An ad hoc signature changes with every build, so the Keychain asks again after each install whether the app may read its stored GitHub token. The login Keychain also records a partition per item that only an Apple-issued certificate's Team ID keeps stable; a self-signed certificate falls back to the build's hash and is asked again too. For installs on one's own Mac, a free Apple Development certificate is enough: in Xcode, Settings › Accounts, add the Apple ID, then Manage Certificates › + › Apple Development. Build with its name or SHA-1 from `security find-identity -v -p codesigning`:

```bash
GITBONSAI_SIGN_IDENTITY="Apple Development" GITBONSAI_SIGN_LOCAL=1 scripts/make-app-bundle.sh --release
```

After one last "Always Allow", later installs read the token without asking. `GITBONSAI_SIGN_LOCAL=1` leaves out the hardened runtime and the secure timestamp, which a development certificate cannot give and local installs do not need. Releases keep the Developer ID path in [docs/release.md](release.md).

## Profiling and logs

Long-running work shows as signpost intervals in Instruments' Points of Interest (subsystem `app.gitbonsai`): `repository.open` (until the first 300 rows), `history.load`, `history.refresh`, `diff.load`, `files.load` (until the list draws), `fileHistory.load`, `blame.load`, `fetch`, `pull`, `push`, `clone`, `rebase`, `rebase.interactive`, `search`, `discovery`, `avatar.lookup`, `commitGraph.write`, `pullRequests.load` (asking the hosting service for the branches' pull requests), `textViewer.highlight` (parsing a file for syntax colours), `diff.highlight` (parsing both versions of a file for the hunks' syntax colours). Launch with `scripts/launch-dev.sh --foreground` and attach Instruments to `GitBonsai Check`, or read them with `/usr/bin/log stream --signpost --predicate 'subsystem == "app.gitbonsai"'`. Every git call writes one line to the unified log (category `git`): the subcommand, duration and exit code, and as private data its arguments, folder and on failure the start of stderr; `log stream --level debug --predicate 'subsystem == "app.gitbonsai"'` shows them with the app's other traces. Requests to a hosting service write one line each (category `network`): method, host, status and duration, the path as private data, never headers or tokens. `Log` (in `GitBonsaiCore`) holds the other categories: `command` (a command started from the menu bar, command bar, toolbar, a context menu or a file row; its id's first segment public), `useCase` (every write through `RepositoryContext.write` and every fetch: start, succeeded, cancelled or failed with the git subcommand, duration and the error's kind public), `load` (history loads and refreshes, their failures), `window` (tabs opened, shown and closed, worktree switches, a worktree that disappeared, a folder that is no repository), `settings` (the key public, the value private) and `failure` (the title and text of a failure sheet or toast); diff loads log under `diff`. Paths, ref names, messages, URLs and error text are always private; tokens are never logged. Help → Export diagnostics… reads the process's own entries of the last hour through `OSLogStore(scope: .currentProcessIdentifier)`, which also returns private values as `<private>` unless the Mac logs private data (a configuration profile), so the public parts above are what an export can rely on; `DiagnosticsRedactor` replaces repository paths, ref names and the home folder before `ditto` zips the folder.

## Tests and verification

Views are checked without a window on screen: `SnapshotTests` render the main screens off screen in light and dark (`Tests/GitBonsaiTests/Snapshot.swift`) and compare them with reference PNGs in `Tests/__Snapshots__`, which stay on the machine and are not in the repository. The first run records a missing reference and prints where it went; later runs compare against it. Delete the folder to record anew after an intended change or an OS update; on another machine or OS build than the one in `__Snapshots__/machine.txt` the comparison is skipped. Load times and relative dates are blanked before the comparison. Look at every newly recorded reference before relying on it. Menu and prompted-action tests drive the app against fixture repositories and supply answers through an injected `Prompting`.

`swift test --parallel` runs every test in a process of its own, as many at a time as the machine has cores, and takes a little over two minutes where the serial `swift test` takes several times as long. Tests therefore share nothing but the checkout: fixture repositories get folders of their own, and the snapshot tests, whose folder names show in the sidebar, keep those names under a parent folder named after the process (`gitbonsai-snapshots.<pid>`); only the welcome snapshot, which draws the parent folder too, uses a fixed one. A snapshot waits for the reads it shows instead of a fixed time: the history, the detail panel, a diff and its syntax colours report when they are under way, and the views must stay free of pending layout and drawing for a moment; the diff overview's knob does not flash in snapshots. Tests wait for the event they check with `waitUntil`; a fixed sleep stays only where a test shows that something does not happen. Two test runs in one checkout, or snapshot runs in two worktrees at once, still collide.

Swift 6.4 miscompiles some code only with optimization (swiftlang/swift#92698, #93208: a task group whose child returns a tuple from both branches of a `do`/`catch` loses its results), so a green debug run does not prove the app that ships. CI runs the suite in both configurations ([release.md](release.md#ci)); locally, the optimized run is:

```bash
swift build -c release --build-tests -Xswiftc -enable-testing
swift test -c release -Xswiftc -enable-testing --skip-build --parallel
```

`-enable-testing` gives `@testable import` access to an optimized module. Without `--filter` it is the full suite, with it (`--filter PullRequestCacheTests`) a quick check of concurrent code.

Fixture repositories that many tests share are built once and kept between runs: `CachedFixture` (`Tests/GitBonsaiTestSupport/CachedFixture.swift`) lays a fixture out once into `.build/test-fixtures`, keyed by the source file that builds it, the fixture support and the git version, and gives every test an APFS copy, with remote URLs and worktree links rewritten to the copy and the indexes refreshed. An edit to a fixture's source file builds it anew on the next run; deleting `.build/test-fixtures` builds them all anew. A test that builds a repository of its own and does most of its git work afterwards gains little from it; a shared or large setup does.

Tests run off screen and never take the focus: the test process is an accessory app that never becomes active, and windows that sheets, clicks or popovers need are ordered in outside every display (`Tests/GitBonsaiTests/OffscreenTesting.swift`). AppKit still slides a window onto a display when a sheet opens on it and places windows that app code opens there itself, so every window of a test is transparent and lets clicks through. A guard asks the window server whenever a window moves, resizes or appears and fails any test that shows a window on a display at any moment, sheets included, or makes the app active; only the README screenshot test needs the screen.

Changes are checked in the real app with a GUI tool that reads the Accessibility tree and takes screenshots:

```bash
scripts/launch-dev.sh --appearance dark
```

`scripts/launch-dev.sh` builds `GitBonsai Dev.app` and launches a copy of it isolated: a throwaway home for its caches, avatar cache and git configuration, a defaults domain of its own per launch (the preferences daemon ignores a changed home, so the app reads its domain from `GITBONSAI_DEFAULTS_DOMAIN`), under one fixed bundle identifier, `app.gitbonsai.dev.check`, so a GUI tool's access grant holds across launches and checkouts; since such a tool reaches only one running copy, a write lock lets one check app run at a time and a further launch waits until it quits (`GITBONSAI_CHECK_WAIT`, default 1800 seconds); the copy is signed with `GITBONSAI_SIGN_IDENTITY` or else the first Apple Development certificate in the keychain, ad hoc without one, and a generated repository unless one is given. The generated repository has GitHub remotes `origin` (octocat) and `upstream` (github) whose remote-tracking branches are set by hand, so pills and the sidebar show owner pictures; nothing is fetched or pushed. The README screenshots come from a test instead, which builds the same repository, answers the pull request query with a canned GitHub response, puts the window on screen for a moment and takes it with `screencapture`, since only the window server draws Liquid Glass (the process that runs the test needs the Screen Recording permission), and writes `docs/screenshots/main-window-light.png` and `-dark.png`: `GITBONSAI_README_SCREENSHOTS=1 swift test --filter ReadmeScreenshotTests`; without the variable it is skipped. It starts in the background without taking the keyboard focus; `--foreground` brings it to the front for checks that need real mouse events. `--appearance light|dark` sets the app's own appearance preference (AppleInterfaceStyle cannot force light on a dark system), `--language en|de` passes the system's launch argument, `--default key=value` presets a preference, `--no-build` reuses the last bundle. It prints the process id, the repository, the home and the command that shows the app's traces (`log stream`, subsystem `app.gitbonsai`); the home and the defaults domain are removed when the app quits. Editors opened through their command-line tool (VS Code and its forks) inherit the throwaway home, look for their running instance there and open nothing; check them in the installed or bundled app.
