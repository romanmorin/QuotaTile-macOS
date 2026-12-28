<p align="center"><img src="Resources/AppIcons/TwinHorizonMidnight.png" width="92" height="92" alt="QuotaTile Midnight app icon"></p>

<h1 align="center">QuotaTile</h1>

<p align="center"><strong>See how much Codex usage you have left, right from your Mac’s menu bar.</strong></p>

<p align="center">Apple silicon · macOS 14 or later · <a href="#codex-installation">Signed-in Codex installation</a></p>

<p align="center"><strong><a href="https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.8">Download 1.5.8</a></strong> · <a href="#download-and-first-opening">1.5.9 preview</a> · <a href="#privacy-and-permissions">Privacy</a> · <a href="https://quotatile.statichost.page/">Legal Notice / Impressum</a> · <a href="#build-from-source">Build from source</a></p>

<p align="center"><a href="docs/images/usage-light-1.5.9.png"><img src="docs/images/usage-light-1.5.9.png" width="580" alt="QuotaTile in Light appearance. The menu bar shows 74% and 43% remaining. The popover lists scheduled resets, a credit balance and two available usage limit resets."></a></p>

<p align="center"><em>1.5.9 Light preview. Native menu item and popover arranged with sample data.</em></p>

## At a glance

- Check how much of each limit remains and when it resets. Times follow your Mac’s time zone and clock format.
- Check your credit balance and the number of available usage limit resets separately. Missing values stay unknown.
- Get a warning when Codex blocks included usage or reports a spending cap for a particular quota. Unused quota and credits alone don’t guarantee access.
- Choose a refresh interval of 1, 5, 15 or 30 minutes, or refresh manually. Time asleep counts toward refresh and expiry. Changing the interval uses the time since the last completed check.
- Choose System, Light or Dark appearance and adjust the menu-bar symbol, size and colors.
- The optional legacy Touch Bar shares the same reading on supported hardware. Its display starts off in 1.5.9 unless you previously saved a choice.

QuotaTile is an independent macOS app with no affiliation with or endorsement from OpenAI. [What’s new in 1.5.9](CHANGELOG.md#159-25)

## Download and first opening

**Current download** · [QuotaTile 1.5.8 (24)](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.8). Its release notes list the matching files and checksum.

**Local preview** · QuotaTile **1.5.9 (25)** is pending publication. The instructions below are for its tested ZIP. The [1.5.9 release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.9) is planned.

The download uses the fixed Midnight icon and has no icon picker. It requires an Apple silicon Mac running macOS 14 or later and a supported, signed-in [Codex installation](#codex-installation). The ZIP contains an **ad hoc signed, unnotarized** app.

**QuotaTile checks usage as soon as it opens.** If it finds Codex, it starts the local Codex process, which uses your existing sign-in to contact OpenAI. [Privacy and permissions](#privacy-and-permissions)

1. Once 1.5.9 is published, save both files under **Assets** on the [1.5.9 release page](https://github.com/romanmorin/QuotaTile-macOS/releases/tag/v1.5.9) in the same folder.
   - `QuotaTile-1.5.9-25-arm64-unnotarized.zip`
   - `QuotaTile-1.5.9-25-arm64-unnotarized.zip.sha256`
2. In Terminal, change to that folder (for example, `cd ~/Downloads`). Run this command to verify the ZIP.

   ```sh
   shasum -a 256 -c QuotaTile-1.5.9-25-arm64-unnotarized.zip.sha256
   ```

   Continue only if the ZIP reports `OK`. The expected SHA-256 is `ef8e8fc6b9ec31fffb69bea5aa8ae852c931b7b829faa298d3eed44537cf9644`.
3. Double-click the ZIP in Finder. Move `QuotaTile.app` to Applications. **If Finder asks to replace an app, cancel and [check which copy you have](#if-you-already-have-quotatile) first.** Open QuotaTile from Applications. If macOS blocks it, see [the first-opening guidance](#if-macos-asks-for-approval).
4. Click the icon or percentage in the menu bar to see usage. The gear opens Settings and the power button quits QuotaTile. Find the version, Privacy and Security in **Settings → About**.

### If macOS asks for approval

If macOS says Apple **could not verify** QuotaTile is free of malware, read [Apple’s guidance](https://support.apple.com/en-us/102445). If you trust the source, the checksum passed and you choose to proceed, look for **Open Anyway** beside QuotaTile in **System Settings → Privacy & Security**. Check the app name before confirming. Your Mac may ask for Touch ID or administrator authentication. macOS remembers the exception for this app.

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

<a href="docs/images/usage-dark-1.5.9.png"><img src="docs/images/usage-dark-1.5.9.png" width="580" alt="Dark popover showing the five-hour and weekly limits, the last check and the compact footer with Refresh, Official Usage, Settings and Quit."></a>

*The same sample in Dark appearance. Credits and available resets appear on separate lines.*

<a href="docs/images/settings-fixed-en-1.5.9.png"><img src="docs/images/settings-fixed-en-1.5.9.png" width="600" alt="English General Settings for the fixed Midnight build, showing the menu-bar size steppers and the optional Touch Bar controls."></a>

*English settings for the fixed-icon build. Touch Bar support is simulated and the display is off by default.*

Size values sit beside their steppers. When you hide the menu-bar icon, its controls dim and QuotaTile keeps your choices.

## Languages

**System** uses the first supported language in your Mac’s preferred list. You can also choose a language in Settings.

The 15 languages in 1.5.9 are Bahasa Indonesia, Deutsch, English (US), Español, Français, Italiano, Português, Tiếng Việt, Türkçe, Русский, Українська, 한국어, 日本語, 简体中文 and 繁體中文. For Chinese in System mode, an explicit script takes precedence over the region.

## Privacy and permissions

QuotaTile keeps preferences on your Mac and usage readings in memory. During refresh, it compares the email address and ChatGPT user ID in memory when Codex provides them, then discards both. Some switches can go undetected, so refresh after changing accounts. QuotaTile does not read tokens or browser storage, send telemetry, or check for updates.

QuotaTile requests no Accessibility, Input Monitoring, Screen Recording or Full Disk Access. **Launch at Login** is optional. QuotaTile does not record app history, screen content or input. [Privacy](PRIVACY.md) · [Security](SECURITY.md)

- In the **1.5.8 download**, both Touch Bar switches default to on. QuotaTile checks foreground app identity and listens for app and session changes even with presentation off.
- In **1.5.9**, Touch Bar usage display defaults to off, and both saved choices still apply. If you relied on the earlier default, enable **Touch Bar usage display** in Settings. QuotaTile observes app and session changes and checks the foreground app only while both switches are on and the presentation API is available.

## Support

Use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues) for ordinary questions and bugs. Treat everything you post there as public. Include your app version and a short example with made-up data. Review any text from **Settings → About → Copy Diagnostics** before sharing it. Leave out account details, private paths, raw logs and sensitive screenshots.

See [how reports are handled](PRIVACY.md#github-issues) and [how to report a security concern](SECURITY.md#reporting-and-maintenance).

## Uninstall

If you enabled **Launch at Login**, turn it off in that copy’s Settings. Click QuotaTile in the menu bar, use the power button to quit, then move that copy of `QuotaTile.app` to the Trash. [Local settings and cleanup](PRIVACY.md#removing-quotatile)

## Compatibility and test scope

On one Apple silicon Mac running macOS 27.3, the **1.5.9** ZIP and checksum from GitHub matched the tested originals. Gatekeeper blocked the first opening of the quarantined app. The same copy ran after the tester approved it. Its menu popover showed a current reading and recent **Usage** and **Verified** times when the tester checked without requesting a refresh. A normal macOS Quit closed the test copy. The installed app, its preferences and its login item stayed in place.

A separate local run showed scheduled resets and an available reset count. Tests with sample data covered credits, restrictions, Light and Dark appearance, and localized layouts. This Mac had approved an earlier version of the app. A first opening without prior approvals, installation, upgrades, next-login startup, other Macs and physical Touch Bar use remain untested. [Test details](docs/PUBLICATION.md#what-was-checked-for-159-25)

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
