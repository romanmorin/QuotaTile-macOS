<p align="center"><img src="Resources/AppIcons/TwinHorizonMidnight.png" width="92" height="92" alt="QuotaTile Midnight app icon"></p>

<h1 align="center">QuotaTile</h1>

<p align="center"><strong>See how much Codex usage you have left, right from your Mac’s menu bar.</strong></p>

<p align="center">Apple silicon · macOS 14 or later · <a href="#codex-installation">Signed-in Codex installation</a></p>

<p align="center"><strong><a href="https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.7">Download 1.5.7</a></strong> · <a href="#download-and-first-opening">Verify and open</a> · <a href="#privacy-and-permissions">Privacy</a> · <a href="#build-from-source">Build from source</a></p>

<p align="center"><a href="docs/images/usage-dark-1.5.7.png"><img src="docs/images/usage-dark-1.5.7.png" width="520" alt="QuotaTile’s menu-bar item and dark popover with sample percentages, reset times and credits"></a></p>

*Menu-bar item and Dark popover with sample data.*

## At a glance

- See remaining usage, reset times and credits reported by Codex. Times follow your Mac’s clock format and time zone. Missing values stay unknown.
- QuotaTile checks on launch and refreshes every 1, 5, 15 or 30 minutes. You can also refresh manually.
- Choose System, Light or Dark appearance and adjust the menu-bar symbol, size and colors.
- On supported hardware, the optional legacy Touch Bar shares the same reading.

QuotaTile is an independent macOS app with no affiliation with or endorsement from OpenAI.

## Download and first opening

The download uses the Midnight icon. It requires an Apple silicon Mac running macOS 14 or later and a supported, signed-in [Codex installation](#codex-installation). Apple has not notarized this build.

**QuotaTile checks usage as soon as it opens.** If it finds Codex, it starts the local Codex process, which uses your existing sign-in to contact OpenAI. [Privacy and permissions](#privacy-and-permissions)

1. On the [1.5.7 release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.7), find **Assets**. Save both files below in the same folder.
   - `QuotaTile-1.5.7-23-arm64-unnotarized.zip`
   - `QuotaTile-1.5.7-23-arm64-unnotarized.zip.sha256`
2. In Terminal, change to that folder (for example, `cd ~/Downloads`). Run this command to verify the ZIP.

   ```sh
   shasum -a 256 -c QuotaTile-1.5.7-23-arm64-unnotarized.zip.sha256
   ```

   Continue only if the ZIP reports `OK`. The expected SHA-256 is `7a53848613b6ce15188961f7ea9bae4048c4d5521164e6e0550b05a970a015d0`.
3. Double-click the ZIP in Finder. Move `QuotaTile.app` to Applications. **If Finder asks to replace an app, cancel and [check which copy you have](#if-you-already-have-quotatile) first.** Open QuotaTile from Applications. If macOS blocks it, see [the first-opening guidance](#if-macos-asks-for-approval).
4. Click the icon or percentage in the menu bar to see usage. The gear opens Settings and the power button quits QuotaTile.

### If macOS asks for approval

If macOS says Apple **could not verify** QuotaTile is free of malware, read [Apple’s guidance](https://support.apple.com/en-us/102445). If you trust the source, the checksum passed and you choose to proceed, look for **Open Anyway** beside QuotaTile in **System Settings → Privacy & Security**. Check the app name before confirming. macOS remembers this exception.

**Stop** if the checksum fails, macOS blocks the app without offering that option, or the alert says the app is damaged, contains malware or will damage your computer.

### If you already have QuotaTile

Keep one working copy of the fixed-icon download. Opening Settings in a second copy can change which copy macOS starts at login.

- If you are **updating an earlier fixed-icon release**, quit the old copy, keep a backup and replace the app in its usual location. Reopen it and check your settings. Manual upgrades remain untested.
- If the existing app has an icon picker or you are unsure which edition you have, leave it in place. [Compare the builds](docs/PUBLICATION.md#choosing-a-location-or-updating) before proceeding.

QuotaTile has no automatic updater. For release notifications, use **Watch → Custom → Releases** on the [GitHub project](https://github.com/romanmorin/QuotaTile-macOS).

### Codex installation

To read usage, sign in to a supported official Codex installation on the same Mac. QuotaTile checks these executable paths in order.

- `/Applications/Codex.app/Contents/Resources/codex`
- `/Applications/ChatGPT.app/Contents/Resources/codex`
- `/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`
- `/opt/homebrew/bin/codex`
- `/usr/local/bin/codex`

The executable must resolve inside `/Applications`, `/opt/homebrew` or `/usr/local`. For the nested `CodexCLI.app`, QuotaTile also checks the signatures and locations of the helper and its parent ChatGPT app.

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

Use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues) for ordinary questions and bugs. Treat everything you post there as public. Include your app version and a short example with made-up data. Review any text from **Settings → About → Copy Diagnostics** before sharing it. Leave out account details, private paths, raw logs and sensitive screenshots.

See [how reports are handled](PRIVACY.md#github-issues) and [how to report a security concern](SECURITY.md#reporting-and-maintenance).

## Uninstall

If you enabled **Launch at Login**, turn it off in that copy’s Settings. Click QuotaTile in the menu bar, use the power button to quit, then move that copy of `QuotaTile.app` to the Trash. [Local settings and cleanup](PRIVACY.md#removing-quotatile)

## Compatibility and test scope

On one Apple silicon Mac running macOS 27, the GitHub download showed fresh usage. One click on the power button closed the idle app, and it reopened normally. The Mac had already approved an earlier version.

First opening without prior approval, installation in Applications, upgrades, startup at the next login, other systems and physical Touch Bar use remain untested. [Full test details](docs/PUBLICATION.md#release-verification)

## Touch Bar and other limits

- The optional legacy Touch Bar follows the foreground ChatGPT app on supported hardware. Presentation uses two undocumented AppKit methods, so support can vary with macOS. The menu bar works independently. [Touch Bar details](docs/TOUCH_BAR.md)
- QuotaTile’s menu-bar item can look more widely spaced than neighboring items. Spoken VoiceOver announcements remain unverified.

## Build from source

### Requirements

Building the native controls requires **Xcode 26+**, a **macOS 26+ SDK** and **Swift 6**. Python 3.9+ supports source and packaging tools.

### Build and check source

Run these commands from a reviewed checkout or extracted source archive.

```sh
swift build
swift test
python3 -m unittest discover -s Tests/ToolingTests -v
```

Tests use synthetic data and isolated preferences. The app has no Python or third-party runtime dependency. [Package the fixed or four-icon build](docs/PUBLICATION.md) · [Architecture](ARCHITECTURE.md) · [Protocol](docs/PROTOCOL.md)

## License and attribution

The standard [MIT License](LICENSE) covers project-owned source, tooling, tests, documentation and artwork. Preserve the exact upstream MIT attribution in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). [Artwork provenance](Resources/AppIcons/README.md) is recorded separately. Third-party trademarks and platform assets retain their own terms.
