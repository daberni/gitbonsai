# Distance from the default branch in a branch's tooltip

Status: works, not integrated (2026-12-25). Hovering a branch shows "5 ahead, 2 behind origin/main". The code is small; what is missing is a trustworthy answer to "compared with what".

## Open question: the branch to compare with

- `origin/HEAD` is what the server declared as its default when the repository was cloned. Since git 2.48 a fetch creates it when it is missing, but by default never changes an existing one (`fetch.followRemoteHEAD=create`). After a rename from `master` to `main` on the server it still names `master`, until `git remote set-head origin --auto` or `followRemoteHEAD=always`. 14 of 74 local repositories with a remote had none.
- `HEAD` of another remote, or a local `main` or `master`, is a guess by position or name. `Repository.defaultBranch()` still falls back to both; that has to go before this is integrated.
- The checked-out branch is always known, but just as arbitrary: the same branch shows another distance after every checkout.
- A default branch the user declares per repository would be exact. It costs a setting that has to be made everywhere, too much for this tooltip alone. It becomes worth it once something else needs a declared default branch.

## Cost

Only the hovered branch is counted, 150 ms after the pointer rests on it, in the background, and cancelled when it moves on; nothing runs on load. One `git rev-list --left-right --count` in repositories with a commit-graph:

| Commits | Median | Slowest |
|---|---|---|
| 36,717 | 44 ms | 132 ms |
| 24,050 | 34 ms | 40 ms |
| 15,719 | 31 ms | 43 ms |

Not measured: repositories without a commit-graph, or much larger ones.

## Earlier version

The first version, not kept, counted all branches at once with `for-each-ref %(ahead-behind:…)` (git 2.41) after every load. It needed a cache, a loader event and a version check, about 180 lines in `Sources` instead of 64, for numbers that only show on hover.
