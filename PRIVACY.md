# Privacy

[Legal Notice / Impressum](https://quotatile.statichost.page/)

## Before opening

QuotaTile checks usage automatically at launch, before you open Settings. If it finds a supported Codex installation, it starts the local Codex process. Codex uses your existing sign-in to contact OpenAI for account and usage information.

QuotaTile sends its client identifier (`personal_codex_usage`), display name (QuotaTile) and version to the local Codex process. Codex may include client information in requests to OpenAI. See [OpenAI’s app-server documentation](https://developers.openai.com/codex/app-server/).

Codex manages its own authentication, network requests and local state. QuotaTile communicates with Codex through local input and output streams. It has no direct HTTP client, asks for no API key and does not read tokens, browser data or another app’s Keychain credentials. The maintainer receives no usage reports from the app.

## What stays on the Mac

QuotaTile checks the account before and after reading usage. To detect a switch, it compares the email address and ChatGPT user ID in memory when Codex supplies them, then discards them. QuotaTile does not display, log, save or copy either value or retain an identity hash. It ignores the separate account ID and banners in the usage response.

QuotaTile hides the reading if the user ID changes, appears in only one check or is invalid. If neither check supplies a user ID, QuotaTile relies on the other account details and change notifications. A workspace switch by the same user or a switch away and back between checks can go undetected.

Account type, plan, quota buckets, credits and reset times stay in memory and clear on failed verification or expiry. Last-check and measurement timestamps and verified local executable and version metadata stay in memory after invalidation. QuotaTile writes no usage history. Refresh interval, icon visibility, app language, app and menu appearance and Touch Bar choices are stored in the local preferences domain.

QuotaTile has no telemetry, analytics, remote logging or crash-reporting SDK. It discards the Codex process’s error stream and requests that Codex disable analytics and telemetry exports. macOS may generate its own system diagnostics.

## Optional features and permissions

QuotaTile requests no Accessibility, Input Monitoring, Screen Recording or Full Disk Access. The unnotarized download can encounter a macOS opening warning. Follow the [checksum and opening instructions](README.md#download-and-first-opening) before deciding whether to open it. **Launch at Login** is optional. macOS stores that registration if you enable it.

**Touch Bar in the 1.5.8 download.** Both switches default to on. While running, QuotaTile observes app activation, termination and session changes and checks foreground app identity and process information even when presentation is off.

**Touch Bar in the 1.5.9 source.** The display defaults to off. Both saved choices are respected. If you previously relied on the default, turn on **Touch Bar usage display** in Settings. The separate automatic option still defaults to on. QuotaTile observes those events and checks the foreground app only while both switches are on and the presentation API is available. Turning either switch off ends observation and clears the remembered host process. The menu bar and refresh checks on wake work independently.

In both versions, app identity stays in memory. QuotaTile does not record app history or inspect screens, conversations, internal Codex activity or input. Presentation uses two undocumented AppKit methods isolated from the Codex client.

**Official Usage** opens the Codex usage page on OpenAI’s site. **Privacy** and **Security** in **Settings → About** open the project documents on GitHub. QuotaTile opens these fixed links in your browser only when you select them. It adds no account details, usage data, local paths or tracking parameters.

## Diagnostics and support

QuotaTile holds up to twelve refresh events in memory with fixed outcomes and local timestamps. **Settings → About → Copy Diagnostics** places the app and OS versions, a strictly validated Codex version, last-check and measurement timestamps, a fixed local error and a bounded refresh summary on the system clipboard. It excludes personal and executable paths, account and plan data, quota values, balances, credentials and raw responses. Copying does not fetch usage or send anything. Other apps with clipboard access can read what you copy.

The optional developer self-test queries the real account through Codex. It prints selected protocol and usage information to the terminal. Those details are separate from **Copy Diagnostics**.

## GitHub Issues

Use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues) for ordinary questions and bugs. Public reports can show your GitHub name, timestamps, text and attachments. Use a short example with made-up data. Keep passwords, account details, balances, local paths, raw logs and private screenshots out of public reports.

### Privacy requests

Roman Morin maintains QuotaTile and is responsible for handling project support and privacy requests. For questions about your personal data, email [quotatile.privacy@icloud.com](mailto:quotatile.privacy@icloud.com). Include an issue link or number when it helps locate the information. An address you can receive replies at and a short description are enough to start. Keep identity documents and the sensitive information itself out of the initial message. For vulnerabilities, see the [security reporting guidance](SECURITY.md#reporting-and-maintenance).

### How support information is used

I use issue text, GitHub names, dates, attachments and information you send by email to answer questions, investigate bugs and document fixes. Posting or emailing is optional. I need enough information to understand the request and a way to reply.

For ordinary support covered by the GDPR, I rely on my legitimate interests in supporting and maintaining QuotaTile under Article 6(1)(f). I handle data protection requests under Article 6(1)(c) where the law requires me to act.

GitHub hosts the public discussion and can send subscribers copies. Apple provides iCloud Mail for private correspondence. I keep private requests out of public issues. GitHub and Apple describe processing outside the European Economic Area and the safeguards they use, including standard contractual clauses for relevant transfers. Their privacy statements explain where to learn more about those safeguards. [GitHub privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement#international-data-transfers) · [Apple privacy policy](https://www.apple.com/legal/privacy/en-ww/)

### Retention and removal

I keep technical discussions while they help maintain QuotaTile. Closing an issue leaves the discussion visible. When I learn of unnecessary personal details, I remove them from material I can edit, including earlier comment revisions where possible. Notifications and other people’s copies can persist. [GitHub’s guidance on comment history](https://docs.github.com/en/communities/moderating-comments-and-conversations/tracking-changes-in-a-comment)

I delete private correspondence and attachments once the request is resolved and follow-up is complete. If a legal duty or a specific legal claim requires a record, I keep the information needed for as long as that reason applies.

### Your rights

Where the GDPR applies, you can ask for access, correction, erasure or restriction of processing. You can also complain to a data protection authority. [European Data Protection Board guidance](https://www.edpb.europa.eu/topics/key-gdpr-concepts/data-subject-rights_en)

**Right to object.** You can object to processing based on legitimate interests for reasons relating to your particular situation. Use the privacy email above.

## Four-icon source build

The optional four-icon source build uses a local helper for icon changes. It reads only this utility’s signed packages and transaction metadata such as paths, file hashes, icon choice and process identity. It has no Codex account access, network client or telemetry. Retained rollback packages contain application code and artwork. **Apply and Restart** runs the normal startup refresh. Preview selection alone does not fetch usage. Retained icon-switch journals can contain local paths and should stay private.

## Removing QuotaTile

Turn off **Launch at Login** in Settings if you enabled it. Quit with the power button in the menu bar panel and move the app to the Trash. Your preferences stay on the Mac unless you remove them separately.

The fixed-icon package leaves an empty per-user startup lock at `~/Library/Application Support/local.personal.CodexUsage.fixed-icon.lock`. You can remove it after all fixed-icon copies have quit. It holds no account data. QuotaTile has no updater, cloud sync or usage database.
