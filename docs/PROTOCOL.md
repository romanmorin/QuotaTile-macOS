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
the original 25-second deadline. Sparse usage notifications are ignored.

The opening and closing account reads must agree on type, plan and nullable
email. Email is compared transiently and discarded. A known plan disagreement
with the primary usage bucket also invalidates the snapshot. The protocol does
not supply a shared transaction identifier. An unobservable account or
same-email workspace change can escape detection.

## Quota and time data

- A nonempty `rateLimitsByLimitId` map takes precedence. The `codex` bucket
  comes first if present, with others sorted by ID. Absent, null or empty maps
  use legacy `rateLimits`. The menu and Touch Bar use the first bucket; the
  popover can show all buckets.
- Each bucket may contain primary and secondary windows. A finite
  `usedPercent` from 0 to 100 yields remaining percentage. Missing or invalid
  percentages stay unavailable. Window labels derive from the duration and
  `resetsAt` uses Unix seconds. Reset and verification timestamps display in
  the Mac’s time zone and use its clock preference. An elapsed reset cannot
  confirm that usage is available again.
- Credits may include `hasCredits`, `unlimited` and a string `balance`.
  Plain decimal balances are formatted for display without rounding. Unknown,
  unavailable and unlimited values retain their own presentation. If present,
  reset-credit summaries supply a count only. QuotaTile never consumes them.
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
