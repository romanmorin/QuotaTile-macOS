# Privacy

## Before opening

QuotaTile automatically attempts a usage refresh at launch, before you open Settings. If it finds a supported installation, it starts the official local Codex process and communicates with it over stdin/stdout. Codex contacts OpenAI for account and usage information using its existing sign-in. Codex manages its own authentication storage, network requests and local state. QuotaTile has no direct HTTP client, asks for no API key and does not read tokens, browser data or another app’s Keychain credentials.

## What stays on the Mac

Account type, plan, quota buckets, credits and reset times stay in memory and clear on failed verification or expiry. Last-check and measurement timestamps and verified local executable and version metadata stay in memory after invalidation. The account response can contain an email address. QuotaTile compares it in memory before and after the usage read to detect an account change, then discards it. It does not display, log, save or copy the address or an identity hash. Account identifiers and banners are ignored. QuotaTile writes no usage history. Refresh interval, icon visibility, app language, app and menu appearance and Touch Bar choices are stored in the local preferences domain.

There is no telemetry, analytics, remote logging or crash-reporting SDK. Child stderr is discarded and its analytics/OTel export settings are explicitly disabled. macOS may independently generate system diagnostics; this app adds no reporting service.

## Optional features and permissions

QuotaTile requests no Accessibility, Input Monitoring, Screen Recording or Full Disk Access. The unnotarized download can encounter a macOS opening warning. Follow the [checksum and opening instructions](README.md#download-and-first-opening) before deciding whether to open it. **Launch at Login** is optional. macOS stores that registration if you enable it.

On supported hardware, the Touch Bar display and automatic presentation are on by default. While QuotaTile runs, it receives app activation, termination and session events from macOS and uses foreground app identity and process information to manage presentation. These observations continue when presentation is disabled. They stay in memory, and QuotaTile does not record app history or inspect screens, conversations, internal Codex activity or input. Presentation uses two undocumented AppKit methods isolated from the Codex client. Clicking **Official Usage** opens a fixed OpenAI URL in your browser without passing account data.

## Diagnostics and support

QuotaTile holds up to twelve refresh events in memory with fixed outcomes and local timestamps. **About → Copy Diagnostics** places the app and OS versions, a strictly validated Codex version, last-check and measurement timestamps, a fixed local error and a bounded refresh summary on the system clipboard. It excludes personal and executable paths, account and plan data, quota values, balances, credentials and raw responses. Copying does not fetch usage or send anything. Other apps with clipboard access can read what you copy.

Use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues) for ordinary support. Issues are public once the repository is public. Review any diagnostic excerpt and share only a minimal, redacted example. Keep private details, sensitive reports, account data, raw logs and unreviewed screenshots out of Issues. [Reporting guidance](SECURITY.md#reporting-and-maintenance)

The developer-only self-test uses the real account through Codex and prints allowlisted protocol and usage metadata to the invoking terminal. It is separate from the support export.

## Four-icon source build

The optional four-icon source build uses a local helper for icon changes. It reads only this utility’s signed packages and transaction metadata such as paths, file hashes, icon choice and process identity. It has no Codex account access, network client or telemetry. Retained rollback packages contain application code and artwork. **Apply and Restart** runs the normal startup refresh. Preview selection alone does not fetch usage. Retained icon-switch journals can contain local paths and should stay private.

## Removing QuotaTile

Disable **Launch at Login** in Settings if you enabled it, then quit and remove the app. Preferences remain in the local app domain unless you separately remove them. The fixed-icon package leaves an empty per-user startup lock at `~/Library/Application Support/local.personal.CodexUsage.fixed-icon.lock`. You can remove it after all fixed-icon copies have quit. It holds no account data. QuotaTile has no updater, cloud sync or usage database.
