# frugalbar — track AI usage & dev limits

<p align="center">
  <img width="652" alt="FrugalBar quota popover mockup with an inferred reset-token event" src="docs/assets/frugalbar-screenshot.png" />
</p>


A native macOS menu bar app that shows how much headroom you have left across AI subscriptions, API spend caps, and developer rate limits.

The popover groups pools by provider in **5H / WK / MO** columns. Expand a provider to see the share left and reset time for each pool, then select a pool to open its inspector. Red percentages show exhausted usage. An even-pace tick appears when the vendor publishes the window length and reset. See [docs/inspector.md](docs/inspector.md).

---

## Why FrugalBar?

Modern engineering workflows rely on many AI models and developer platforms (Claude, OpenAI, Gemini, GitHub Copilot, OpenRouter, DeepSeek, Refuseless, Grok, Kiro, OpenCode, DevPass, Command Code, ClinePass, Muse, OpenDesign and the GitHub APIs). However:

- **Surprise quota exhaustion**: Running multi-step autonomous agent runs or code generation tasks often grinds to a halt midway through a long job because a hidden rate limit or budget cap was breached.
- **Scattered dashboards**: Checking balances requires navigating half a dozen provider dashboards, consoles, and billing portals.
- **Inaccurate estimations**: Many tools guess or synthesize quotas. **FrugalBar never fakes a quota** — if a vendor publishes actual limit telemetry, it draws a real gauge; if not, it reports verified key status honestly without fabricated percentages.
- **Glanceable decision making**: With a discreet menu bar indicator and responsive dark popover, you know immediately whether you have enough headroom to kick off your next agent workflow or batch job.

---

## Installation & Distribution

### Homebrew (Recommended)

Install `frugalbar` in a single command:

```bash
brew install seankoji-com/tap/frugalbar
```

*(Or tap the repository first: `brew tap seankoji-com/tap && brew install frugalbar`)*

To start FrugalBar and have it launch automatically at login:
```bash
brew services start frugalbar
```

To override the Gemini API endpoint for the Homebrew service (defaults to
`https://daily-cloudcode-pa.googleapis.com`), set the launchd environment before starting it:

```bash
launchctl setenv FRUGALBAR_GEMINI_API_BASE https://daily-cloudcode-pa.googleapis.com
brew services restart frugalbar
```

Remove the override with `launchctl unsetenv FRUGALBAR_GEMINI_API_BASE` and
restart the service to return to the default endpoint.

To stop it and remove it from login items:
```bash
brew services stop frugalbar
```

Or run it directly:
```bash
frugalbar &
```

### Direct Download & Swift Package

You can download prebuilt release binaries from [GitHub Releases](https://github.com/seankoji-com/frugalbar/releases) or run from source:

```bash
# Clone and run from source
git clone https://github.com/seankoji-com/frugalbar.git
cd frugalbar
swift run
```

---

## Quick Start & Configuration

1. Launch `frugalbar` or click the menu bar status icon.
2. Open **Settings → Services** from the gear menu, then choose a service.
3. Add your provider credentials:
   - **GitHub**: One PAT covers REST, GraphQL rate limits, and Copilot subscription status.
   - **OpenRouter**: Use an API key. With a provisioning key, FrugalBar shows the live account credit balance. Otherwise it reports that key's own spend: against its spend cap when the key has one, and as lifetime spend when it has none — the case for a key created without a cap. The per-window spend columns are gone — the balance or the key's spend is the one figure the row reports.
   - **DeepSeek**: Paste a `sk-…` API key, or set `DEEPSEEK_API_KEY` / enable CLI discovery to read the OpenCode auth.json entry, to show the prepaid credit balance.
   - **Refuseless**: Paste an `abl_…` API key, or set `REFUSELESS_API_KEY` / enable CLI discovery to read the OpenCode auth.json entry, to show the prepaid credit balance.
   - **Antigravity**: Connect Google OAuth once for Gemini, Argon and "Claude". Gemini and the shared Claude/GPT pool are independent allowances and share one service heading, each with its own row and visibility control. Argon's own row is retired only when the vendor's summary states the merge: no Argon group on any host and the `Gemini Models` group's description names Argon among its models. A summary that omits the group without stating that merge leaves Argon unavailable rather than retired. FrugalBar never substitutes Gemini's windows for an Argon reading. The shared Claude/GPT pool is independent of direct Claude Code. The rows reuse each host's project-scoped response within a refresh, and each falls through to the alternate host when its own pool is absent or disabled. A missing or malformed published pool stays unavailable.
   - **Anthropic Claude**: Sign in with the Claude Code CLI or connect a CLI Proxy hub. FrugalBar discovers every enabled Claude account in the configured hub and reads each account separately. Enable CLI discovery to include this Mac's Claude Code session. Matching published account and organization IDs prevent a verified local session from appearing twice; sources without a verified identity stay separate.
   - **OpenAI / ChatGPT**: Sign in with the Codex CLI or connect a CLI Proxy hub; enable CLI discovery and FrugalBar reads that session.
   - **OpenCode Go**: In **Settings → OpenCode Go**, enter a name and API key under **Accounts** and choose **Add account**. Add one per OpenCode account; each gets its own row and history. If one OpenCode account still holds several Go workspaces, you can also choose **Connect account** and sign in to OpenCode Console, then **Verify workspaces** and **Use these workspaces**. Both kinds are monitored together. If you upgrade from a version where the sign-in had replaced your API keys, those entries are switched off once; switch any of them back on in the list.
   - **Grok**: FrugalBar first reads the configured CLI Proxy hub's enabled `xai` account, then falls back to a local Grok CLI login (`grok login`) via `~/.grok/auth.json` when CLI discovery is enabled. Open the Grok row's inspector and check **Source** to verify which route supplied the reading.
   - **Kiro**: Sign in with the Kiro CLI or IDE; enable CLI discovery and FrugalBar reads the CLI's own state database.
   - **DevPass**: Paste an `llmgtwy_…` key from the LLM Gateway dashboard.
   - **Command Code**: Sign in with the `cmd` CLI (`cmd login`); enable CLI discovery and FrugalBar reads `~/.commandcode/auth.json`. A `user_…` API key can also be pasted directly, or set `COMMAND_CODE_API_KEY` / `COMMANDCODE_API_KEY`.
   - **ClinePass**: Sign in with the Cline CLI (`cline auth`) or the Cline extension; enable CLI discovery and FrugalBar reads `~/.cline/data/settings/providers.json` (or `$CLINE_DATA_DIR`). A Cline API key from app.cline.bot can also be pasted directly, or set `CLINE_API_KEY` / `CLINEPASS_API_KEY`.
   - **Muse**: Sign in with the Muse Code CLI (`muse login`); enable CLI discovery and FrugalBar reads that login from the macOS Keychain. Paste the OAuth access token to skip discovery — the minted `api_key` is **not** accepted and answers 401. When the CLI response omits usage, connect the read-only portal session under **Settings → Muse → Muse portal quota** and select the team holding your subscription.
   - **OpenDesign**: In **Settings → OpenDesign**, choose **Connect account** and sign in. Verify and confirm the detected workspaces. When upgrading, FrugalBar keeps the existing OpenCode and OpenDesign readings active until you verify and confirm the replacement account connections. If an earlier workspace cannot be matched, its connection stays active unless you explicitly replace it.

Credentials are validated against live vendor endpoints upon saving to immediately catch typos or permission issues.

---

## Preferences

Open **Settings…** from the gear menu or press ⌘,. Choose **Services** to see connection status and set the order of the popover's provider list and Wallet. Select a service to manage its accounts, credentials, monitoring, renewal dates and reset alerts. Turning off monitoring stops polling and keeps saved credentials.

| Section | What it does |
|---|---|
| **Connections** | Opt in to discovering credentials from local CLI tools |
| **Display** | Show the desktop widget and set its position |
| **Notifications** | Quota recovery and AI event notifications |
| **Phone & Watch** | Sync readings to Android and Wear OS in builds with sync enabled |
| **History & Data** | AI event tracking, and where quota history is kept |
| **How to read** | A guide to the popover and its symbols |
| **About** | Version and links |

The running version is shown in the popover footer ("v1.4.2", or "dev" for a local build) and in **About**.

Antigravity settings control the independent Gemini, Argon (when the vendor publishes it) and Claude/GPT pools. The popover lists the Claude/GPT pools under Claude. DeepSeek groups OpenCode Go workspaces, Command Code and OpenDesign alongside the separate API credit balance. Spent rows show a countdown badge when a reset time is available.

Claude accounts have separate rows under one heading, with stable account numbers and nicknames editable in Settings → Claude Code → Claude accounts. Each row opens its own inspector; its rail connects only its own reset tickets and model limits. A failed account keeps its last reading marked stale, or shows unavailable when it has no reading. Hiding Claude stops discovery and polling for all its accounts. Account history stays separate, and older readings without an account identity remain under "Claude (unattributed)". Local token activity and the linked Console monthly credit are not assigned to named accounts because those sources do not identify the subscription that owns them.

ChatGPT usage credits appear in the Wallet as the **ChatGPT bonus** line. In Settings → Codex, record your account's original credit allowance and expiry to draw its % used bar and expiry countdown; without an allowance, the line shows the live balance in credits. The same section can refine a generic Pro label to Pro 100 or Pro 200. Reset tickets are Wallet lines of their own, each with its expiry countdown. Credit balances retain their exact decimal value in history; the sync-v1 companion format accepts only integer credits, so a fractional balance exports as an unavailable `outOfRange` metric rather than a rounded figure.

---

## What It Can Actually Measure

Not every vendor publishes usage telemetry. Where a vendor doesn't provide real consumption numbers, FrugalBar states so explicitly instead of fabricating an estimate:

| Provider | Source | Telemetry Provided |
|---|---|---|
| **GitHub REST** | `GET https://api.github.com/rate_limit` → `resources.core` | Live gauge: requests/hour remaining with reset countdown |
| **GitHub GraphQL** | `GET https://api.github.com/rate_limit` → `resources.graphql` | Live gauge: points/hour remaining with reset countdown |
| **OpenRouter** | `GET https://openrouter.ai/api/v1/auth/key`, then `GET https://openrouter.ai/api/v1/credits` | Live account credit balance in USD when the key may read it; otherwise that key's spend — against its cap, or as lifetime spend when the key has no cap. One figure per row: the per-window spend columns (`usage_daily` / `usage_monthly`) were removed, since they are UTC-calendar-aligned with no reset timestamp and read as spend that vanished. `usage_weekly` is still decoded: where the payload carries it, the row captions that key's spend with its week figure |
| **DeepSeek** | `GET https://api.deepseek.com/user/balance` with the DeepSeek API key | Live prepaid account credit balance in the account's own currency (USD or CNY), with the granted and topped-up split. DeepSeek publishes no spend window and no cap, so this is a balance and never a gauge; the vendor's `is_available` flag carries the critical band |
| **Refuseless** | `GET https://api.refuseless.com/v1/credits` with the Refuseless API key | Live prepaid account credit balance in USD (`balance`: paid credit only, so promo credit and plan allowances are not counted). The call is free and the vendor allows 60 reads a minute per key. `available` is not shown, because the vendor caps it by the key's own budget, which would put a key cap under an account-credit label. A unit other than `usd` is a bad response, never converted. A 401 or 403 is read as a key or account problem only when the body is the vendor's own JSON error and names one of its documented codes; an unknown code is an unexpected response, and an HTML page such as a Cloudflare block is reported as "not in its API's format", never as a rejected key. On 30 Nov 2026 Cloudflare returned its block page to a bare `curl` (with a key) and to a keyless request with this app's User-Agent, yet a locally installed build's authenticated read returned a balance. That figure has not been cross-checked against the vendor's dashboard |
| **OpenAI / ChatGPT** | `GET https://chatgpt.com/backend-api/wham/usage` via the Codex session or CLI Proxy hub; `/wham/rate-limit-reset-credits` for ticket expiries; the optional signed-in Platform billing page for the API-organization credit grant | Live subscription windows, banked reset tickets and credit balance. An account-specific allowance and expiry entered by the user add a separate usage-credit bar; they never change quota urgency, sorting or advice. When the optional Platform billing connection is enabled, the linked organization's monthly API credit grant is drawn as its own **API credit** bar from the grant's published allowance, remaining amount and expiry. Credits are never converted to money or folded into a quota. |
| **GitHub Copilot** | `GET https://api.github.com/copilot_internal/user` with the GitHub OAuth token | Live gauge: premium-interaction and chat allowances, with reset date. Plans billed by token publish no window and say so |
| **Google Gemini** | `POST daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary`, falling back to `cloudcode-pa.googleapis.com/v1internal:` (Google OAuth; `User-Agent: antigravity/cli/1.4.3`) | Project-scoped five-hour and weekly Antigravity windows, plus the paid subscription tier. The User-Agent is a pinned compatibility identity, not FrugalBar's app version; bare `antigravity` and unversioned `antigravity/cli` headers can omit Gemini entirely. Revalidate the pin if Google changes its client routing; the live comparison and limits are recorded in [the investigation](docs/gemini-quota-investigation.md). The first host whose summary yields a Gemini window is used, and disabled buckets are not drawn. Failures remain unavailable rather than substituting another quota pool |
| **OpenCode Go** | `GET https://opencode.ai/zen/go/v1/usage` with each account's API key, and the OpenCode Console workspace list and workspace-scoped Go status through the in-app sign-in | Rolling, weekly and monthly quota and reset times for each account or workspace. The plan label appears when OpenCode supplies a recognised tier |
| **Anthropic Claude** | OAuth usage endpoint (`GET https://api.anthropic.com/api/oauth/usage`), via CLI Proxy or directly | Live 5-hour and 7-day quota from the active CLI Proxy or Claude Code OAuth session. When the same payload carries a credit pool (`spend` or the older `extra_usage`), its monthly limit and remaining balance appear as an **Extra usage** entry in the API Spend & Credits card; the promo / cloud-session credit (`iguana_necktie`) appears as its own entry, with its expiry stated as a date. A monthly pool (`spend` or `extra_usage`) that publishes no limit yields no entry even when it reports a spend figure, because a balance row must never print what was used; the promo credit is shown whenever the payload published its own remaining balance |
| **Grok** | `GET https://cli-chat-proxy.grok.com/v1/billing?format=credits` with the Grok CLI's token | Live gauge: percentage of the plan's credit allowance used, plus the billing period xAI names (weekly or monthly) and its reset. On-demand spend appears as a second bar once enabled |
| **Kiro** | `POST https://codewhisperer.us-east-1.amazonaws.com/` (`AmazonCodeWhispererService.GetUsageLimits`) with the Kiro CLI's token | Live gauge: plan credits used against the monthly allowance with reset date, plus separate bars for bonus credits (with expiry) and for overage once the account has it switched on |
| **DevPass** | `GET https://api.llmgateway.io/v1/key` with the LLM Gateway API key | Live gauge: plan credits used against the fixed monthly allowance — DevPass is a monthly product and that is all FrugalBar tracks for it |
| **Command Code** | `GET https://api.commandcode.ai/alpha/billing/credits` and `/alpha/billing/subscriptions` with the `cmd` CLI's API key | Live gauges for the 5-hour and weekly windows and for monthly credits on a recognised plan. The subscriptions response can supply a missing plan ID. The monthly cell shows the published cycle reset when the subscriptions plan matches and the vendor explicitly reports zero purchased and free credits. The vendor's `limited` flag is read by the `cmd` CLI only to draw its window meters, so it is not drawn as a block; a window or the credit pool at its cap shows as spent from its own figures. Without a recognised plan, the balance is available in the tooltip and VoiceOver. |
| **ClinePass** | `GET https://api.cline.bot/api/v1/users/me/plan/usage-limits` with the Cline API key or account token | Live gauges: the 5-hour, weekly and monthly ClinePass windows as percentages with reset times. The account's credit balance is deliberately not shown: the API's unit for it is undocumented. HTTP 404 means the account has no ClinePass subscription, and is reported as such |
| **Muse** | `POST https://api.meta.ai/muse-code/key` with the Muse Code CLI's OAuth session token; optional read-only `dev.meta.ai` portal session | The mint's `subs_usage` stays primary. When an active subscription omits it, **Settings → Muse → Muse portal quota** offers an in-app sign-in and explicit team picker. Every quota read rechecks account email, team membership and published plan before drawing published used/limit pairs. Idle, expired or unknown windows stay absent. Opt-in and team selection survive restart; WebKit retains this app's Meta sign-in in a dedicated store. The executable embeds the legacy WebKit identifier `frugalbar`, preserving existing Claude website data and the dedicated Muse store across the `QuotaBar`/`frugalbar` rename without copying either store. Any local `.app` wrapper must use exactly `frugalbar` as its bundle identifier; preferences remain in the separate `com.quotabar.app` suite. **Disconnect** disables portal reads, clears the team and that store, and rejects in-flight results without touching other website sessions. Browser cookies are never imported or credential strings extracted. Missing usage retains the published plan and explains the absent window. Payment requirements remain visible. FrugalBar never makes a model call to obtain usage |
| **OpenDesign** | Account workspace list, then `GET …/workspaces/{id}/billing/coding-plan-usage` through the in-app sign-in | Separate 5-hour and weekly coding-plan gauges for each workspace, plus a monthly gauge when OpenDesign publishes one. The app requires a matching workspace ID and a valid limit for each window. Credits are allowance units. Cookies stay in WebKit |

One figure is deliberately outside this table: the **prepaid credit for the
Cloud Billing account behind a Google AI Studio Gemini API key**. The balance
belongs to that billing account, shared by every project and key on it. Google
exposes the Prepay balance and Developer Program credit only in AI Studio's
Billing tab, and no documented API returns them for an API key, so FrugalBar
cannot measure them. It records the figures you configure in Settings, labelled
**configured** rather than measured. The popover draws only the spend cap, as
an **API credit** line with a calendar-month progress bar, in the same
separate-line anatomy as OpenAI's API credit; the fill measures elapsed
calendar time, not spend, because no Gemini API endpoint reports it. The bar
enters no quota fraction, urgency, ranking, advice or balance history. See
[docs/gemini-api-credit.md](docs/gemini-api-credit.md).

### Caveats worth knowing

Two of these readings carry a cost or routing characteristic the table can't show:

- **Linked OpenAI API-organization credits**: Settings → Codex → OpenAI monthly API credit opens the OpenAI Platform billing page in the app's WebKit session. Select the organization linked to your eligible ChatGPT subscription and open Billing → Credit grants. FrugalBar observes that page's credit-grants response and draws the monthly grant (its published allowance, remaining amount and expiry) as the **API Credit** line beside the ChatGPT icon in the Wallet: the bar's % used and countdown, with the allowance as the figure. It uses only the selected grant's own `grant_amount`/`used_amount`, and only when it publishes both ends of a monthly span and either expires at the ChatGPT subscription's published cycle end or carries the platform's subscription-benefit label. The summary's `total_available` is ignored because it also totals purchased credits; annual Business grants, grants without a start, grants that match neither the cycle end nor a label, and two matching grants draw no line rather than a guessed one. The grant has its own read time: a quota outage neither erases it nor marks it stale, while a failed billing refresh keeps the last grant and marks it stale. A grant that disappeared or expired removes the row. The session reloads the billing page at most every five minutes, holds its refresh for five seconds, and never reads headers, cookies or a session token. Disconnect clears the cached grant and stops these reads; sign out inside the connection window to end the WebKit login. This connection can be a different account from the Codex session, so choose its organization deliberately.
- **Linked Claude Console credits**: Settings → Claude Code → Claude monthly API credit opens a Claude sign-in in the app's WebKit session. Open Billing for the organisation you want to show. FrugalBar observes that page's `GET /api/quirky-lollipop/link-state?organization_uuid=…&include_candidates=false`, then refreshes the same query at most once every five minutes. The Wallet shows `monthly_credit_usd` as the **Claude Console** line, with the amount as the figure and, when `next_grant_at` is published and falls inside the current cycle, an `MO` meter of the elapsed share of the calendar month ending there. The visible label is `MO 87%`; the tooltip and spoken label explain that it is billing-month elapsed time. That is billing-cycle time, not API spend: the linked payload publishes no used or remaining figure. It never treats `granted_total_usd`, grant count or this allowance as a remaining balance, usage or quota fraction. An unlinked account, an ended programme, or a missing amount draws no line. A failed billing refresh keeps the last published monthly figure and marks it stale. A healthy cached reading is not marked stale merely because it is five minutes old. A valid response reporting no entitlement removes the line. Billing and quota reads are independent, so a failed quota request can still show a freshly read monthly entitlement. The billing refresh aborts its fetch after four seconds and releases its native caller after five seconds, even if WebKit stops responding. Disconnecting or reconnecting invalidates pending results, including a reconnect to the same organisation. Disconnect stops these reads; sign out inside the connection window to end the WebKit login. No browser cookies or tokens are exported or copied from your other browsers. This connection can be a different account from Claude Code or the proxy, so choose its organisation deliberately. With named Claude accounts, the credit is drawn only under the account whose OAuth account and organisation match the signed-in claude.ai account and the organisation in that billing query; otherwise it is drawn under none, and Settings says why. The endpoint and fields come from [Claude's billing client](https://assets-proxy.anthropic.com/claude-ai/v2/assets/v1/85a848491939469c3c08f28472869296d3011fe6def69eb0-BJZmUjmc.js); [Anthropic documents the monthly entitlement separately](https://support.claude.com/en/articles/17154008-monthly-api-credits-for-max-and-team-plans).
- **Claude quota querying**: FrugalBar reads Anthropic's OAuth usage endpoint by one of two paths, and neither sends a model request, so polling does not spend the quota it reports. FrugalBar tries the CLI Proxy management API first, whether you configured it or FrugalBar discovered it from `~/.t3/userdata`. When that path fails — a rejected credential, a 429, a connection error, or a malformed response — the Claude OAuth token FrugalBar reads directly (from its Keychain or, with CLI discovery on, from Claude Code) is tried before the row gives up. The two are independent credentials, so a proxy that is throttled, or holding a dead token, does not blank a row the direct token can still fill. The proxy's own failure is what the row shows only when the direct token cannot answer either, and a 429 that carried a `Retry-After` names the vendor's window in the note (`Vendor throttling — retry in N min`), which is also the window automatic polling waits out before re-asking; your own ⟳ is not held back by it. Anthropic actually serves a bare `Retry-After: 0`, which is no usable instruction, so a window-less throttle is held off for five minutes — the same cooldown Claude Code applies to this endpoint, capped at an hour — and a 403 from it is read as a throttle as well, because Anthropic uses 403 alongside 429 there while a credential it refuses comes back as 401. The direct token can belong to a different Anthropic account than the proxy's, so the row may describe a different quota pool. The source line under the row (`CLI Proxy (host)` or `Claude OAuth usage endpoint`) tells you which one you are looking at. A successful direct fallback keeps the proxy's throttle in memory, so automatic passes skip that proxy until its cooldown ends while continuing to read the direct token. A manual refresh can probe the proxy again. Concurrent manual requests share one fetch. A manual request during an automatic pass queues one user-initiated follow-up for providers that were skipped or failed; providers just read successfully are not asked again. A failed manual proxy probe preserves an earlier throttle. Each direct token also keeps its own cooldown, so an earlier proxy retry cannot re-ask a still-throttled direct token. Banked `cedar_ember` grants are split by their own grant id first: an id that names Fable draws under the Fable row even when the grant also clears a shared plan window. With no model id, what the grant clears decides (a plan window -> Claude Code, a Fable-only clear -> Fable); the label is the fallback when neither is present. Each ticket shows its expiry to the right; a grant missing `resets_left` draws no split.
- **Grok and Kiro tokens expire, and FrugalBar will not refresh them.** Both CLIs mint short-lived tokens (Grok's last about six hours) and refresh them on their own schedule. Writing a new token behind a CLI's back risks invalidating the session you are working in, so FrugalBar only ever reads. An expired token shows as "Credential rejected"; running `grok` or opening Kiro clears it.
- **Gemini needs a first-party OAuth client, which FrugalBar does not ship.** The Antigravity quota API is served by two Google Cloud Code hosts, and neither publishes Gemini's windows for every account: one may return only a "Claude and GPT models" group while the other returns both. So FrugalBar asks `daily-cloudcode-pa.googleapis.com` first and falls through to `cloudcode-pa.googleapis.com` — the same pair, in the same order, that `agy` walks — and takes the first project-scoped summary that carries a Gemini window. On each host it first resolves `cloudaicompanionProject` with `loadCodeAssist`, then sends that exact project with the quota request. A missing project or a failed scoped request never falls back to a populated project-less pool. A host that refuses the credential ends the walk, since the same token goes to both. Setting `FRUGALBAR_GEMINI_API_BASE` replaces that pair with a single ring of your choosing, which is then asked alone: FrugalBar does not substitute another Google quota pool for a configured endpoint that fails or reports no Gemini group, because a valid response from another ring can still describe a different allowance. The override must be an `https://*.googleapis.com` URL and is read once per process on the first refresh. If a refresh fails after a prior measured read, the UI may retain that last reading until a successful refresh. When CLI discovery is enabled, FrugalBar can also use an unexpired session from `antigravity-usage`; otherwise it reads the client configured in its own Keychain. The API is private and Google allowlists it to its own projects: a client you create cannot call it, `gcloud services enable` refuses the service even to a project Owner, and it is not listed among a project's available services at all. FrugalBar therefore asks you to supply a client that *is* allowlisted — in practice the pair the `antigravity-usage` CLI publishes in its `OAUTH_CONFIG`. Those values are deliberately not committed here: they are another product's credentials, and GitHub's push protection rejects them. Set them in Settings → Antigravity → Google sign-in, or via `FRUGALBAR_GEMINI_CLIENT_ID` and `FRUGALBAR_GEMINI_CLIENT_SECRET`; they are stored in the Keychain. Expect the consent screen to name whichever product owns the client, not FrugalBar. Without this, Gemini reports "Not configured" once no valid session remains.
- **The Gemini API key's billing-account credit is configured, not measured.** Settings → Antigravity → **Gemini API prepaid credit** records the figure from AI Studio's Billing tab: a prepay balance, the recurring Google Developer Program credit, and optionally the project's monthly spend cap (A$30, for example). The balance belongs to the key's Cloud Billing account and is shared by its projects. The popover draws only the spend cap, as each Google account's own **Gemini API · <account>** line in the Wallet, tagged CONFIGURED: an elapsed-month meter with its countdown, and the cap as the figure. The prepaid balance and monthly credit stay in Settings and are not drawn. The API credit's fill is elapsed calendar time, never spend, because Google does not expose spend for a Gemini API key and the prepaid balance is a different pool; the tooltip and VoiceOver label say so. FrugalBar never calls these figures a reading. The line enters no quota fraction, urgency, exhaustion ranking, advice, widget or balance history. Only Gemini snapshots carry it: the shared Claude/GPT pool and Argon are separate allowances and never inherit the AI Studio key's credit. See [docs/gemini-api-credit.md](docs/gemini-api-credit.md).

Polling bounds with the default policy, per process and unchanged credentials: the timer alone permits at most 30 OAuth usage attempts per hour per credential before backoff. Popover loads and sync callbacks all use `refresh()` and share its 30-second cache/floor, so any number of automatic triggers permits at most 120 attempts/hour. Interleaved manual and automatic passes can reach 240/hour because a person's refresh has a separate 30-second clock; manual requests alone are bounded at 120/hour. These bounds cover measured and transient-failure states, not rejected/missing credentials, which remain exempt so saving a credential takes effect immediately. A positive vendor cooldown blocks automatic requests until its deadline; without one, Claude's five-minute fallback allows at most 12 automatic probes/hour per throttled credential (10 with only the 120-second timer). A proxy success does not require the direct request. Backoff is in memory and resets on process restart or credential change. These are source-derived bounds and tested request scenarios, not a captured trace of a particular user's rate limits.

---

## Subscription cycles

If your service leaves out its billing dates, open its Settings page and enter your renewal date under **Renewal cycle**.

A recorded cycle adds a `CYCLE` bar showing how many days of the period you have paid for remain, with the pro-rata marker set from the real calendar month rather than a 30-day constant. It reports **no usage** — only elapsed time against the date you entered — and is labelled separately so a vendor's own window is never confused with one typed in by hand. A vendor-published window always wins: the cycle bar only ever fills a slot the vendor left empty. It also attaches to providers FrugalBar cannot read at all, which is the case a renewal countdown is most useful for.

Optionally record the cost per period and it appears alongside the countdown.

---

## Events & notifications

FrugalBar keeps a log of three things on the platforms you use, all of them things that already happened: **resets** (a vendor reset everyone's usage or granted a banked reset, your own window was restored early, or OpenAI granted your account a reset credit), **outages** (a major or critical incident on the vendor's official status page, and its recovery), and **new models** that became selectable on your own subscription. Forecasts, launch posts and catalog listings are never read.

Outages come from the official status pages for Claude, OpenAI (Codex) and GitHub Copilot, polled every 10 minutes. Vendor resets come from the community trackers claude-resets.com (Claude, Codex) and whenreset.dev (Grok), hourly, and are captioned as community-sourced. New models come from each subscription's own model list, read hourly with the credential its quota already uses. Everything can be switched off under **Preferences → History & Data → AI events**, and each kind has its own notification toggle under **Preferences → Notifications**. The popover footer counts events you have not seen yet and opens them, which clears the count; all of them are in **History → Events**, as timeline markers and in the inspector, and are kept for 365 days. Details: [docs/events.md](docs/events.md).

---

## Desktop widget

**Gear menu → Desktop Widget** (⌘D) opens a small panel with two layouts. **Story** (the default) tells one pool's story in sentences: what is left, how fast it is going against an even pace, when it would run out and when it resets. It follows the popover's top pick unless you choose another pool. **Tokens** is a stacked chart of raw token consumption across the providers FrugalBar can count (Claude Code, Codex, OpenCode), filtered by provider and range (24h / 7d / 30d). The Tokens view is what local tools recorded, cache included, and is never a quota; providers with no token counts are named, not drawn as zero. Codex request usage is kept at its observed time, not moved to a session's last turn; older session-level files say so. The provenance, token semantics and migration rules are in [docs/activity-accounting.md](docs/activity-accounting.md). Neither layout adds windows from different vendors into a combined quota. Pin it under your desktop icons or float it above windows in **Preferences → Display**. It is a panel FrugalBar owns, not a WidgetKit widget, because the app ships as a bare binary with no `.app` bundle. Details: [docs/desktop-widget.md](docs/desktop-widget.md).

---

## Security & Keychain Architecture

- **macOS Keychain Storage**: Keys are stored locally in the secure Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, never synced to iCloud or external clouds).
- **No In-URL Token Leaks**: API credentials are sent strictly in HTTP request headers, never query parameters.
- **Event sources**: the status pages (`status.claude.com`, `status.openai.com`, `www.githubstatus.com`) and reset trackers (`claude-resets.com`, `whenreset.dev`) are public and get no credential. Account model lists go to each vendor's own API with the credential that vendor's quota already uses, and nowhere else; the Codex list also reads the latest Codex CLI version from `registry.npmjs.org`, without a credential. Switch all of them off under **Preferences → History & Data → AI events**.
- **Local CLI Discovery (Opt-in)**: Auto-detecting credentials from local developer tools — `gh auth token`, CLI Proxy hubs (`~/.t3/userdata/settings.json`, `~/.t3/userdata/secrets`, `CLIPROXY_*` environment variables), `~/.local/share/opencode/auth.json` (OpenCode, Copilot, OpenRouter, DeepSeek), the `OPENROUTER_API_KEY` / `DEEPSEEK_API_KEY` environment variables, `~/.codex/auth.json`, the Claude Code login Keychain item, the Muse Code login Keychain item (`ai.meta.dev.credentials`), `~/.claude/.credentials.json`, `~/.config/github-copilot/hosts.json`, `~/.grok/auth.json`, `~/Library/Application Support/kiro-cli/data.sqlite3` (opened read-only), `~/.commandcode/auth.json` (and the `COMMAND_CODE_API_KEY` / `COMMANDCODE_API_KEY` environment variables), and `~/.cline/data/settings/providers.json` (under `$CLINE_DATA_DIR` when set; legacy `secrets.json`; and the `CLINE_API_KEY` / `CLINEPASS_API_KEY` environment variables) — is **disabled by default** and can be enabled under **Settings → Connections → Credential discovery**.

---

## Development & Testing

```bash
# Build with zero-warning tolerance
swift build -Xswiftc -warnings-as-errors

# Run full test suite (the real-clock deadline suite alone, the rest in parallel)
scripts/run-swift-tests.sh
```

Pull request CI builds on GitHub-hosted `macos-15` (Apple Silicon) with Xcode 16 and runs the core tests only. Run the full suite locally for UI changes; the release workflow runs it too.

---

## Requirements

- macOS 15.0+ (Sequoia)
- Swift 6.0+ (Xcode 16+)
- Apple Silicon
