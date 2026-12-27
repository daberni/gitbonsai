# Building and releasing GitBonsai

## Bundles

| Command | Bundle | Bundle id | Use |
|---|---|---|---|
| `scripts/make-app-bundle.sh` | `.build/app/GitBonsai Dev.app` | `app.gitbonsai.dev` | trying out a branch next to an installed release |
| `scripts/make-app-bundle.sh --release` | `.build/app/GitBonsai.app` | `app.gitbonsai` | releases only |

The bundle id is also the defaults domain, so the dev bundle keeps its own open tabs, recent repositories and settings and shows as "GitBonsai Dev" in the Dock. Both bundles open folders from Finder, from a drop on the Dock icon and with `open -a <bundle> <folder>`.

Version and build number go into `Info.plist`:

- `CFBundleShortVersionString`: `GITBONSAI_VERSION`, else the version tag on HEAD (`0.2.0`, no `v` prefix), else the latest version tag, else `0.1`; an earlier `v0.1.0`-style tag counts only where no plain one exists.
- `CFBundleVersion`: `GITBONSAI_BUILD`. Release builds set it to the workflow's run number, which strictly increases with every run, as Sparkle needs to order updates. Local builds fall back to the commit count of HEAD; they are never distributed.

## Signing and notarization

Without credentials everything is signed ad hoc: the app runs on the machine that built it, and a downloaded copy needs "Open Anyway" in System Settings › Privacy & Security. With credentials the scripts sign with Developer ID, hardened runtime and a secure timestamp, then notarize and staple.

### GitHub secrets

| Secret | Content |
|---|---|
| `DEVELOPER_ID_CERTIFICATE_P12` | base64 of the exported Developer ID Application certificate with its private key (`.p12`) |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | the password chosen at export |
| `NOTARY_API_KEY_P8` | content of the App Store Connect API key file `AuthKey_<id>.p8` (preferred) |
| `NOTARY_API_KEY_ID` | that key's id |
| `NOTARY_API_ISSUER_ID` | the issuer id shown above the key list |
| `NOTARY_APPLE_ID`, `NOTARY_APP_PASSWORD`, `APPLE_TEAM_ID` | alternative to the API key: Apple ID, app-specific password, team id |

Without the certificate secrets the release workflow builds an ad-hoc-signed artifact and says so in a warning and in the release notes; with the certificate but no notary secrets it signs without notarizing.

### Creating the credentials

1. **Developer ID certificate** (needs the Account Holder role in the Apple Developer account): Xcode › Settings › Accounts › Manage Certificates › + › Developer ID Application. Then in Keychain Access, under My Certificates, right-click "Developer ID Application: <name> (<team>)" › Export… as `.p12` with a strong password. Store it: `base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERTIFICATE_P12` and `gh secret set DEVELOPER_ID_CERTIFICATE_PASSWORD`.
2. **Notary API key**: App Store Connect › Users and Access › Integrations › App Store Connect API › Team Keys › +, access "Developer". Download `AuthKey_<id>.p8` (only once), then `gh secret set NOTARY_API_KEY_P8 < AuthKey_<id>.p8`, `gh secret set NOTARY_API_KEY_ID`, `gh secret set NOTARY_API_ISSUER_ID`.
3. **Apple ID alternative**: create an app-specific password at account.apple.com › Sign-In and Security, and set `NOTARY_APPLE_ID`, `NOTARY_APP_PASSWORD` and `APPLE_TEAM_ID` (the team id is in the membership details).

Switching from a personal to a company account only changes these secrets; the bundle ids stay.

## Cutting a release

1. On `main`, commit "Release 0.2.0": rename `## [Unreleased]` in `CHANGELOG.md` to the version and date and update the compare links, and when the main window looks different since the last release, replace `docs/screenshots/main-window-light.png` and `-dark.png` (`GITBONSAI_README_SCREENSHOTS=1 swift test --filter ReadmeScreenshotTests` renders both at 1440×900 from the fixture with GitHub remotes and a canned pull request; look at them before committing). Each tag then carries the look of its release: `git show 0.2.0:docs/screenshots/main-window-light.png`.
2. On `main`, with CI green: `git tag -a 0.2.0 -m "GitBonsai 0.2.0"` and `git push origin refs/tags/0.2.0:refs/tags/0.2.0`.
3. The Release workflow builds, signs, notarizes and staples, uploads `GitBonsai-0.2.0.dmg` and `.zip` as the workflow artifact `GitBonsai` and creates a **draft** GitHub release with generated notes.
4. Check the draft (download, open, `spctl --assess --type execute -v GitBonsai.app` says "Notarized Developer ID"; `appcast.xml` is attached), edit the notes, publish. Publishing makes it the update installed copies are offered.

"Run workflow" on the Release workflow builds the same artifact from any branch without a release; its version field overrides the tag-derived version.

## Building and signing locally

```bash
scripts/make-app-bundle.sh --release
scripts/package-release.sh .build/app/GitBonsai.app
```

For a signed and notarized local build, store the notary credentials once in the keychain and pass the identity:

```bash
xcrun notarytool store-credentials gitbonsai-notary --key AuthKey_<id>.p8 --key-id <id> --issuer <issuer>
GITBONSAI_SIGN_IDENTITY="Developer ID Application: <name> (<team>)" scripts/make-app-bundle.sh --release
GITBONSAI_SIGN_IDENTITY="Developer ID Application: <name> (<team>)" NOTARY_KEYCHAIN_PROFILE=gitbonsai-notary scripts/package-release.sh .build/app/GitBonsai.app
```

`package-release.sh` also reads the API-key and Apple-ID variables the workflow uses (`NOTARY_KEY_PATH`/`NOTARY_KEY_ID`/`NOTARY_ISSUER` or `NOTARY_APPLE_ID`/`NOTARY_PASSWORD`/`NOTARY_TEAM_ID`).

## CI

`.github/workflows/ci.yml` runs on pushes to `main`, pull requests and manually. One job builds the app and the tests in debug and optimized, both with warnings as errors, then runs the whole suite against each build. The optimized run finds what the compiler gets wrong only with optimization: Swift 6.4 once cost the optimized app all its pull requests while every debug test passed ([development.md](development.md#tests-and-verification)).

- One job and not two: macOS runners are scarce, and a second job would fetch the packages (about nine minutes) and compile the grammars again. The localization tests also read the debug build's output, so an optimized job of its own would skip them.
- The optimized build has `-enable-testing`, which the tests need. A build without it would compile everything again and could only fail differently if the optimizer itself did, so CI leaves it out; `release.yml` makes it for every release, and the nightly benchmarks build the engine that way.
- A run is expected to take 30 to 45 minutes, going by the times of earlier runs; the limit is 60.

Both workflows run on GitHub's `xcode-27` image (arm64, generally available since October 2026; the `xcode-27-xlarge` label is the larger, separately billed size) and select `/Applications/Xcode_27.2.app` explicitly, because the code needs Swift 6.4 and the `macos-26` image's Xcode 26 cannot compile it (for example async closures passed where Xcode 26 expects synchronous ones). Each run prints `xcodebuild -version` and `swift --version` first. Keep the selected Xcode in step with the one used locally; when the image drops 27.2 or the local Xcode moves on, update the path in both workflows. `.github/actionlint.yaml` declares the label because actionlint does not know it yet. Fallback if the image becomes unavailable or unreliable: go back to `macos-26` and make the code compile with Xcode 26's Swift, then build locally with that toolchain to confirm. macOS minutes on a private repository count ten times against the plan's included minutes (and cost about ten times a Linux minute beyond them), so the workflows cancel superseded runs and run only on `main`, pull requests and tags.

## Auto-update (Sparkle)

The release bundle embeds Sparkle 2 (`Contents/Frameworks/Sparkle.framework`, from the SwiftPM binary artifact) and checks `SUFeedURL` = `https://github.com/daberni/gitbonsai/releases/latest/download/appcast.xml`. Sparkle verifies every update with EdDSA against `SUPublicEDKey` in `Info.plist`, independent of code signing, so it works with ad-hoc builds. The dev bundle and `swift run` carry no feed and never check (`Updater` is nil there, the menu item stays disabled and the setting is hidden).

Sparkle orders updates by `CFBundleVersion`, which the workflow sets to its run number, so it strictly increases. The appcast holds one item, the release's zip; its notes are the version's section of `CHANGELOG.md` and a link to the GitHub release. `releases/latest` resolves only to a published, non-prerelease release, so a draft offers nothing until it is published.

### Setting up the key (once)

1. Generate the pair with Sparkle's tool from the resolved artifact: `swift package resolve`, then `.build/artifacts/sparkle/Sparkle/bin/generate_keys`. It stores the private key in the login keychain and prints the public key.
2. Paste the public key into `release_public_key` in `scripts/make-app-bundle.sh` and commit it.
3. Export the private key and store it as a secret: `.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt`, `gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle-private-key.txt`, then delete the file. Keep a backup of the key in the password manager.

Never replace this pair, also not when Developer ID signing and notarization come: installed copies accept only updates signed with the key they were built with, and Sparkle accepts the switch from ad hoc to Developer ID only because the EdDSA key stays the same.

### What the workflow does

On a tag, after packaging, `scripts/make-appcast.sh` signs the zip with `sign_update` and `SPARKLE_ED_PRIVATE_KEY` and writes `appcast.xml`, which the draft release gets as an asset next to the DMG and zip. Without the secret it warns and the release has no appcast, so installed copies are not offered that release; with the secret but no public key in the bundle script it fails.

### Testing an update locally

Build two bundles with a throwaway key and a local feed, without touching an installed copy:

```bash
GITBONSAI_SPARKLE_PUBLIC_KEY=<test public key> GITBONSAI_FEED_URL=http://127.0.0.1:8765/appcast.xml GITBONSAI_VERSION=0.9.1 GITBONSAI_BUILD=9001 scripts/make-app-bundle.sh --release /tmp/new
GITBONSAI_SPARKLE_PUBLIC_KEY=<test public key> GITBONSAI_FEED_URL=http://127.0.0.1:8765/appcast.xml GITBONSAI_VERSION=0.9.0 GITBONSAI_BUILD=9000 scripts/make-app-bundle.sh --release /tmp/old
```

Give both copies another bundle id (`PlistBuddy -c "Set :CFBundleIdentifier app.gitbonsai.updatetest"`, then `codesign --force --sign -`) so they keep their own defaults, zip the new one with `ditto -c -k --sequesterRsrc --keepParent`, write the feed with `SPARKLE_ED_PRIVATE_KEY=<test private key> scripts/make-appcast.sh /tmp/new/GitBonsai.app <zip> http://127.0.0.1:8765/<zip name> <any URL> feed/appcast.xml`, serve the folder with `python3 -m http.server 8765 --bind 127.0.0.1` and choose Check for Updates… in the old copy. A test pair needs no keychain: `openssl genpkey -algorithm ed25519 -out k.pem`, the private key is `openssl pkey -in k.pem -outform DER | tail -c 32 | base64`, the public key `openssl pkey -in k.pem -pubout -outform DER | tail -c 32 | base64`.
