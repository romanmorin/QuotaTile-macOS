# Codex app-server protocol

QuotaTile reads usage over newline-delimited JSON-RPC on the official Codex
process’s stdin and stdout. It starts `codex app-server --stdio` only for a
refresh. See the [app-server documentation](https://developers.openai.com/codex/app-server)
for version-specific schemas and transports.

## Read sequence

1. Send `initialize` with the QuotaTile client name and app version. Disable
   experimental API and attestation, then send the `initialized` notification.
2. Send `account/read` with `refreshToken=false`. A supported signed-in account
   has type `chatgpt`.
3. Send `account/rateLimits/read` with an empty parameter object.
4. Read the account again with the same parameters and check pending
   notifications before accepting the snapshot.

Requests use unique numeric IDs for the lifetime of the process. A reply
matches only its numeric ID. Boolean IDs and unrelated replies never fulfill a
pending request. Every `account/updated` notification invalidates the current
attempt, including during startup. The client makes at most three attempts within
the original 25-second deadline. This includes initialization, time asleep and
the final notification check. A reply still awaiting verification when the
deadline expires cannot become a fresh reading. Sparse usage notifications
are ignored.

The opening and closing account reads must agree on type, plan and nullable
email. When either response supplies a top-level `userId`, both must supply
the same nonblank string. Compare the decoded value exactly, without trimming,
case folding or Unicode normalization. Missing and null both mean unavailable.
If both IDs are unavailable, the other checks still apply. QuotaTile discards
email and user ID after comparison. The usage response's `accountId` identifies
an account or workspace and is never compared to `userId`.

A known plan disagreement with the primary usage bucket also invalidates the
snapshot. The reads do not share a transaction identifier. A same-user
workspace change or an unobserved switch away and back can escape detection.

## Quota and time data

- A nonempty `rateLimitsByLimitId` map takes precedence. The `codex` bucket
  comes first if present, with others sorted by ID. Absent, null or empty maps
  use legacy `rateLimits`. The menu and Touch Bar use the first bucket; the
  popover can show all buckets.
- When the response says `ordinaryUsageAllowed: false`, QuotaTile warns
  that included usage is blocked. A bucket's `spendControlReached: true`
  reports a spending limit for that bucket only. Both warnings can apply,
  even without windows. Neither establishes whether other paid use is possible.
  The menu and Touch Bar replace the percentage with a warning for included
  usage or the first bucket's spending limit. The panel retains the measured
  unused percentage for affected windows alongside the warnings.
- Missing or null flags give no decision. Each verified read stands on its
  own. Balances, unused quota and reset times never prove permission or
  recovery. A reported `rateLimitReachedType` is separate context. Only
  recognized reasons get specific labels. Other strings get a generic label.
- Each bucket may contain primary and secondary windows. A finite
  `usedPercent` from 0 to 100 yields remaining percentage. Missing or invalid
  percentages stay unavailable. Window labels derive from the duration and
  `resetsAt` uses Unix seconds. Reset and verification timestamps display in
  the Mac’s time zone and use its clock preference. An elapsed reset cannot
  confirm that usage is available again.
- Credits may include `hasCredits`, `unlimited` and a string `balance`.
  Plain decimal balances are formatted for display without rounding. Under
  a restriction, a visible credit row without a recognized balance shows
  an unknown balance unless the credits are explicitly unlimited.
  `rateLimitResetCredits.availableCount` reports available usage limit resets
  separately from the balance and scheduled reset times. Zero is shown, a
  missing or null count is omitted, and QuotaTile never uses a reset.
- Plan strings describe the response. Known values have readable labels,
  including Pro and Pro (Max), and unknown values can pass through. The
  application does not derive pricing, entitlement or permission from these
  strings. A coherent read with no valid percentage updates verification time
  without replacing the last actual measurement timestamp.

## Failure behavior

The client ignores additive fields and rejects malformed types with a
sanitized error. Method/parameter errors `-32601` and `-32602` indicate an
unsupported protocol. Other server errors expose a numeric code and a fixed
local hint. The process caps a partial response line at two MiB and discards
stderr. Failure or expiry clears the visible account-derived data. QuotaTile
retains the last check and measurement timestamps for diagnosis. See
[Security](../SECURITY.md) for executable and credential boundaries.
