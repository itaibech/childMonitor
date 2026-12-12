# Child Monitor — Design

Date: 2026-11-18 · Owner: Itai Bechor

## Intent

Itai wants to monitor his two children's Windows 11 laptops: which apps they use, which sites they visit, how long they're on, and anything suspicious. Later, block adult content, apps and sites, and enforce time limits. The end state is a Family Link / Microsoft Family Safety equivalent he controls.

**Why build it:** Microsoft Family Safety doesn't work well for him, and the children use multiple Windows accounts, which per-account tools miss. Monitoring must follow the *laptop*, whatever account is signed in.

## Goals

- One parent dashboard (web), Google login, only Itai can see anything.
- One machine-wide install per laptop that covers every Windows account on it, including accounts created later.
- Phase 1: per child, per day — screen time, time per app, sites visited, timeline. Adult sites blocked from day one.
- Built to grow into alerts, limits and blocking without a rewrite.

## Non-goals (for now)

- Screenshots, keystroke logging, reading chats/messages.
- macOS, phones, tablets.
- Multiple parents / sharing with other families.
- Real-time remote control (live view).

## Anti-goals (failure even if it "works")

- A standard-user child can stop, uninstall or bypass it with a click (killing a process, removing the extension, switching account).
- Data visible to anyone but Itai (public GitHub Pages + Supabase anon key means RLS must be airtight).
- Noticeable slowdown or battery drain on the laptops.
- Silent failure: an agent stops reporting and the dashboard still looks "fine".

## Constraints

- Children's laptops: Windows 11, Itai has admin; children must be **standard users** (no admin) on every account.
- Dashboard: hosted on GitHub Pages, like his other apps (Vite + React + TypeScript, plain CSS, Google login via Supabase).
- Backend: the shared Supabase project `hyeslwlewvvjiyizoduf` (`itaibechor` repo), one schema per app. Register with `scripts/add-app.sh childmonitor <pages-url>/** -- <sql files>`. That script grants table privileges to `anon`/`authenticated`, so **RLS on every table is mandatory**.
- Free tier: keep data small (aggregate where possible, retention limit).
- Admin check: same as personal site — `is_admin()` = email `itai.bechor@gmail.com` + Google provider.
- User's code rules: strict TypeScript, no `any`, functions < 40 lines, no `console.log` committed, tests run after changes.

## Approaches considered

| | Approach | Trade-off |
|---|---|---|
| **A (picked)** | **C# (.NET) Windows service + per-session helper + policy-installed browser extension** | Native Windows APIs, tamper-resistant service, same service later enforces blocking. Cost: a second language (C#) and an installer. |
| B | PowerShell scripts + scheduled tasks | Fastest to start, but trivially visible/killable and a dead end for blocking. |
| C | Node/Electron agent in TypeScript | One language, but heavy runtime, native add-ons for Win32 APIs, awkward as a service. |

Itai picked **A** because it's the only one that grows into a Family Safety replacement.

## Architecture

```
 Child laptop (Windows 11)                         Supabase (schema childmonitor)        Parent
 ┌──────────────────────────────────────┐         ┌──────────────────────────┐   ┌──────────────┐
 │ ChildMonitor Service (LocalSystem)   │  HTTPS  │ rpc ingest(token, batch) │   │ Dashboard    │
 │  - spawns helper in each session     ├────────►│ tables + RLS             │◄──┤ GitHub Pages │
 │  - local queue (SQLite) + uploader   │         │ is_admin() read-only     │   │ Google login │
 │  - heartbeat, self-restart helpers   │         └──────────────────────────┘   └──────────────┘
 │ ChildMonitor Helper (per session,    │
 │   runs as the signed-in user)        │
 │  - foreground app + window title     │
 │  - idle / lock / logon / logoff      │
 │ Browser extension (Chrome + Edge,    │
 │   force-installed via HKLM policy)   │
 │  - visited URLs → helper (native     │
 │     messaging) → service queue       │
 │ DNS: Cloudflare Families 1.1.1.3     │
 │ Policy: SafeSearch, no InPrivate/    │
 │   Incognito, no other browsers (P3)  │
 └──────────────────────────────────────┘
```

### Repo layout (`itaibech/childMonitor`, one repo)

```
web/        Vite + React + TS dashboard → GitHub Pages (Actions)
agent/      .NET 8 solution: Service, Helper, shared lib, tests
extension/  Manifest V3 extension (Chrome + Edge, same code)
supabase/   SQL for the childmonitor schema (applied via add-app.sh)
installer/  install.ps1 (and later an MSI)
docs/
```

### Agent (C#, .NET 8, self-contained single-file exe)

- **Service** (`ChildMonitorSvc`, LocalSystem, auto-start, recovery = restart):
  - On start and on every session logon (`OnSessionChange`), launches the Helper into that user session (`WTSQueryUserToken` + `CreateProcessAsUser`). Restarts it if it dies.
  - Receives events from Helpers over a named pipe; writes them to a local SQLite queue under `C:\ProgramData\ChildMonitor` (ACL: SYSTEM + Administrators only).
  - Uploader: every 60 s posts unsent events in batches to `rpc ingest`; retries with backoff; survives offline days.
  - Heartbeat every 5 min (also proves the service is alive).
  - Service ACL set so standard users cannot stop it.
- **Helper** (runs as the user, no window):
  - Polls every 5 s: foreground window → process name, exe path, window title. Emits an event only on change, with start/end times (so data = sessions, not samples).
  - Idle detection via `GetLastInputInfo` (idle > 2 min = not counted as active time).
  - Lock/unlock, logon/logoff.
  - Native messaging host for the extension (receives URL visits, forwards to service).
- **Identity:** each laptop has a device token (see Pairing). Every event carries Windows username + SID, so multiple accounts are visible but all count toward the laptop's child.

### Browser extension (Manifest V3)

- Listens to completed top-frame navigations (`webNavigation.onCompleted`) and tab focus; records URL, title, start/end time of active tab.
- Sends to the Helper via native messaging. No direct network calls.
- Force-installed into Chrome and Edge through HKLM policy (`ExtensionInstallForcelist`), so it applies to every account and can't be removed. Self-hosted update URL (in this repo / GitHub Pages) — to verify during build: Chrome's restrictions on off-store force-install for non-domain-joined machines; fallback is publishing as an unlisted Web Store / Edge Add-ons item.
- Same policy step disables Incognito/InPrivate (`IncognitoModeAvailability=1`, `InPrivateModeAvailability=1`) and forces SafeSearch.

### Adult content (phase 1, no code)

`install.ps1` sets the network adapters' DNS to Cloudflare Families (`1.1.1.3`, `1.0.0.3`), disables DNS-over-HTTPS overrides in browsers via policy, forces SafeSearch/YouTube Restricted. Tamper detection of DNS changes comes in phase 4.

### Backend (Supabase, schema `childmonitor`)

Tables (all with RLS: `select` only for `is_admin()`; no direct inserts from `anon`):

- `children` (id, name, color)
- `devices` (id, child_id, name, token_hash, created_at, last_seen_at, agent_version)
- `device_users` (device_id, sid, win_user, is_admin, supervised, first_seen_at) — every Windows account the agent finds on the laptop
- `app_sessions` (id, device_id, win_user, process, exe_path, title, started_at, ended_at)
- `web_sessions` (id, device_id, win_user, browser, url, domain, title, started_at, ended_at)
- `device_events` (id, device_id, win_user, kind [logon|logoff|lock|unlock|idle|active|heartbeat|agent_start|shutdown|suspend|resume|browser_blocked], detail jsonb, at)

Ingest: `rpc ingest(token text, batch jsonb)` — `security definer`, callable by `anon`, looks up the device by `sha256(token)`, rejects unknown/revoked tokens, inserts rows, updates `last_seen_at`. Devices never get read access.

Pairing: in the dashboard, "Add laptop" → pick child, name it → creates the device and shows a one-time token. Itai runs `install.ps1 -Token <token>` as admin on the laptop. Revoking = delete/reset token in dashboard.

Retention: raw sessions kept 90 days (scheduled `pg_cron` delete if available on the project; otherwise delete on ingest). Window titles can be long — truncate to 300 chars.

### Dashboard (web)

- Google login; non-admin sees "no access".
- **Home:** one card per child — today's screen time, top 3 apps, top 3 sites, "last seen" (red if a laptop hasn't reported in > 30 min while it should be on, i.e. no heartbeat).
- **Child page:** date picker; screen time by hour (bar chart); time per app; time per domain; timeline list (app/site sessions in order); filter by Windows account.
- **Settings:** children, devices (add/pair/revoke), and per laptop the list of Windows accounts with a **Supervised** on/off switch each (admin accounts marked "admin").
- Times shown in Asia/Jerusalem.

## Phases

1. **Monitoring** — everything above.
2. **Alerts** — rules evaluated on ingest: blocked-domain attempts (via DNS block page / extension), first-seen apps, use after bedtime, keyword match in URL/title (keyword list editable in dashboard). Alerts list in dashboard.
3. **Limits** — dashboard-set daily limit and bedtime per child; app/site blocklist. Agent pulls policy (`rpc get_policy(token)`), Helper warns at 5 min left, service locks the session at limit; extension blocks listed sites; service kills blocked processes. Parent can grant extra time from dashboard.
4. **Hardening & notifications** — detect agent stop / DNS change / extension missing / clock tampering; email or push notifications to Itai; MSI installer and auto-update.

## Decided

- Approach A (C#). Machine-wide, laptop → child mapping. Shared Supabase project. GitHub Pages + Google login. One monorepo.

## Itai's answers (review round)

- **Windows edition: mixed / unknown → design for Home.** No AppLocker/WDAC dependency; app control is done by the service.
- **Extension distribution:** laptops are unmanaged, so Chrome/Edge won't force-install off-store extensions. Publish as **unlisted** items on Chrome Web Store and Edge Add-ons (in phase 1), force-install by store ID via HKLM policy.
- **Other browsers: kill in phase 1.** Service watches process starts (WMI `Win32_ProcessStartTrace`) and kills any known browser that isn't Chrome/Edge (by exe name + file description: firefox, brave, opera, vivaldi, tor, etc.), logs a `browser_blocked` event shown in the dashboard. List is editable later (phase 3 blocklist).
- **Testing:** a spare Windows PC is available — build and test there first, then install on the kids' laptops.

- **Per-account supervision (Itai, 2026-11-18):** the super admin (Itai, the dashboard's Google admin) turns supervision on/off per Windows account per laptop, **including admin accounts**. The agent reports every local account (SID, name, is-admin) to `device_users`. Default for a newly found account: supervised if standard, not supervised if admin; Itai can flip either. Unsupervised accounts get no Helper and no browser killing. The supervised list comes back in each `ingest` response and is cached on disk, so it applies offline. Machine-wide protections (family DNS, browser policies, force-installed extension) stay on for every account — they can't be scoped per user cheaply. Note: a child who is a Windows admin can stop the service; supervising an admin account monitors it but can't make it tamper-proof.

## Builder's calls (from review, Itai can override)

- **"Last seen" rule:** service also reports `shutdown`, `suspend`, `resume` in `device_events`. Dashboard turns red only when there's no heartbeat for 30 min *and* the last event wasn't a clean shutdown/suspend.
- **No code-signing certificate** in phase 1; `install.ps1` adds a Defender exclusion for `C:\Program Files\ChildMonitor`. Revisit with the MSI in phase 4.

## Left to the builder

- Exact .NET packaging (single-file vs. folder), SQLite library, chart library for the dashboard (prefer none / small).
- Batch size, polling intervals (defaults above are starting points).
- How to test the Windows parts without a Windows machine in CI (unit-test pure logic on any OS; Win32 integration tested on the laptops).

## Change (Itai, 2026-11-18): service instead of browser extension

The extension is dropped (no store publishing, no extension IDs). Sites come from the service:

- The Helper already reports the foreground window title. When it is Chrome or Edge, the service matches that title to the newest visit in that account's browser history (`<profile>\AppData\Local\{Google\Chrome|Microsoft\Edge}\User Data\<any profile>\History`, read-only with SQLite `immutable=1`) whose page title is the longest prefix of the window title. That gives the URL; start/end are the app session's, so time per site is foreground time.
- Unmatched titles (history not saved yet) are retried for 3 minutes, then dropped. Pages with an empty or generic title may match the wrong visit or none.
- Policy `AllowDeletingBrowserHistory=0` (Chrome + Edge) keeps history; Incognito/InPrivate/Guest stay off.
- Phase 3 site blocking uses the browsers' `URLBlocklist` policy instead of the extension.

## Change (Itai, 2026-11-18): offline time

Per child, the internet goes off at night while that child is the one at the screen (approach A: other accounts on
the laptop aren't affected). Chosen over turning off the whole laptop (B) or locking the account at bedtime (C).

- Schedule on `children.offline` (jsonb): `enabled`, `weekday` and `weekend` nights as `{from, to}` in HH:MM, laptop local
  time. A night belongs to the day it starts on; nights starting Friday or Saturday are weekend nights. `from == to` means none.
- `ingest` returns the child's schedule; the service keeps it in `C:\ProgramData\ChildMonitor\offline.json` so it
  still applies without a connection.
- Every 30 s and on every session change, the service checks the active console session: supervised child + inside
  the schedule → Windows Firewall default outbound policy = block, else allow. install.ps1 adds outbound allow rules
  (group "Child Monitor") for the service and DNS, so the laptop keeps reporting. Switches are recorded as
  `offline_on` / `offline_off` events.
- Known limits: apps with their own outbound allow rules still connect; a third-party firewall replaces Windows
  Firewall and makes this ineffective; if the service dies mid-night the internet stays off until it restarts
  (automatic restart, and the first check after start always resets the policy).

## Change (Itai, 2026-11-20): app time limits

Daily time limits per child on an app (e.g. RobloxPlayerBeta.exe 2h) or a category (e.g. Games 2h for all games
together); whichever runs out first blocks (approach C, chosen over app-only A and category-only B). The parent can
extend a limit for today from the dashboard.

- **Data:** `childmonitor.time_limits(id, child_id, kind app|category, target, minutes, extra_minutes, extra_on date)`.
  `extra_*` is today's extension, so it lapses at midnight by itself. `ingest` returns the child's limits, each with
  the exe names it covers: an app limit covers its exe; a category limit covers every app entry in that category
  (built-in and manual).
- **Counting (laptop):** the service already receives every foreground app row from the Helper (refreshed every
  60 s). It adds up today's foreground time per exe for the supervised child, laptop local day, kept in
  `C:\ProgramData\ChildMonitor\usage-today.json` so a restart doesn't reset it. Works offline with the last limits
  received (`limits.json`).
- **Blocking:** checked every 30 s. 5 minutes before a limit, a Windows message tells the child ("Roblox: 5 minutes
  left today"). At the limit the app is closed, and closed again whenever it starts that day (same mechanism as the
  browser blocker), with a message "Games time is over for today". Recorded as `limit_warning` / `limit_blocked`
  events on the child's timeline.
- **Extending:** +15 / +30 / +60 min buttons on the child's page (and an undo). The service asks the server for
  settings every 60 s (an empty upload), so an extension or a new limit lands within about a minute.
- **Dashboard:** Settings → per child "Time limits": add (app from the child's recent apps or typed, or a category),
  change minutes, remove. Child's Today page: each limit with used / allowed bar, "Blocked" when reached, and the
  extend buttons.
- **Non-goals now:** websites aren't blocked (a category limit counts and blocks apps only; time on YouTube in a
  browser isn't counted against Video). Per-weekday limits, a total screen-time limit, and the child asking for more
  time from the laptop are later.
- **Known limits:** time counts in ~1 minute steps, so a block can land up to a minute late; a renamed exe escapes
  an app limit; needs the service update (1.2.0) on each laptop.

## Change (Itai, 2026-12-11): public product, separate homes

Child Monitor goes live for anyone: a stranger signs in, creates a home, adds children and installs the Windows
client. Each home must be fully separate. This is project 1 of 5 (then activity log, release security, polish, then
Mac and Linux clients, each its own design).

- **Backend:** stays in the shared Supabase project (Itai's choice, over a dedicated project). Checked the other
  apps' SQL in their repos: no sign-up trigger, rental matches members by Google email, the personal site only
  allows public reads. Not checked against production. imposter's tables are already open to anon; separate issue.
- **Sign-in:** Google only (Itai, 2026-12-11). The hidden email-and-password form on the sign-in page is removed.
- **Homes:** `childmonitor.homes(id, name, created_by, created_at)` and `childmonitor.home_members(home_id,
  user_id, role owner|parent, joined_at)`. One home per account for now (unique `user_id`). A signed-in account
  with no home sees "Create your home"; the creator is `owner`.
- **Invites:** the owner makes an invite link (random token, stored hashed, single use, expires in 7 days); the
  other parent signs in with Google and joins as `parent`. Owner can remove a parent, revoke an invite, and delete
  the home. Deleting the home deletes everything in it (children, laptops, activity, limits, categories).
- **Separation rule:** every table gets `home_id` (children, categories, site_categories, diagnostics directly;
  devices, sessions, events, device_users and time_limits through their child or device, with `home_id` stored
  too so RLS is one indexed check). RLS on every table is `home_id = childmonitor.my_home()`, where `my_home()` is
  a security definer lookup of the caller's membership. Every security definer function checks the caller's home
  (create_device, reset_device_token, extend_limit, uncategorized). Laptops still reach data only through `ingest`
  with their token; the token resolves to one device, so one home.
- **Categories:** per home. `categories` key becomes `(home_id, name)`, `site_categories` key `(home_id, kind,
  pattern)`. A new home gets a copy of the default categories and the built-in site/app list. Later improvements
  to the built-in list don't reach existing homes (accepted for now).
- **Your own home:** the existing data becomes the first home, owned by itai.bechor@gmail.com. `public.is_admin()`
  stops granting access to Child Monitor data through the tables.
- **Windows client zip:** one zip for everyone. Only the operator (`public.is_admin()`) can upload; any member of a
  home can download it (signed URL). The client doesn't change.
- **Diagnostics:** per home; uploaded and read only by that home's members.
- **Sign-up switch:** `childmonitor.meta` key `signups_open`, false by default. While false, only accounts with a
  pending invite or an existing home get in; others see "Not open yet". The operator flips it at launch, after
  projects 2 and 3 (terms and privacy pages are in project 3).
- **Proof:** pgTAP tests with two homes: for each table and each function, a member of home B can't read,
  change, or delete home A's rows, and can't create a device or limit on A's child. Plus invite expiry, reuse and
  revoke, one home per account, delete home cascade, and the existing-data migration.
- **Non-goals now:** more than one home per account, roles beyond owner/parent, the operator viewing a home for
  support, billing.
- **Builder's calls (from the builder check, Itai can override):**
  - *Category keys:* composite foreign keys `(home_id, category)` from `site_categories` and `time_limits`;
    `limits_for` and `uncategorized` filter by home.
  - *No mismatched homes:* composite foreign keys `(child_id, home_id)` and `(device_id, home_id)`. `home_id`
    defaults to `my_home()` and is never taken from the client, so a row can't point at another home's child.
  - *Membership changes only through server functions* (`create_home`, `make_invite`, `redeem_invite`,
    `revoke_invite`, `remove_parent`, `delete_home`, `list_members`), each granted to `authenticated` only. The
    invite claim is one atomic update.
  - *Invites:* the link is the credential, not tied to an email. Up to 4 parents per home. The token is kept in
    the browser across the Google redirect. Someone who already has a home gets "You're already in a home".
  - *Sign-up switch:* new `childmonitor.settings(key, value jsonb)` table. `create_home` enforces it; a valid
    invite bypasses it.
  - *Owner:* can't leave without deleting the home. Deleting the owner's account deletes the home. Ownership
    transfer is later.
  - *Migration:* the SQL stays re-runnable. The existing rows move to the first home in one transaction. The
    default categories and the built-in list move into template tables that `create_home` copies.
  - *Time zone:* `homes.timezone`, taken from the browser when the home is created (Itai's: Asia/Jerusalem).
    It replaces the hard-coded zone in `extend_limit` and `limits_for`.
  - *Abuse caps per home:* 10 children, 20 laptops, 200 categories, 2,000 site/app entries, 20 diagnostics,
    and 500 rows per upload batch.
  - *Member list:* shows each parent's Google name and email, visible only to that home's members.
  - *Laptops of a deleted home:* get "invalid token", and the client already stops uploading on that.
- **Super admin (Itai, 2026-12-11):** Itai (`public.is_admin()`) can see every home and, from project 2, the
  activity logs, but not what children do. A read-only "All homes" page shows, per home: name, created date,
  time zone, parents (name, email, role), number of children and laptops, each laptop's name, service version and
  last seen, open invites count, and the sign-up switch (which he can flip there). It never shows children's names,
  photos, apps, sites, events, time limits, categories or diagnostics text. It is read-only: no acting as a parent,
  no changes inside a home. Served by one security definer function `admin_overview()` that checks `is_admin()`;
  no table policy grants him anything. Project 2's log viewer follows the same rule (account and laptop events,
  not children's activity).

## Change (Itai, 2026-12-11): activity log

Itai said "just dive in", so these are the builder's calls.

- **What it is:** a record of who changed what in a home, plus laptop milestones, so a parent (or Itai, running the product) can answer "who changed this limit?", "when did this laptop last update?", "who joined our home?". It never records what children do; that stays in the Child day pages.
- **Events:** home created/deleted; parent joined/removed; invite made/revoked; child added/renamed/removed; offline schedule changed; laptop added/renamed/removed/token reset/first connected/client updated; limit added/changed/extended/removed; category added/renamed/removed; site or app put in a category or taken out; diagnostics sent; sign-ups opened/closed (operator).
- **Written by the database**, in triggers and RPCs, so no client can skip or fake an entry. Parents can only read; nobody can edit or delete entries. The actor is the signed-in account, kept at write time so it survives the account going away: its email identifies it (the profile name is shown too, but its owner can edit it). Laptop events have no actor, and parents can't set a laptop's connection, version or token themselves, so those entries can't be faked.
- **Who sees it:** each home sees its own log on a new Activity page, newest first, grouped by day in the home's time zone, 50 at a time. Itai (super admin) sees a feed across homes on All homes with home, time, actor and what kind of change, but never the subject (child, laptop, app or site names) or details. The one exception is the name of a deleted home.
- **Size:** kept 180 days, and at most 20000 entries per home, trimmed hourly with the other retention. One change to many sites or apps is a single entry. Setting up a new home's default categories is not logged.
- **Non-goals:** sign-in history (Supabase Auth keeps that), failed laptop uploads (release-security project), alerts or email.

## Change (Itai, 2026-12-12): release security

Itai's constraints: keep costs at zero, with the strongest security that allows. Approved: build the client in
GitHub Actions with a build attestation and a SHA-256, add an MIT license, and apply to SignPath Foundation for free
code signing later. The rest are builder's calls.

- **Laptop uploads are rate limited:** at most 120 `ingest` calls per laptop per 10 minutes (a normal laptop makes
  about 14: one upload every 5 minutes, one settings check a minute). Over the limit the database answers HTTP 429
  (`sqlstate PT429`). Every client since 1.0 treats 429 as "stop and keep the rows queued", so nothing is lost and no
  client update is needed. The client's version string is cut to 32 characters. The 500-row check runs before the
  count; a call that fails later (a bad row) is rolled back and not counted, which the row cap keeps cheap.
- **Bad tokens are not counted:** the token is 256 random bits and the lookup is one unique-index read, so guessing
  is hopeless and cheap to refuse. Counting failures would need the refusal to not raise, which old clients rely on.
- **Website:** a content security policy in the built page (not in dev): scripts and styles only from the site
  itself, connections only to the site and Supabase, images also from `data:` (child photos), no
  frames, no plugins, forms only to the site. `referrer` is `strict-origin-when-cross-origin`. GitHub Pages can't
  send headers, so `frame-ancestors` (clickjacking) is not covered; accepted, the app has no one-click actions that
  matter to an attacker in a frame.
- **Terms and privacy:** two plain-language pages (`#/terms`, `#/privacy`), readable signed out and linked from
  the sign-in page and the page footer. They say what is collected, who sees it, how long it is kept, that the
  parent must own or manage the laptop and tell the child, and how to delete everything. They also say plainly that
  the operator, as database administrator, could technically read any data, and what survives deleting a home (the
  `home_deleted` note for 180 days, the parent's sign-in record, hosting request logs). Not legal advice.
- **Repo:** MIT license, SECURITY.md (report privately through GitHub), Dependabot for npm, NuGet and GitHub Actions,
  CodeQL for TypeScript and C#, `npm audit` (high and above, production dependencies) in the deploy build, and
  every GitHub Action pinned to a commit.
- **Releases:** pushing a tag `v1.2.3` (matching `version.json`, on a commit in `main`) builds the zip on GitHub with
  `package.sh` in a read-only job, then a second job attests it (`actions/attest-build-provenance`) and publishes a
  GitHub Release with the zip and its SHA-256. Itai uploads
  that zip on the Download page as before; the page links to the release for the version it shows so anyone can
  compare the checksum.
- **Itai's checklist (security settings stay his):** GitHub secret scanning and push protection, private vulnerability
  reporting, branch protection on `main` requiring the build; Supabase auth rate limits and redirect URL allowlist;
  two-step sign-in on his Google, GitHub and Supabase accounts; apply to SignPath Foundation.
- **Known risk, not solved:** Supabase's free plan has no restorable backups. A nightly dump to GitHub was rejected
  because it would copy children's activity to a second place.
