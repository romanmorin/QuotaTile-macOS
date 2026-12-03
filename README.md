<p align="center"><img src="Resources/AppIcons/TwinHorizonMidnight.png" width="92" height="92" alt="QuotaTile Midnight app icon"></p>

<h1 align="center">QuotaTile</h1>

<p align="center"><strong>See how much Codex usage you have left, right from your Mac’s menu bar.</strong></p>

<p align="center">Apple silicon · macOS 14.0 minimum · <a href="#codex-installation">Signed-in Codex installation</a></p>

<p align="center"><strong><a href="https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.7">Download 1.5.7</a></strong> · <a href="#download-and-first-opening">Verify and open</a> · <a href="#privacy-and-permissions">Privacy</a> · <a href="#build-from-source">Build from source</a></p>

<p align="center"><a href="docs/images/usage-dark-1.5.7.png"><img src="docs/images/usage-dark-1.5.7.png" width="520" alt="QuotaTile’s menu-bar item and dark popover with sample percentages, reset times and credits"></a></p>

*Menu-bar item and Dark popover with sample data.*

## At a glance

- See remaining usage, reset times and credits reported by Codex. Times follow your Mac’s clock format and time zone. Missing values stay unknown.
- Refresh on startup, every 1, 5, 15 or 30 minutes, or on demand.
- Choose System, Light or Dark appearance and adjust the menu-bar symbol, size and colors.
- On supported hardware, the optional legacy Touch Bar shares the same reading.

QuotaTile is an independent macOS app with no affiliation with or endorsement from OpenAI.

## Download and first opening

Get `QuotaTile-1.5.7-23-arm64-unnotarized.zip` and its matching `.zip.sha256` file from **Assets** on the [1.5.7 release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.7) when the release is available. The download requires Apple silicon and macOS 14.0 or later. It uses the fixed Midnight icon and is unnotarized, so macOS may ask you to approve it on first opening.

QuotaTile checks usage automatically as soon as it opens, before you open Settings. If it finds a supported Codex installation, Codex uses its existing sign-in to contact OpenAI. [Read about privacy and permissions before opening](#privacy-and-permissions).

The ZIP’s expected SHA-256 is `7a53848613b6ce15188961f7ea9bae4048c4d5521164e6e0550b05a970a015d0`.

1. Keep both files in the same folder. In Terminal, change to that folder (`cd ~/Downloads` if you saved both in Downloads) and run this check.

   ```sh
   shasum -a 256 -c QuotaTile-1.5.7-23-arm64-unnotarized.zip.sha256
   ```

   Continue only if the ZIP reports `OK`.
2. Extract the ZIP in Finder. Move `QuotaTile.app` to a stable location in Applications and open it from there. If Finder offers to replace an existing app, cancel and use a separate Applications subfolder. QuotaTile opens in the menu bar.
3. If macOS warns that Apple could not verify QuotaTile is free of malware, proceed only if you trust the source, the checksum reported `OK`, and you choose to open the app. In **System Settings → Privacy & Security**, scroll to **Security** and select **Open Anyway** for QuotaTile if offered. Use Touch ID or authenticate as a Mac administrator if prompted, then confirm **Open**. macOS saves an exception for that app.

Stop if the checksum fails, **Open Anyway** is unavailable, or the alert says QuotaTile is damaged, contains malware, or will harm your Mac. [Apple’s first-opening instructions](https://support.apple.com/en-us/102445)

Keep one working copy of the fixed release. Opening Settings in another copy with the same app identifier can redirect the **Launch at Login** registration. The four-icon source build has separate preferences and a separate login item. [Package details](docs/PUBLICATION.md#local-packages)

### Codex installation

To read usage, sign in to a supported official Codex installation on the same Mac. QuotaTile checks these executable paths in order.

- `/Applications/Codex.app/Contents/Resources/codex`
- `/Applications/ChatGPT.app/Contents/Resources/codex`
- `/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`
- `/opt/homebrew/bin/codex`
- `/usr/local/bin/codex`

The nested `CodexCLI.app` must pass OpenAI signature and location checks.

## Appearance and Settings

<a href="docs/images/usage-light-1.5.7.png"><img src="docs/images/usage-light-1.5.7.png" width="520" alt="QuotaTile’s menu-bar item and light popover with sample usage and credits"></a>

*Light popover with the same sample data.*

<a href="docs/images/settings-fixed-en-1.5.7.png"><img src="docs/images/settings-fixed-en-1.5.7.png" width="600" alt="English General Settings showing menu bar, Touch Bar, appearance and language controls"></a>

*English General Settings for the fixed-icon build, with a simulated Touch Bar state.*

## Languages

**System** follows your Mac’s preferred supported language. The picker also offers Deutsch, English (US), Español, Français, Italiano, Português, Türkçe, Русский, Українська, 한국어, 日本語 and 简体中文.

## Privacy and permissions

QuotaTile keeps preferences on your Mac and usage snapshots in memory. It does not read tokens or browser storage, send telemetry, or check for updates. Refresh after switching accounts.

QuotaTile requests no Accessibility, Input Monitoring, Screen Recording or Full Disk Access. **Launch at Login** is optional. On supported hardware the Touch Bar display and automatic presentation are on by default. QuotaTile receives foreground app identity and app and session events locally while running, even if you turn presentation off. It does not record app history, screen content or input. [Privacy](PRIVACY.md) · [Security](SECURITY.md)

## Support

Use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues) for ordinary support. Issues are public once the repository is public. Share only a minimal, redacted example. Review **About → Copy Diagnostics** before sharing any excerpt. Keep private details, account data, sensitive reports, raw logs and unreviewed screenshots out of Issues. [Reporting guidance](SECURITY.md#reporting-and-maintenance)

## Uninstall

If you enabled **Launch at Login**, turn it off in that copy’s Settings. Choose **Quit** from the QuotaTile menu, then move that copy of `QuotaTile.app` to Trash. Your local settings remain on the Mac.

## Compatibility and test scope

A quarantined 1.5.7 (23) copy downloaded from GitHub opened and showed fresh usage on one Apple silicon Mac running macOS 27.2.1. That Mac had already approved 1.5.6 under the same app identifier. First-ever approval for 1.5.7 remains unverified. A separate local comparison matched whole-number credits and the displayed reset date and minute. Fractional credit formatting and additional clock formats were checked with synthetic data.

Installation, upgrades, startup at the next login, other Macs or macOS versions, and a physical Touch Bar remain unverified. [Distribution test scope](docs/PUBLICATION.md#release-verification)

## Touch Bar and other limits

- The optional legacy Touch Bar follows the foreground ChatGPT app on supported hardware. Presentation uses two undocumented AppKit methods, so support can vary with macOS. The menu bar works independently. [Touch Bar details](docs/TOUCH_BAR.md)
- QuotaTile’s menu-bar item can look more widely spaced than neighboring items. Spoken VoiceOver announcements remain unverified.

## Build from source

### Requirements

Building the native controls requires **Xcode 26+**, a **macOS 26+ SDK** and **Swift 6**. Python 3.9+ supports source and packaging tools.

### Build and check source

From a reviewed checkout or extracted source archive:

```sh
swift build
swift test
python3 -m unittest discover -s Tests/ToolingTests -v
```

Tests use synthetic data and isolated preferences. The app has no Python or third-party runtime dependency. [Package the fixed or four-icon build](docs/PUBLICATION.md) · [Architecture](ARCHITECTURE.md) · [Protocol](docs/PROTOCOL.md)

## License and attribution

The standard [MIT License](LICENSE) covers project-owned source, tooling, tests, documentation and artwork. Preserve the exact upstream MIT attribution in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). [Artwork provenance](Resources/AppIcons/README.md) is recorded separately; third-party trademarks and platform assets retain their own terms.
