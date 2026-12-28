# Optional legacy Touch Bar contract

The menu bar is QuotaTile's primary interface. Touch Bar remains an optional
legacy presentation of the same verified Codex snapshot. The implementation is
not a Mac App Store target and does not promise future macOS/hardware support.
See the [README](../README.md#compatibility-and-test-scope) for tested-environment
limits. Physical compatibility can vary by Mac and macOS version.

## Presentation boundary

Public NSTouchBar/AppKit provides content. The isolated Objective-C bridge permits
only `presentSystemModalTouchBar:placement:systemTrayItemIdentifier:` and
`dismissSystemModalTouchBar:`. Both runtime selectors and exact ABI argument/return
types are checked before main-thread invocation; Objective-C exceptions become
fixed sanitized results. There are no DFR calls, hardware probes, input/screen
inspection, permission requests, host activation or global Touch Bar changes.
ABI availability and returned calls are not physical-display evidence.

The narrow adapted mechanism retains the exact upstream MIT notice in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). Its source provenance is
`yizhigou/codex-usage-bar` commit `ddb750c431a9d23d5f261185f129758d2555ecd0`,
`CodexUsageBarApp.swift:472–507`; its account reader and preferences were not imported.

## Shared state and lifecycle

- The 1.5.8 download defaults both switches to on and observes app and session
  changes even with presentation off. In 1.5.9, **Touch Bar usage display**
  defaults to off. Users who relied on the earlier default can enable it in
  Settings. Saved choices take precedence, and automatic display still defaults
  to on.
- In 1.5.9 the controller checks foreground identity and observes activation,
  termination and session changes only with both switches on and a usable API.
  Disabling observation forgets the host. Re-enabling checks the current
  foreground, and presentation rechecks the host process before showing the bar.
  The menu and the refresh check on wake remain independent.
- One UsageStore snapshot drives the menu, popover and Touch Bar. Presentation,
  foreground, visibility and language changes never fetch usage. Refresh calls the existing coordinator.
  Preserve 1/5/15/30-minute intervals, coalescing, cancellation, completion-based
  scheduling and bounded backoff. Unknown/expired/unverified data stays unavailable.
- Automatic presentation follows the dedicated ChatGPT host bundle identity,
  including ordinary chats. It does not inspect conversations or internal Codex
  activity. Both saved Touch Bar preferences are independent of the menu.
- There is one automatic attempt per eligible foreground host-process session.
  Utility popover/Settings focus dismisses while retaining the consumed session;
  returning to the same host does not re-arm. Third-party activation, host restart,
  inactivity or disable/re-enable resets eligibility. Respect system dismissal.
- Visibility is advisory. Failed/unavailable presentation does not retry, fetch
  or affect menu functionality. Disabling, inactivity and normal Quit dismiss
  owned presentation and preserve existing account-worker cleanup.
- No manual Touch Bar Show/Hide/Cancel or app-provided Dismiss control is exposed.
  With automatic presentation disabled, Touch Bar remains inactive.

## Content, localization and layout

At most two main-bucket windows share native flexible allocation. Each complete
localized label uses an outward-rounded native fitting width; explicit paging
appears only when the measured content cannot fit. Paging changes presentation
only, without fetching, scheduling or re-presenting. No fixed hardware width
is assumed. The popover continues to show every bucket.

If included usage is blocked or the first bucket has reached a spending
limit, the strip shows the applicable warnings in place of its percentages
and rails. Narrow layouts use a short label with the full warning available
to accessibility. The popover keeps the measurements and shows spending
limits on other buckets next to the affected quota.

English (US), German, Russian, Ukrainian, Spanish, Italian, French, Turkish,
Portuguese (`Português` / `pt-BR`), Simplified Chinese (`简体中文` / `zh-Hans`),
Traditional Chinese (`繁體中文` / `zh-Hant`), Indonesian (`Bahasa Indonesia` / `id`),
Vietnamese (`Tiếng Việt` / `vi`), Japanese and Korean share the same state and
typed-format validation. System resolution and locale changes affect presentation
only. Reset times use the Mac’s clock format and time zone. Labels retain
the local AM/PM marker when using a 12-hour clock and include a year when the
reset falls outside the current local calendar year.

Warning severity uses valid unrounded remaining usage: above 20% normal, above
10% through 20% orange, and 0% through 10% red. Missing/stale/unverified data is
neutral. Menu decoration remains independent. The accessibility container derives
its label from the current snapshot and hides descendants that could retain stale
percentages. Refresh remains a native accessible button.

## Verification limits

Synthetic tests cover absent/mismatched API, failures, consumed sessions, dismissal,
refresh coordination, invalidation and localized fitting/paging. They do not
prove physical display, retained keyboard focus, sleep/wake or login/reboot
behavior on every machine. Spoken VoiceOver announcements remain unverified.
