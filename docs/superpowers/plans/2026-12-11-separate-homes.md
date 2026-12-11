# Separate Homes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Anyone can sign in with Google, create a home or join one by invite, and see only their own home's children, laptops, activity, categories, limits and diagnostics.

**Architecture:** Every `childmonitor` table gets a `home_id`. RLS on every table is `home_id = (select childmonitor.my_home())`. Composite foreign keys stop a row pointing at another home's parent row. Membership changes only through security definer functions. The existing single-admin data becomes the first home. Laptops are unchanged: `ingest` resolves token → device → home.

**Tech Stack:** Postgres/Supabase (one idempotent file `supabase/childmonitor.sql`, pgTAP in `supabase/tests/childmonitor.test.sql`), Vite + React + TS (`web/src`), vitest.

**Spec:** `docs/superpowers/specs/2026-11-18-child-monitor-design.md`, section "Change (Itai, 2026-12-11): public product, separate homes" and its builder's calls.

## Global Constraints

- `supabase/childmonitor.sql` must stay safe to re-run on production (which holds today's single-home data) and on an empty local DB.
- Apply locally: `docker exec -i supabase_db_childMonitor psql -U postgres -q -v ON_ERROR_STOP=1 < supabase/childmonitor.sql`; test: `npx supabase test db` (from repo root). Local `public.is_admin()` is the stub in `supabase/local/stub_is_admin.sql` (`test.admin` = 'on').
- In tests, act as a user with `set local role authenticated; select set_config('request.jwt.claims', '{"sub":"<uuid>","email":"x@y","app_metadata":{"provider":"google"}}', true);` and insert matching `auth.users` rows first.
- Every new function: `security definer set search_path = ''` (or invoker where stated), `revoke all ... from public, anon`, grant to `authenticated` only. `ingest` stays the only anon entry point.
- `public.is_admin()` grants nothing in `childmonitor` tables any more; it only gates uploading the client zip and the two `admin_*` functions (Task 6).
- Caps per home: 10 children, 20 devices, 200 categories, 2,000 site_categories rows, 20 diagnostics; 4 members; 500 rows per ingest batch (sum of app_sessions + web_sessions + events + users).
- Invite: 32 random bytes hex, stored as sha256 hex, single use, expires 7 days after creation.
- First home: name 'Bechor home', owner = the `auth.users` row with email `itai.bechor@gmail.com`, timezone `Asia/Jerusalem`. If that user doesn't exist (local DB), skip creating it and leave old rows untouched only if there are none; with rows and no owner, raise.
- Web: strict TS, no `any`, functions < 40 lines, no console.log. Run `npm test` in `web/` after each web change.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. Re-running the SQL file on production after migration must not duplicate the first home, re-copy categories, or fail on already-renamed keys.
2. A parent in home B passing home A's ids to any RPC (`create_device`, `reset_device_token`, `extend_limit`, `remove_parent`, `revoke_invite`) gets 'forbidden' or zero rows, never a change.
3. A laptop running service 1.2.0 keeps uploading through the migration with no reinstall (ingest payload unchanged).
4. An invite link opened while signed out survives the Google redirect and is redeemed once; a second click by another account fails.
5. A home's own time zone decides "today" for extra time and limits.

---

### Task 1: Homes, members, invites, settings and `my_home()`

**Files:**
- Modify: `supabase/childmonitor.sql` (new block right after the schema/grant lines at the top, before `children`)
- Test: `supabase/tests/childmonitor.test.sql`

**Interfaces:**
- Produces tables `childmonitor.homes(id uuid pk, name text 1–60, timezone text not null, created_by uuid references auth.users on delete cascade, created_at)`, `childmonitor.home_members(home_id → homes on delete cascade, user_id uuid unique references auth.users on delete cascade, role text check in ('owner','parent'), joined_at, pk(home_id,user_id))`, `childmonitor.invites(id uuid pk, home_id → homes cascade, token_hash text unique, created_by uuid, expires_at, used_at, used_by)`, `childmonitor.settings(key text pk, value jsonb)` seeded `('signups_open','false')` on conflict do nothing.
- Produces `childmonitor.my_home() returns uuid` (security definer, stable): `select home_id from home_members where user_id = auth.uid()`.
- Produces RPCs (all security definer):
  - `create_home(home_name text, tz text) returns uuid` — refuses if caller already has a home ('already in a home'), if `signups_open` is false ('signups closed'), if `tz` not in `pg_timezone_names` ('bad timezone'). Inserts home + owner membership, then copies templates (Task 2 adds the copy call).
  - `make_invite() returns text` — owner or parent of a home; refuses when members + open invites ≥ 4 ('home is full'); returns the raw token.
  - `redeem_invite(token text) returns uuid` — one statement `update invites set used_at = now(), used_by = auth.uid() where token_hash = sha256(token) and used_at is null and expires_at > now() returning home_id`; refuses if caller already has a home ('already in a home') or nothing claimed ('invalid invite'); bypasses `signups_open`; inserts membership as 'parent'.
  - `revoke_invite(invite uuid) returns void`, `remove_parent(member uuid) returns void` — owner of that home only; `remove_parent` refuses the owner.
  - `delete_home() returns void` — owner only; deletes the caller's home (cascade does the rest).
  - `list_members() returns table(user_id uuid, role text, name text, email text, joined_at timestamptz)` — caller's home only, name from `raw_user_meta_data->>'full_name'`.
  - `my_home_info() returns table(id uuid, name text, timezone text, role text)` — for the dashboard.
- RLS on homes/home_members/invites/settings: enabled, no table grants to anon/authenticated (functions only). `select` on `invites` for the caller's home through `list_invites() returns table(id, expires_at)`.

- [ ] **Step 1: Write failing tests** (append, raise `plan(n)` accordingly): create users A (owner), B, C in `auth.users`; with signups closed A's `create_home` throws 'signups closed'; set `settings.signups_open = true` as postgres; A creates home (returns uuid), second `create_home` throws 'already in a home'; A `make_invite` → token; B `redeem_invite(token)` returns A's home; C `redeem_invite(same token)` throws 'invalid invite'; expired invite (update expires_at as postgres) throws 'invalid invite'; B can't `remove_parent(A)`; A `remove_parent(B)` succeeds and B's `my_home()` is null; 5th member attempt throws 'home is full'; `create_home(..., 'Not/AZone')` throws 'bad timezone'; anon can't execute `create_home` (42501); authenticated can't `select` from `childmonitor.homes` (42501).
- [ ] **Step 2: Run** `npx supabase test db` — expect the new tests to fail (functions missing).
- [ ] **Step 3: Implement** the tables, `my_home()`, RPCs and grants listed above.
- [ ] **Step 4: Apply and run** the apply command, then `npx supabase test db` — all pass.
- [ ] **Step 5: Commit** `git commit -m "DB: homes, members, invites, sign-up switch"`.

### Task 2: `home_id` on every table, migration, RLS by home

**Files:**
- Modify: `supabase/childmonitor.sql`
- Test: `supabase/tests/childmonitor.test.sql`

**Interfaces:**
- Consumes: Task 1 tables and `my_home()`.
- Produces: `home_id uuid not null references homes on delete cascade default childmonitor.my_home()` on children, devices, app_sessions, web_sessions, device_events, device_users, categories, site_categories, time_limits, diagnostics.
  - Keys: `children unique(id, home_id)`, `devices unique(id, home_id)`, `devices (child_id, home_id) → children(id, home_id) on delete cascade`, sessions/events/device_users `(device_id, home_id) → devices(id, home_id) on delete cascade`, `time_limits (child_id, home_id) → children(id, home_id)`.
  - Categories: pk `(home_id, name)`; `site_categories` pk `(home_id, kind, pattern)` and fk `(home_id, category) → categories(home_id, name) on update cascade on delete cascade`; `time_limits (home_id, category) → categories(home_id, name) on update cascade on delete cascade`; `time_limits` uniques become `(child_id, app)` and `(child_id, category)` unchanged.
  - Templates: `childmonitor.template_categories(name pk, color, position)` and `childmonitor.template_site_categories(kind, pattern, category, pk(kind,pattern))` hold today's seed lists (move the two `insert ... values` blocks there). `childmonitor.copy_templates(home uuid)` (definer, not granted) inserts both into a home; `create_home` calls it.
- Migration (one `do $$ ... $$` block, guarded by "column `home_id` missing on children"): create the first home (Global Constraints), add nullable `home_id` columns, backfill every table with that home, set not null + default, drop old pk/fks on categories/site_categories/time_limits.category, add the new ones. On re-run the guard skips it; all later DDL uses `if not exists` / `drop ... if exists`.
- RLS: drop every `*_admin` / `*_select` / `*_update` policy that uses `public.is_admin()` and create `<table>_home` policies `using (home_id = (select childmonitor.my_home())) with check (home_id = (select childmonitor.my_home()))` with the same grants as today (sessions/events stay select-only; device_users select+update).
- Index `home_id` on children, devices, categories, site_categories, time_limits, diagnostics.

- [ ] **Step 1: Rewrite the test setup** to create two homes (A with Noa, B with Dan) through `create_home` as users A and B instead of `test.admin`; keep every existing assertion but run it as user A. Add: B sees 0 rows in each of the 10 tables while A's rows exist; B's `insert into time_limits(child_id, ...)` with A's child fails (23503); B's `update children set name='x' where id = <A child>` changes 0 rows; B's `delete from categories` leaves A's categories; a new home has 11 categories and the built-in list copied; renaming A's 'Games' doesn't touch B's 'Games'.
- [ ] **Step 2: Run** `npx supabase test db` — expect failures.
- [ ] **Step 3: Implement** columns, migration block, keys, templates, `copy_templates`, policies.
- [ ] **Step 4: Run migration test on a copy of the old shape:** `git stash` is not needed — reset local DB (`npx supabase db reset`), apply the file from `git show HEAD~2:supabase/childmonitor.sql` (pre-homes), insert one child/device/category row and an `auth.users` row for itai.bechor@gmail.com, then apply the new file twice. Expect: one home, all rows carry it, second apply is silent.
- [ ] **Step 5: Apply and run** `npx supabase test db` — all pass.
- [ ] **Step 6: Commit** `git commit -m "DB: every table belongs to a home; existing data becomes the first home"`.

### Task 3: Functions, caps, storage and time zone

**Files:**
- Modify: `supabase/childmonitor.sql`
- Test: `supabase/tests/childmonitor.test.sql`

**Interfaces:**
- `create_device(child, device_name)`: replaces `is_admin()` with "child belongs to `my_home()`" else 'forbidden'; inserts with that home.
- `reset_device_token(device)`: same check on the device's home.
- `ingest(token, batch)`: resolves `dev` and `home`; refuses batches over 500 rows ('batch too large'); `ingest_sessions` and the device_users insert write `home_id = home`.
- `limits_for(dev)`: join `site_categories` on `s.home_id = l.home_id`; "today" uses `homes.timezone`.
- `extend_limit`: stays invoker; "today" uses the limit's home timezone.
- `uncategorized`: stays invoker (RLS covers it); the `site_categories` subqueries also filter `s.home_id = w.home_id` / `a.home_id`.
- Caps: one `childmonitor.enforce_cap()` trigger function (definer) with `TG_ARGV[0]` = max, `before insert` on children (10), devices (20), categories (200), site_categories (2000), diagnostics (20); raises 'limit reached: <table>'. `home_members` cap is in the RPCs.
- Storage: replace `childmonitor_client_admin` with `childmonitor_client_upload` (insert/update/delete, `public.is_admin()`) and `childmonitor_client_read` (select, `bucket_id = 'childmonitor-client' and name = 'ChildMonitor.zip' and childmonitor.my_home() is not null`).

- [ ] **Step 1: Write failing tests:** B `create_device(<A child>)` throws 'forbidden'; B `reset_device_token(<A device>)` throws 'forbidden'; A's category limit covers only A's apps even when B has the same category name with other apps (`limits_for` via ingest response); `extend_limit` in a home with timezone 'Pacific/Kiritimati' sets `extra_on` to that zone's date; an ingest batch of 501 events throws 'batch too large'; 11th child throws 'limit reached: children'; B's `uncategorized` lists nothing from A.
- [ ] **Step 2: Run** — expect failures.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Apply and run** `npx supabase test db` — all pass.
- [ ] **Step 5: Commit** `git commit -m "DB: home-aware functions, per-home caps, client download for any home, home time zone"`.

### Task 4: Dashboard data layer for homes

**Files:**
- Modify: `web/src/data.ts`, `web/src/types.ts`
- Test: `web/src/data.test.ts`

**Interfaces:**
- Produces in `data.ts`: `fetchMyHome(): Promise<Home | null>` (rpc `my_home_info`, first row or null), `createHome(name: string, timezone: string): Promise<string>`, `makeInvite(): Promise<string>`, `redeemInvite(token: string): Promise<string>`, `revokeInvite(id: string)`, `listInvites(): Promise<Invite[]>`, `listMembers(): Promise<Member[]>`, `removeParent(userId: string)`, `deleteHome()`, `inviteLink(token: string): string` (= `${location.origin}${location.pathname}#/join/${token}`).
- `types.ts`: `Home { id; name; timezone; role: 'owner' | 'parent' }`, `Member { user_id; role; name: string | null; email: string; joined_at }`, `Invite { id; expires_at }`.
- `setSiteCategory` upsert gets `{ onConflict: 'home_id,kind,pattern' }`; `updateCategory`/`deleteCategory` unchanged (RLS scopes them).

- [ ] **Step 1: Failing tests** in `data.test.ts` with the existing supabase mock: `inviteLink('abc')` ends with `#/join/abc`; `fetchMyHome` returns null for an empty rpc result; `setSiteCategory` passes `onConflict: 'home_id,kind,pattern'`.
- [ ] **Step 2: Run** `npm test` in `web/` — fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `npm test` — pass.
- [ ] **Step 5: Commit** `git commit -m "Web: data functions for homes and invites"`.

### Task 5: Sign-in, create/join home, members in Settings

**Files:**
- Modify: `web/src/App.tsx`, `web/src/Settings.tsx`, `web/src/Download.tsx`, `web/src/styles.css`
- Test: `web/src/App.test.tsx`, `web/src/Settings.test.tsx`

**Interfaces:**
- Consumes: Task 4 functions.
- `App.tsx`:
  - Remove the email/password form, `signInWithPassword`, and the `ADMIN` email check.
  - Route `#/join/<token>`: store token in `localStorage['cm.invite']`. After sign-in, if a stored token exists and `fetchMyHome()` is null, call `redeemInvite`, clear the token, show the error text from the server if it fails.
  - Signed in with no home: `CreateHome` screen (home name input, timezone from `Intl.DateTimeFormat().resolvedOptions().timeZone`, "Create home" button). Server error 'signups closed' shows "Child Monitor isn't open for new homes yet. Ask a parent who uses it for an invite link."
  - Signed in with a home: today's app, header shows home name.
- `Settings.tsx`: new `Members` section: list members (name, email, role), owner sees "Remove" per parent, "Invite a parent" (creates link, shows it with a Copy button and "Works once, for 7 days"), open invites with "Revoke", and owner-only "Delete home" behind a typed confirmation of the home name.
- `Download.tsx`: the Upload box shows only when `uploadClient` is allowed; keep it simple: show it only when the signed-in email is `itai.bechor@gmail.com` (`const OPERATOR` in `Download.tsx`; the server enforces it anyway).

- [ ] **Step 1: Failing tests:** App: no password field rendered on sign-in; signed in with no home shows "Create home"; `#/join/tok` while signed out stores `cm.invite`; signed in with stored token and no home calls `redeemInvite('tok')` and clears it; 'signups closed' error shows the not-open text. Settings: owner sees "Remove" for a parent and not for self; parent role sees no "Delete home"; "Invite a parent" shows the link from `makeInvite`.
- [ ] **Step 2: Run** `npm test` — fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `npm test` and `npx tsc --noEmit -p .` — pass.
- [ ] **Step 5: Check in the browser preview** with the existing preview approach (throwaway preview entry, deleted after): Create home screen, Members section.
- [ ] **Step 6: Commit** `git commit -m "Web: Google-only sign-in, create or join a home, members and invites in Settings"`.

### Task 6: Super admin "All homes" page

**Files:**
- Modify: `supabase/childmonitor.sql`, `supabase/tests/childmonitor.test.sql`, `web/src/data.ts`, `web/src/types.ts`, `web/src/App.tsx`, `web/src/Settings.tsx` (new `AllHomes` component lives here, shown at `#/admin`), `web/src/styles.css`
- Test: `web/src/Settings.test.tsx`

**Interfaces:**
- `childmonitor.admin_overview() returns jsonb` (definer; raises 'forbidden' unless `public.is_admin()`): array of `{id, name, created_at, timezone, open_invites, children: <count>, members: [{name, email, role}], devices: [{name, agent_version, last_seen_at}]}` ordered by created_at. Never includes child names, photos, sessions, events, limits, categories or diagnostics.
- `childmonitor.admin_set_signups(open boolean) returns void` (definer; `is_admin()` only).
- Web: `fetchAdminOverview(): Promise<AdminHome[]>`, `setSignupsOpen(open: boolean)`; `AllHomes` page at `#/admin` with the "Sign-ups open" switch; nav link "All homes" only when the signed-in email is the operator. A super admin who has no home of his own can still open `#/admin`.

- [ ] **Step 1: Failing tests:** DB: user B gets 'forbidden' from `admin_overview()`; with `test.admin = 'on'` it returns both homes, and the JSON text contains no child name ('Noa', 'Dan') and no `app_sessions` process name; super admin still sees 0 rows when selecting `childmonitor.children` directly. Web: `AllHomes` renders a home's parents' emails and laptop versions; it has no child name.
- [ ] **Step 2: Run** — fail. **Step 3: Implement.** **Step 4: Run** both suites — pass.
- [ ] **Step 5: Commit** `git commit -m "Super admin: read-only All homes page, sign-up switch, no children's data"`.

### Task 7: Release notes for running it in production

**Files:**
- Modify: `installer/README.md`, `README.md`

- [ ] **Step 1:** README "Going live" steps: run `supabase/childmonitor.sql` in the SQL editor, `notify pgrst, 'reload schema';`, check Settings shows the home "Bechor home" with your data, then later turn on sign-ups from the All homes page (only after projects 2 and 3). Note: laptops need no reinstall.
- [ ] **Step 2: Run** all suites: `npx supabase test db`, `npm test` (web), `dotnet test agent` with `export PATH=$HOME/.dotnet:$PATH`.
- [ ] **Step 3: Commit** `git commit -m "Docs: going-live steps for separate homes"`.
