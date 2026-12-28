# Build and distribute QuotaTile

QuotaTile has a four-icon source build and a fixed-icon Apple silicon download.
Both package modes use the same Codex client and language resources when built
from the same source. The fixed package
uses Midnight, targets macOS 14.0 or later and has its own preferences and login
registration. The [1.5.8 release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.8) has the current public
ZIP and matching checksum. The [1.5.9 preview instructions](../README.md#download-and-first-opening)
describe the next fixed-icon ZIP and its checksum.

## Local packages

Build in an isolated source directory on a local volume. Use a fresh output for
each candidate and keep any working app and recovery copies available.

- `./build-app.sh` builds locally for the host architecture with ad-hoc
  hardened-runtime signing. Settings offers Midnight, Frost, Boreal and Graphite
  through **Apply and Restart**. Keep the matching signed
  `.CodexUsageIconVariants` store beside `dist/QuotaTile.app` on a writable
  volume that supports atomic exchange. The four-icon app keeps
  `local.personal.CodexUsage` for compatibility. Keyboard-only icon selection
  was unavailable in the tested four-icon build.
- `./build-app.sh --fixed-icon` produces one arm64
  `dist-fixed/QuotaTile.app` using `io.github.romanmorin.quotatile`. The app
  includes Midnight and omits the icon selector, helper and sibling variants.
  Its settings start in a separate domain. App startup does not migrate
  preferences or enable the login item.
- `./build-app.sh --fixed-icon --local-test` uses the isolated
  `local.personal.CodexUsage.LocalTest` identifier and preferences. Use the
  fixed release identity for release verification.

### Choosing a location or updating

The fixed download and the four-icon source build are both named
`QuotaTile.app`. They have different app identifiers, preferences and login
registrations. A build with an **Application Icon** picker is the four-icon
edition. Preserve its app and matching variant store together. If you need
both editions, leave the existing copy in place and give the new edition
its own permanent folder. Check which copy you opened before changing
**Launch at Login**.

For a manual update to the **same fixed edition**, quit it first, keep a
backup and replace only the intended app at its usual path. Reopen that copy
and verify your settings and **Launch at Login** choice. Cancel any unexpected
replacement prompt. Installation and upgrades have not been tested for 1.5.9.

Keep one working copy of the fixed release. A per-user lock prevents
simultaneous fixed copies from showing duplicate menu items or fetching usage.
Opening Settings in another copy with the same identifier at a different time
can still redirect the macOS login item to that copy. The local test build
has its own identity and shares the fixed startup lock.

## Source export

Git and Python 3.9+ are required to create a source archive from Git. The exporter
reads a commit by default. Use `--worktree` explicitly to include tracked local
edits, with the current commit recorded as their base.

```sh
python3 Tools/make-source-release.py create --public-tree --output QuotaTile-source.tar.gz
python3 Tools/make-source-release.py verify QuotaTile-source.tar.gz
python3 Tools/make-source-release.py extract QuotaTile-source.tar.gz --destination QuotaTile
```

Use new output paths. The archive verifies the allowed paths, exact source
bytes, file modes, size bounds and normalized metadata. Public-tree projection
omits the local CI workflow and superseded screenshots. The three current
documentation screenshots are synthetic native captures with pinned digests.
Unexpected image changes, credential patterns and identifying home paths
require review. Keep Git history, private records, diagnostic files and runtime
outputs outside the project files being distributed.

Keep the `SOURCE-MANIFEST.json` receipt and archive with release verification
records. The receipt includes the input commit or worktree base and is ignored
by Git. When preparing a public Git tree, use only the verified project files
and review the exact history and author metadata that will be visible.

## Fixed release ZIP workflows

Set `QUOTATILE_OUTPUT_PARENT` to an existing writable directory and use a stage
output directory that does not exist. Verify source and build metadata before packaging.
Keep the [MIT license](../LICENSE) and
[upstream notices](../THIRD_PARTY_NOTICES.md) in both source and app resources.

### Unnotarized download

The ad-hoc route uses the fixed arm64 bundle without an Apple Developer
membership or notarization. Its signature checks code integrity.

The 1.5.9 (25) build used a fresh, isolated source folder named
`QuotaTile` with Xcode 27.3 (27C47) and Swift 6.4.4 on Apple silicon. SwiftPM
uses the source folder name in the translation bundle identifier. The fixed
builder links `CodexUsage` with `-Xlinker -S` to omit the debug map and its
build paths before signing.

```sh
./build-app.sh --fixed-icon
python3 Tools/package-fixed-release.py zip dist-fixed/QuotaTile.app \
  --stage unnotarized --output "$QUOTATILE_OUTPUT_PARENT/unnotarized"
```

The tool checks the release identity, arm64, hardened runtime, absence of
entitlements, sealed resources and signature. It verifies ZIP extraction
against the source app and writes `QuotaTile-VERSION-BUILD-arm64-unnotarized.zip`
and its `.zip.sha256`. Use `--stage local` for a separately named
`-local.zip` rehearsal. Verify native first opening for each new distribution ZIP.

Follow the [reader’s checksum and opening instructions](../README.md#download-and-first-opening).
Use the app-specific **Open Anyway** flow only after the checksum passes, for a
trusted download and when macOS offers that option after its
could-not-verify warning. Stop on damage, a malware warning that identifies a
threat, an unavailable option or a checksum mismatch. Keep quarantine and
system-wide Gatekeeper settings intact. [Apple’s opening guide](https://support.apple.com/en-us/102445)

### Developer ID and notarization

Use an existing Developer ID Application certificate and its private key.
Choose the exact 40-hex fingerprint shown by
`security find-identity -v -p codesigning`. An identity or timestamp failure
stops Developer ID signing.

1. Build with `./build-app.sh --fixed-icon --developer-id "$QUOTATILE_DEVELOPER_ID_SHA1"`.
   The builder verifies the requested certificate, secure timestamp, hardened
   runtime, bundle identifier, strict signatures and absence of entitlements.
   [Apple’s credential and signing requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
2. Run `Tools/package-fixed-release.py zip` with `--stage submission`,
   `--developer-id "$QUOTATILE_DEVELOPER_ID_SHA1"` and a fresh output directory.
   Submit the resulting ZIP with `xcrun notarytool` using an existing credential
   profile. Inspect the result, then run `xcrun stapler staple` and
   `xcrun stapler validate` on the same app.
3. Run the ZIP tool again with `--stage final`, the same fingerprint and a fresh
   directory. It verifies the ticket and Gatekeeper assessment on the app and
   extracted copy. The final checksum refers to the ZIP made from the stapled
   app. [Apple’s custom notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

All stages verify resource, signature, extraction and checksum integrity.
Fixed ZIPs contain one app with only its executable, selected icon,
translations, notices and signature or ticket files. ZIP timestamps are fixed
and machine-local metadata is omitted. Unknown files, links and quarantine on
build inputs fail validation. A real Developer ID or notarized package needs
separate verification.

## Release verification

### Checks for a new release

Compare the package with the tested build and verify the checksum after
downloading it. Keep account details and usage values out of test records.

| Check | Expected observation |
| --- | --- |
| Download and first opening | The downloaded ZIP checksum passes. Confirm quarantine survives extraction, the running copy from the chosen Applications location matches the bundle, and Finder or Gatekeeper gives the expected result. Open Anyway is a deliberate user action when offered. |
| Usage and presentation | Verify an automatic fresh Codex reading, reset and verification times, light and dark presentation, fixed-icon Settings and supported language selection. |
| Quit and reopen | With the app idle, click the power button once in the menu popover and confirm the process exits. Reopen the same build. Record any separate usage-window or in-progress refresh tests by surface. |
| Duplicate copies and login | With concurrent and sequential fixed copies, compare process identity and the path macOS associates with any enabled login item before and after opening Settings. Confirm the fixed build starts with no login item when its identity has never been registered. |
| Installation, updates and startup | Check a stable installed path, preferences, recovery and the actual executable after a controlled next login. |
| Touch Bar | On supported hardware, check legibility, focus/dismissal, normal Quit and menu agreement. Test coexistence separately where relevant. |

Stop on an integrity failure, a damage or malware detection alert, an
unavailable app-specific exception, an ambiguous process or an unexpected
change to the installed app or login association. Keep system-wide security
settings in place.

### What was checked for 1.5.9 (25)

Testing used one Apple silicon Mac running macOS 27.3.

- **Local ZIP.** The extracted app matched the build. Its usage window
  showed fresh usage, measurement and account check times, scheduled resets
  and an available reset count without a manual refresh. Settings offered
  System plus 15 languages, and About showed 1.5.9 (25).
- **GitHub download and opening.** The ZIP and checksum matched the tested
  originals byte for byte. The extracted app retained quarantine and
  passed signature and bundle checks. Gatekeeper blocked the first opening.
  The tester then approved the same copy, which ran under App Translocation.
  The exact warning text was unavailable.
- **Usage and Quit.** The tester manually confirmed a current reading
  and recent **Usage** and **Verified** times in the menu popover without
  requesting a refresh. The check did not establish whether the reading
  came from startup or a periodic refresh. A normal macOS Quit request
  directed to the test process closed it. The installed app, its preferences
  and its login item stayed in place.
- **Sample data.** Synthetic tests covered credit and restriction states,
  both appearances and localized layouts. The screenshots use native views
  with sample data and simulated services.

An earlier version with the same app identifier had already been approved
on this Mac. A first opening without prior approvals, installation in
Applications, upgrades, next-login startup, other Macs and physical
Touch Bar use remain untested for 1.5.9.

### What was checked for 1.5.8 (24)

The fixed Midnight build was tested on one Apple silicon Mac running macOS 27.3.

- **Local build.** The extracted ZIP matched the executable, resources,
  file modes and ad hoc signature of the build. The usage window showed
  fresh usage, an account check, local reset times and an available reset
  count. The shorter footer and the version and links in Settings → About
  were present. The process exited after Quit.
- **GitHub download.** The ZIP and checksum file matched the tested
  originals byte for byte. The extracted app retained quarantine.
  Gatekeeper initially blocked it. The app ran after the user approved it.
- **Reopening.** Without a manual refresh, the usage window showed fresh
  usage and current measurement and account check times. A manual check
  confirmed the reading and both times in the menu popover. The display
  did not identify which request succeeded.
- **Quit and startup.** A normal macOS Quit request directed to the
  downloaded copy closed it. Process exit was verified. This check did
  not exercise the popover’s power button. The installed app kept running
  with its settings and login item unchanged.
- **Sample data.** The local session showed no credit balance or restriction.
  Synthetic tests covered both. The screenshots use native views with
  sample data and simulated services.

An earlier version with the same app identifier had already been approved
on this Mac. First opening without prior approval, installation in Applications,
upgrades, startup at the next login, other Macs and physical Touch Bar use
remain untested. Usage values were not independently compared with the server.

### What was checked for 1.5.7 (23)

Testing used one Apple silicon Mac running macOS 27.

- **Download.** The GitHub ZIP and checksum matched the tested files.
  The extracted app retained quarantine, opened from Finder under App
  Translocation and showed fresh usage. The Mac had already approved an
  earlier version with the same app identifier. First opening without
  prior approval remains untested.
- **Menu popover.** With the app idle, one manual click on the power
  button closed the downloaded app. A process check confirmed exit.
  The same build reopened and responded normally.
- **Usage window.** In separate tests, the power button worked both
  while idle and during a refresh. The app reopened after each test.
  The active refresh test used the persistent window.
- **Displayed values.** A separate local comparison matched the reset
  date and minute and the whole-number credit balance reported by Codex.
  Tests with sample data covered fractional credits and other clock formats.

These checks did not cover installation in Applications, upgrades, automatic
startup at the next login, other Macs or macOS versions, physical Touch Bar
use or a full VoiceOver session.

After publication, check the versioned release page and both assets while
signed out. Verify the downloaded ZIP against the checksum file.
