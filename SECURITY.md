# Security model

This utility trusts the locally installed Codex executable and the local macOS user account. It is a personal, audit-friendly UI, not a security boundary against a compromised user account or malicious replacement of an installed executable.

## Invariants

Never read browser cookies/storage, scrape ChatGPT, read/copy access tokens from Codex authentication files (`auth.json`), or access Codex/ChatGPT Keychain credentials. Never extract authentication to call undocumented OpenAI HTTP endpoints. Never send usage or credentials to a third party. No analytics, telemetry SDK, crash reporting, advertising, remote logging or runtime package dependencies. No raw responses or upstream error prose in logs/diagnostics.

QuotaTile checks account metadata before and after reading usage. It compares email and the optional ChatGPT user ID only in memory to detect a switch, then discards both. Account notifications are invalidation events, never authorization. A fresh opening/closing metadata comparison and unchanged process-local notification generation are required; three attempts share the same deadline. Previous account-derived display data is cleared on failure or expiry. This does not establish atomic backend identity. Only `initialize`, `initialized`, `account/read` with `refreshToken=false`, and `account/rateLimits/read` are sent. `--version` is also executed. No login/logout, account alteration, purchase, reset-credit consumption, conversations, prompts, tasks or tools. The official process may perform its own normal authentication refresh and local bookkeeping; “read-only” describes this utility's RPC surface, not a promise that Codex never writes internal state.

## Trust boundary and mitigations

- No shell is launched by production code. Executable arguments are arrays. Fixed discovery priority; resolved executable must be a regular executable in `/Applications`, `/opt/homebrew`, or `/usr/local`, and not world-writable. The current nested ChatGPT CLI candidate is a Mach-O inside the official app bundle; before selection, both the parent and nested bundles must pass strict macOS code-signature checks for their expected identifiers and OpenAI team. Arbitrary PATH, temporary locations, the bundled shell wrapper and custom executable selection are excluded. The legacy fixed candidates retain their original structural checks; those do not authenticate a vendor signature or defend against a locally compromised installation/ancestor directory. Install official Codex from a trusted source.
- Child environment is restricted to HOME, fixed system PATH, LANG and TERM. No API keys, proxy variables, library injection or custom CODEX_HOME are inherited. The real user's default Codex account/configuration is used.
- Child working directory is `/`, avoiding this repository's project configuration. The utility never reads user Codex configuration itself. Official Codex still interprets its own user settings and owns its internal side effects and network behavior.
- Child overrides `analytics.enabled=false`, `otel.exporter="none"`, and `otel.trace_exporter="none"`. No analytics opt-in CLI flag is passed. Future Codex configuration semantics may change; validate these overrides during upgrades.
- Bounded time and response-buffer size; no stderr accumulation. Child output is untrusted JSON data, not executable instructions. Error messages are fixed local strings and numeric RPC codes only.
- About support copies exclude executable paths, account/plan identifiers, quota values, balances and raw responses. They contain app/OS/strictly validated CLI version, fixed errors, timestamps and the bounded scheduler trace. Separate internal/developer diagnostics sanitize identifiers to at most 60 ASCII letters, digits, underscore or hyphen; these internal details are not the support export.
- No App Sandbox: the utility must execute the installed Codex process with its existing account access. The bundle uses hardened runtime and ad-hoc signing for local builds. Ad-hoc signing is not notarization or vendor authentication.

## Reporting and maintenance

For ordinary bugs and questions, use [GitHub Issues](https://github.com/romanmorin/QuotaTile-macOS/issues). Include the app version and a short example with made-up data. If relevant, include your macOS version and Mac architecture. Treat the report as public. Check any diagnostic excerpt before sharing it. Omit account data, credentials, private paths, raw logs and unreviewed screenshots. See [how reports are handled](PRIVACY.md#github-issues).

For **sensitive security concerns**, check the repository’s [security advisories](https://github.com/romanmorin/QuotaTile-macOS/security/advisories). If GitHub shows **Report a vulnerability**, use that private form. If the button is missing, keep the details private. Never post them in an issue, pull request or discussion. [GitHub’s guide to private reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

The [README](README.md#compatibility-and-test-scope) describes the tested environments. Changes to network access, authentication handling or account mutations require a separate security review.

## Touch Bar presentation boundary

Only `presentSystemModalTouchBar:placement:systemTrayItemIdentifier:` and `dismissSystemModalTouchBar:` are permitted in the isolated Objective-C bridge. Both signatures are validated before main-thread invocation; exceptions become fixed enum results. Public AppKit supplies content and app-level foreground observation. No private hardware probe, global configuration, screen/input access, app injection or additional permission is used. Failure does not alter usage state or trigger retries/reads. Physical support must be checked separately; future macOS compatibility and App Store eligibility are not asserted. The adapted mechanism's MIT notice is retained in source and the signed bundle.

## Local application-icon replacement

The standalone fixed-icon package carries the exact `fixed-icon` mode in its
sealed Info.plist. It omits the helper and variant store. Only this marker skips
the startup icon lease and omits the Settings icon controls. Packaged apps with
no marker or an unknown value keep the guarded startup path.

Fixed-icon copies use an exclusive lock in the current user's Application
Support directory before creating UI or fetching usage. All fixed copies for
that user use the same persistent lock file, independent of their install paths.
The process holds the lock until exit. This lock applies only to fixed copies.

Settings delegates replacement with Midnight, Frost, Boreal or Graphite to an account-free helper. `IconSwitching` has no CodexCore or network dependency. The helper is signed during the build, uses direct `posix_spawn` with only `LANG=C`/`LC_ALL=C`, discarded standard streams and inherited lock/directory descriptors, and never launches a shell or terminates another application. Packaged GUI startup and the helper share one exclusive instance/transaction lease. Preparation and helper readiness precede normal Quit. Cancellation waits for owned-child cleanup.

Complete inert variants must match the running app's strict/deep/all-architecture signing policy, identifier, hardened runtime, absent entitlements, bounded executable code and every common resource/helper byte. Only the allowlisted icon plist choice and its embedded signature may differ; both artwork sets are identical and ICNS digests are pinned. Request/journal paths are fixed, private, bounded and tied to filesystem/process identities. Descriptor-relative same-volume atomic exchange retains the exact original app and verifies the new app before requesting restart. Verification failure restores the original before any launch request. Once restart is requested, no automatic rollback can replace a running app.

Inventories also authenticate root/type/POSIX modes. Main/helper require owner execute and current-user executable access; directories require owner read/search and special permission bits are rejected. ACLs are not serialized and access is checked at validation time. The development-only builder wrapper holds the same authenticated lease through publication, rollback and cleanup; the environment marker alone cannot authorize inherited descriptors. It is not part of the shipped app.

The unsealed candidate root directory modification time advances so Finder observes the changed icon; no custom FinderInfo/resource fork, sealed resource edit, runtime signing, administrator permission, global icon-cache purge, Finder/Dock restart or login-registration mutation is used. Original copies and allowlisted transaction journals remain in private hidden sibling transaction folders for manual recovery. Ordinary relaunch performs the existing read-only startup refresh. This is not an updater or a trust boundary against malicious same-user interference; ad-hoc signing does not authenticate a vendor. Protected/shared locations, unsupported volumes and missing variants are deliberately unavailable.
