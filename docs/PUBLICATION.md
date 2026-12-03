# Build and distribute QuotaTile

QuotaTile has a four-icon source build and a fixed-icon Apple silicon download.
Both use the same Codex client and twelve language resources. The fixed package
uses Midnight, targets macOS 14.0 or later and has its own preferences and login
registration. The [1.5.7 (23) checksum and opening instructions](../README.md#download-and-first-opening)
identify the verified unnotarized ZIP. The [versioned release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.7)
is the link for the ZIP and sidecar when the release is available.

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

All fixed-icon copies for the same macOS user share a startup lock. It prevents
concurrent fixed copies from creating duplicate menu items or fetching usage.
Opening Settings in sequential copies with the same bundle identifier can
redirect that identity’s macOS login registration. Keep one working copy of the
fixed release at a stable location in Applications. If an existing app has the
same filename, place the fixed release in a separate Applications subfolder.
The installed four-icon build keeps its own path and registration.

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

For 1.5.7 (23), use a fresh, isolated source folder named
`QuotaTile` with Xcode 27.2 (27B52) and Swift 6.4.2 on Apple silicon. SwiftPM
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

Compare the exact binary and checksum with the tested source before an actual
download. Keep usage and account data out of recorded evidence.

| Check | Expected observation |
| --- | --- |
| Download and first opening | The downloaded ZIP checksum passes. Confirm quarantine survives extraction, the running copy from the chosen Applications location matches the bundle, and Finder or Gatekeeper gives the expected result. Open Anyway is a deliberate user action when offered. |
| Usage and presentation | Verify an automatic fresh Codex reading, reset and verification times, light and dark presentation, fixed-icon Settings and supported language selection. |
| Duplicate copies and login | With concurrent and sequential fixed copies, compare process identity and the path macOS associates with any enabled login item before and after opening Settings. Confirm the fixed build starts with no login item when its identity has never been registered. |
| Installation, updates and startup | Check a stable installed path, preferences, recovery and the actual executable after a controlled next login. |
| Touch Bar | On supported hardware, check legibility, focus/dismissal, normal Quit and menu agreement. Test coexistence separately where relevant. |

Stop on an integrity failure, a damage or malware detection alert, an
unavailable app-specific exception, an ambiguous process or an unexpected
change to the installed app or login association. Keep system-wide security
settings in place.

On one Apple silicon Mac running macOS 27.2.1, both GitHub download assets
matched the reviewed 1.5.7 (23) ZIP and checksum. The extracted app retained
quarantine, opened from Finder under App Translocation and showed fresh usage.
The Mac had previously approved 1.5.6 (22) under the same app identifier, so
this does not establish first-ever approval for 1.5.7. The earlier 1.5.6
approval and follow-up are separate. Its first Codex check returned `-32603`
without a fresh reading, and a later launch read fresh usage automatically.

The shared Quit button passed idle and in-flight refresh tests in QuotaTile’s
persistent usage window. The app reopened with fresh usage after both exits.
Direct Quit interaction in the menu popover remains unverified. In these tests,
the four-icon app’s enabled startup path stayed in place and the fixed copy
acquired no login item.

A separate local 1.5.7 comparison matched the usage window’s reset date and
minute and its whole-number credits against a separate Codex reading.
Fractional credits and additional clock formats have synthetic coverage.

Installation, updates, startup at the next login, other Macs or macOS
versions, and physical Touch Bar use remain unverified. After authorized
publication, check that the versioned release link resolves with both expected
assets and that the downloaded ZIP passes its sidecar check.
