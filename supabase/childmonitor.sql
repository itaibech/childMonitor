-- One transaction: if anything fails (e.g. the migration below), nothing changes and laptops keep uploading.
begin;

-- Function bodies may name columns the one-time migration below adds, so check them at call time.
set check_function_bodies = off;
set search_path to childmonitor, public;

create schema if not exists childmonitor;
grant usage on schema childmonitor to anon, authenticated;

-- Homes: every parent account belongs to at most one home; all data below belongs to a home.
create table if not exists childmonitor.homes (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 60),
  timezone text not null default 'Asia/Jerusalem',
  created_by uuid references auth.users(id) on delete cascade, -- the owner; deleting the account deletes the home
  created_at timestamptz not null default now()
);
create table if not exists childmonitor.home_members (
  home_id uuid not null references childmonitor.homes(id) on delete cascade,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'parent')),
  joined_at timestamptz not null default now(),
  primary key (home_id, user_id)
);
-- Invite links: the raw token is shown once; only its sha256 is kept. Single use, 7 days.
create table if not exists childmonitor.invites (
  id uuid primary key default gen_random_uuid(),
  home_id uuid not null references childmonitor.homes(id) on delete cascade,
  token_hash text not null unique,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days',
  used_at timestamptz,
  used_by uuid references auth.users(id) on delete set null
);
create table if not exists childmonitor.settings (key text primary key, value jsonb not null);
insert into childmonitor.settings(key, value) values ('signups_open', 'false') on conflict (key) do nothing;
alter table childmonitor.homes enable row level security;
alter table childmonitor.home_members enable row level security;
alter table childmonitor.invites enable row level security;
alter table childmonitor.settings enable row level security;

create or replace function childmonitor.my_home() returns uuid
language sql stable security definer set search_path = '' as $$
  select home_id from childmonitor.home_members where user_id = auth.uid()
$$;

create or replace function childmonitor.my_role() returns text
language sql stable security definer set search_path = '' as $$
  select role from childmonitor.home_members where user_id = auth.uid()
$$;

create or replace function childmonitor.token_hash(tok text) returns text
language sql immutable set search_path = '' as $$
  select encode(extensions.digest(convert_to(tok, 'utf8'), 'sha256'), 'hex')
$$;

create or replace function childmonitor.create_home(home_name text, tz text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if childmonitor.my_home() is not null then raise exception 'already in a home'; end if;
  if not public.is_admin() and not coalesce((select value = 'true'::jsonb from childmonitor.settings where key = 'signups_open'), false)
    then raise exception 'signups closed'; end if;
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = tz) then raise exception 'bad timezone'; end if;
  insert into childmonitor.homes(name, timezone, created_by) values (trim(home_name), tz, auth.uid()) returning id into h;
  insert into childmonitor.home_members(home_id, user_id, role) values (h, auth.uid(), 'owner');
  perform childmonitor.copy_templates(h);
  return h;
end $$;

create or replace function childmonitor.make_invite() returns text
language plpgsql security definer set search_path = '' as $$
declare h uuid := childmonitor.my_home(); tok text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if childmonitor.my_role() is distinct from 'owner' then raise exception 'forbidden'; end if;
  perform 1 from childmonitor.homes where id = h for update; -- one cap check at a time per home
  if (select count(*) from childmonitor.home_members where home_id = h)
   + (select count(*) from childmonitor.invites where home_id = h and used_at is null and expires_at > now()) >= 4
    then raise exception 'home is full'; end if;
  insert into childmonitor.invites(home_id, token_hash, created_by) values (h, childmonitor.token_hash(tok), auth.uid());
  return tok;
end $$;

create or replace function childmonitor.redeem_invite(token text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if childmonitor.my_home() is not null then raise exception 'already in a home'; end if;
  update childmonitor.invites set used_at = now(), used_by = auth.uid()
   where token_hash = childmonitor.token_hash(token) and used_at is null and expires_at > now()
  returning home_id into h;
  if h is null then raise exception 'invalid invite'; end if;
  insert into childmonitor.home_members(home_id, user_id, role) values (h, auth.uid(), 'parent');
  return h;
end $$;

create or replace function childmonitor.revoke_invite(invite uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if childmonitor.my_role() is distinct from 'owner' then raise exception 'forbidden'; end if;
  delete from childmonitor.invites where id = invite and home_id = childmonitor.my_home() and used_at is null;
end $$;

create or replace function childmonitor.remove_parent(member uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if childmonitor.my_role() is distinct from 'owner' then raise exception 'forbidden'; end if;
  delete from childmonitor.home_members where home_id = childmonitor.my_home() and user_id = member and role = 'parent';
  if not found then raise exception 'unknown member'; end if;
end $$;

create or replace function childmonitor.delete_home() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if childmonitor.my_role() is distinct from 'owner' then raise exception 'forbidden'; end if;
  delete from childmonitor.homes where id = childmonitor.my_home();
end $$;

create or replace function childmonitor.my_home_info() returns table(id uuid, name text, timezone text, role text)
language sql stable security definer set search_path = '' as $$
  select h.id, h.name, h.timezone, m.role from childmonitor.home_members m join childmonitor.homes h on h.id = m.home_id
   where m.user_id = auth.uid()
$$;

create or replace function childmonitor.list_members() returns table(user_id uuid, role text, name text, email text, joined_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select m.user_id, m.role, u.raw_user_meta_data->>'full_name', u.email::text, m.joined_at
    from childmonitor.home_members m join auth.users u on u.id = m.user_id
   where m.home_id = childmonitor.my_home()
   order by m.joined_at
$$;

create or replace function childmonitor.list_invites() returns table(id uuid, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select i.id, i.expires_at from childmonitor.invites i
   where i.home_id = childmonitor.my_home() and i.used_at is null and i.expires_at > now()
   order by i.created_at
$$;

do $$
declare f text;
begin
  foreach f in array array['my_home()', 'my_role()', 'create_home(text, text)', 'make_invite()', 'redeem_invite(text)',
    'revoke_invite(uuid)', 'remove_parent(uuid)', 'delete_home()', 'my_home_info()', 'list_members()', 'list_invites()'] loop
    execute format('revoke all on function childmonitor.%s from public, anon', f);
    execute format('grant execute on function childmonitor.%s to authenticated', f);
  end loop;
  revoke all on function childmonitor.token_hash(text) from public, anon, authenticated;
end $$;

create table if not exists childmonitor.children (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  color text,
  created_at timestamptz not null default now()
);
-- Nightly offline time, e.g. {"enabled":true,"weekday":{"from":"21:30","to":"07:00"},"weekend":{"from":"23:00","to":"08:00"}}
alter table childmonitor.children add column if not exists offline jsonb check (offline is null or jsonb_typeof(offline) = 'object');

create table if not exists childmonitor.devices (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references childmonitor.children(id) on delete cascade,
  name text not null,
  token_hash text not null unique,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz,
  agent_version text
);
-- Upload rate limit: calls in the current 10-minute window (only ingest touches these; parents can't).
alter table childmonitor.devices add column if not exists ingest_window timestamptz;
alter table childmonitor.devices add column if not exists ingest_calls int not null default 0;

create table if not exists childmonitor.app_sessions (
  id uuid primary key,
  device_id uuid not null references childmonitor.devices(id) on delete cascade,
  win_user text,
  process text,
  exe_path text,
  title text,
  started_at timestamptz not null,
  ended_at timestamptz not null
);
create index if not exists app_sessions_device_started on childmonitor.app_sessions (device_id, started_at);

create table if not exists childmonitor.web_sessions (
  id uuid primary key,
  device_id uuid not null references childmonitor.devices(id) on delete cascade,
  win_user text,
  browser text,
  url text,
  domain text,
  title text,
  started_at timestamptz not null,
  ended_at timestamptz not null
);
create index if not exists web_sessions_device_started on childmonitor.web_sessions (device_id, started_at);

create table if not exists childmonitor.device_events (
  id uuid primary key,
  device_id uuid not null references childmonitor.devices(id) on delete cascade,
  win_user text,
  kind text not null,
  detail jsonb,
  at timestamptz not null
);
create index if not exists device_events_device_at on childmonitor.device_events (device_id, at);

create table if not exists childmonitor.device_users (
  device_id uuid not null references childmonitor.devices(id) on delete cascade,
  sid text not null,
  win_user text,
  is_admin boolean not null default false,
  supervised boolean not null default true,
  first_seen_at timestamptz not null default now(),
  primary key (device_id, sid)
);

-- RLS: admin only; anon never touches tables (devices go through ingest)
-- Internal bookkeeping (e.g. last retention run). RLS on, no policies: only security definer code touches it.
create table if not exists childmonitor.meta (
  key text primary key,
  value timestamptz
);

alter table childmonitor.meta enable row level security;
alter table childmonitor.children enable row level security;
alter table childmonitor.devices enable row level security;
alter table childmonitor.app_sessions enable row level security;
alter table childmonitor.web_sessions enable row level security;
alter table childmonitor.device_events enable row level security;
alter table childmonitor.device_users enable row level security;


revoke all on all tables in schema childmonitor from anon, authenticated;
revoke all on all sequences in schema childmonitor from anon, authenticated;
alter default privileges in schema childmonitor revoke all on tables from anon, authenticated;
grant select, insert, update, delete on childmonitor.children, childmonitor.devices to authenticated;
grant select on childmonitor.app_sessions, childmonitor.web_sessions, childmonitor.device_events to authenticated;
grant select, update on childmonitor.device_users to authenticated;

-- Pairing RPCs (admin only)
create or replace function childmonitor.create_device(child uuid, device_name text)
returns text language plpgsql security definer set search_path = '' as $$
declare tok text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if not exists (select 1 from childmonitor.children c where c.id = child and c.home_id = childmonitor.my_home())
    then raise exception 'forbidden'; end if;
  insert into childmonitor.devices(child_id, home_id, name, token_hash)
  values (child, childmonitor.my_home(), device_name, childmonitor.token_hash(tok));
  return tok;
end $$;

create or replace function childmonitor.reset_device_token(device uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare tok text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  update childmonitor.devices set token_hash = childmonitor.token_hash(tok)
   where id = device and home_id = childmonitor.my_home();
  if not found then raise exception 'forbidden'; end if;
  return tok;
end $$;

-- Ingest helpers (internal; not granted to anon)
create or replace function childmonitor.ingest_sessions(dev uuid, batch jsonb)
returns int language plpgsql security definer set search_path = '' as $$
declare n int := 0; c int; h uuid := (select home_id from childmonitor.devices where id = dev);
begin
  insert into childmonitor.app_sessions(id, device_id, home_id, win_user, process, exe_path, title, started_at, ended_at)
  select r.id, dev, h, r.win_user, r.process, r.exe_path, left(r.title, 300), r.started_at, r.ended_at
    from jsonb_to_recordset(batch->'app_sessions') as r(id uuid, win_user text, process text, exe_path text, title text, started_at timestamptz, ended_at timestamptz)
  on conflict (id) do update
    set ended_at = greatest(childmonitor.app_sessions.ended_at, excluded.ended_at), title = excluded.title
    where childmonitor.app_sessions.device_id = excluded.device_id;
  get diagnostics c = row_count; n := n + c;

  insert into childmonitor.web_sessions(id, device_id, home_id, win_user, browser, url, domain, title, started_at, ended_at)
  select r.id, dev, h, r.win_user, r.browser, left(r.url, 2000),
         lower(substring(r.url from '^[a-zA-Z]+://([^/:?#]+)')), left(r.title, 300), r.started_at, r.ended_at
    from jsonb_to_recordset(batch->'web_sessions') as r(id uuid, win_user text, browser text, url text, title text, started_at timestamptz, ended_at timestamptz)
  on conflict (id) do update
    set ended_at = greatest(childmonitor.web_sessions.ended_at, excluded.ended_at), title = excluded.title
    where childmonitor.web_sessions.device_id = excluded.device_id;
  get diagnostics c = row_count; n := n + c;

  insert into childmonitor.device_events(id, device_id, home_id, win_user, kind, detail, at)
  select r.id, dev, h, r.win_user, r.kind, r.detail, r.at
    from jsonb_to_recordset(batch->'events') as r(id uuid, win_user text, kind text, detail jsonb, at timestamptz)
  on conflict (id) do nothing;
  get diagnostics c = row_count; n := n + c;
  return n;
end $$;

-- 90-day retention for ALL devices, at most once per hour (claimed atomically via childmonitor.meta)
create or replace function childmonitor.apply_retention()
returns void language plpgsql security definer set search_path = '' as $$
declare claimed int;
begin
  insert into childmonitor.meta(key, value) values ('retention_at', now())
  on conflict (key) do update set value = excluded.value
   where childmonitor.meta.value is null or childmonitor.meta.value <= now() - interval '1 hour';
  get diagnostics claimed = row_count;
  if claimed = 0 then return; end if;
  delete from childmonitor.app_sessions where started_at < now() - interval '90 days';
  delete from childmonitor.web_sessions where started_at < now() - interval '90 days';
  delete from childmonitor.device_events where at < now() - interval '90 days';
  delete from childmonitor.activity where at < now() - interval '180 days';
  delete from childmonitor.activity a using (  -- and at most 20000 per home
    select x.id from (select id, row_number() over (partition by home_id order by id desc) n
                        from childmonitor.activity where home_id is not null) x where x.n > 20000) old
   where a.id = old.id;
end $$;

create or replace function childmonitor.ingest(token text, batch jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare dev uuid; n int; sids jsonb; calls int;
begin
  select id into dev from childmonitor.devices
   where token_hash = encode(extensions.digest(convert_to(token, 'utf8'), 'sha256'), 'hex');
  if dev is null then raise exception 'invalid token'; end if;
  batch := coalesce(batch, '{}'::jsonb);
  if (select coalesce(sum(jsonb_array_length(batch->k)), 0) from unnest(array['app_sessions', 'web_sessions', 'events', 'users']) k
       where jsonb_typeof(batch->k) = 'array') > 500 then raise exception 'batch too large'; end if;
  -- At most 120 calls per laptop per 10 minutes (normal is ~14). Over it: HTTP 429, which clients treat as
  -- "keep the rows and try later". Any raise rolls the count back, so it stays at the cap until the window ends;
  -- it also means calls that fail later (a bad row) aren't counted, which the 500-row cap above keeps cheap.
  update childmonitor.devices
     set ingest_calls = case when ingest_window > now() - interval '10 minutes' then ingest_calls + 1 else 1 end,
         ingest_window = case when ingest_window > now() - interval '10 minutes' then ingest_window else now() end,
         last_seen_at = now(), agent_version = coalesce(left(batch->>'agent_version', 32), agent_version)
   where id = dev returning ingest_calls into calls;
  if calls > 120 then raise sqlstate 'PT429' using message = 'rate limited'; end if;

  n := childmonitor.ingest_sessions(dev, batch);

  insert into childmonitor.device_users(device_id, home_id, sid, win_user, is_admin, supervised)
  select dev, (select home_id from childmonitor.devices where id = dev), r.sid, r.win_user, coalesce(r.is_admin, false), not coalesce(r.is_admin, false)
    from jsonb_to_recordset(batch->'users') as r(sid text, win_user text, is_admin boolean)
   where r.sid is not null
  on conflict (device_id, sid) do update set win_user = excluded.win_user, is_admin = excluded.is_admin;

  perform childmonitor.apply_retention();

  select coalesce(jsonb_agg(sid order by sid), '[]'::jsonb) into sids
    from childmonitor.device_users where device_id = dev and supervised;
  return jsonb_build_object('ok', true, 'accepted', n, 'supervised_sids', sids,
    'offline', (select c.offline from childmonitor.devices d join childmonitor.children c on c.id = d.child_id where d.id = dev),
    'limits', childmonitor.limits_for(dev));
end $$;

revoke all on function childmonitor.ingest_sessions(uuid, jsonb) from public, anon, authenticated;
revoke all on function childmonitor.apply_retention() from public, anon, authenticated;
revoke all on function childmonitor.ingest(text, jsonb) from public;
revoke all on function childmonitor.create_device(uuid, text) from public, anon;
revoke all on function childmonitor.reset_device_token(uuid) from public;
grant execute on function childmonitor.ingest(text, jsonb) to anon, authenticated;
grant execute on function childmonitor.create_device(uuid, text) to authenticated;
grant execute on function childmonitor.reset_device_token(uuid) to authenticated;

-- Private bucket for the Windows client zip.
insert into storage.buckets (id, name, public, file_size_limit)
values ('childmonitor-client', 'childmonitor-client', false, 52428800)
on conflict (id) do update set public = false;

-- Only the operator uploads; any parent with a home can download the zip (nothing else in the bucket).
drop policy if exists childmonitor_client_admin on storage.objects;
drop policy if exists childmonitor_client_upload on storage.objects;
create policy childmonitor_client_upload on storage.objects for all to authenticated
  using (bucket_id = 'childmonitor-client' and public.is_admin())
  with check (bucket_id = 'childmonitor-client' and public.is_admin());
drop policy if exists childmonitor_client_read on storage.objects;
create policy childmonitor_client_read on storage.objects for select to authenticated
  using (bucket_id = 'childmonitor-client' and name = 'ChildMonitor.zip' and childmonitor.my_home() is not null);

-- Diagnostics pasted from a laptop on the Install page, for troubleshooting. Per home.
create table if not exists childmonitor.diagnostics (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  body text not null check (length(body) <= 200000)
);
alter table childmonitor.diagnostics enable row level security;
grant select, insert, delete on childmonitor.diagnostics to authenticated;

-- Child photo: a small square JPEG (resized in the browser) stored inline, admin-only through the children policy.
alter table childmonitor.children add column if not exists photo text;
alter table childmonitor.children drop constraint if exists children_photo_check;
alter table childmonitor.children add constraint children_photo_check
  check (photo is null or (photo like 'data:image/%' and length(photo) <= 300000));

-- Categories of activity (editable on the dashboard) and which sites and apps belong to each.
create table if not exists childmonitor.categories (
  name text primary key check (length(trim(name)) between 1 and 40),
  color text not null default '#a3afc2',
  position int not null default 100
);

-- pattern: for a site, a domain that also covers its subdomains ("ynet.co.il", "ac.il");
-- for an app, the lowercase exe name ("robloxplayerbeta.exe"). source: 'auto' (built-in list) or 'manual' (set by the parent).
create table if not exists childmonitor.site_categories (
  kind text not null check (kind in ('site', 'app')),
  pattern text not null check (pattern = lower(pattern) and length(pattern) between 2 and 253),
  category text not null references childmonitor.categories(name) on update cascade on delete cascade,
  source text not null default 'manual' check (source in ('auto', 'manual')),
  primary key (kind, pattern)
);

alter table childmonitor.categories enable row level security;
alter table childmonitor.site_categories enable row level security;
grant select, insert, update, delete on childmonitor.categories, childmonitor.site_categories to authenticated;

-- Defaults copied into every new home (create_home). Editing these doesn't change existing homes.
create table if not exists childmonitor.template_categories (
  name text primary key, color text not null, position int not null);
create table if not exists childmonitor.template_site_categories (
  kind text not null, pattern text not null, category text not null references childmonitor.template_categories(name),
  primary key (kind, pattern));
alter table childmonitor.template_categories enable row level security;
alter table childmonitor.template_site_categories enable row level security;

insert into childmonitor.template_categories(name, color, position) values
  ('School', '#3c9d74', 1), ('Search', '#5b9fd0', 2), ('News', '#6c7a96', 3), ('Video', '#e0607e', 4), ('Music', '#c77dd6', 5),
  ('Games', '#f2b84b', 6), ('Social', '#9b7fe6', 7), ('Messaging', '#3fb8b0', 8), ('Shopping', '#e88a4f', 9),
  ('Sports', '#7cb342', 10), ('Tools', '#a3afc2', 11)
on conflict (name) do nothing;

-- Built-in list. Only adds what is missing, so the parent's own choices and edits are never overwritten.
-- ponytail: hand-made list of common sites and apps (global + Israel); the "Needs a category" queue covers the rest.
insert into childmonitor.template_site_categories(kind, pattern, category)
select v.kind, v.pattern, v.category
  from (values
  ('site','ac.il','School'), ('site','k12.il','School'), ('site','edu','School'), ('site','gov.il','School'), ('site','gov','School'),
  ('site','classroom.google.com','School'), ('site','docs.google.com','School'), ('site','drive.google.com','School'),
  ('site','sites.google.com','School'), ('site','forms.google.com','School'), ('site','slides.google.com','School'),
  ('site','khanacademy.org','School'), ('site','wikipedia.org','School'), ('site','wiktionary.org','School'), ('site','duolingo.com','School'),
  ('site','mashov.info','School'), ('site','webtop.co.il','School'), ('site','smartschool.co.il','School'), ('site','education.gov.il','School'),
  ('site','cet.ac.il','School'), ('site','ofek.cet.ac.il','School'), ('site','geogebra.org','School'), ('site','desmos.com','School'),
  ('site','scratch.mit.edu','School'), ('site','code.org','School'), ('site','quizlet.com','School'), ('site','kahoot.it','School'),
  ('site','kahoot.com','School'), ('site','canva.com','School'), ('site','office.com','School'), ('site','microsoft365.com','School'),
  ('site','onedrive.live.com','School'), ('site','sharepoint.com','School'), ('site','teams.microsoft.com','School'), ('site','zoom.us','School'),
  ('site','britannica.com','School'), ('site','brainpop.com','School'), ('site','brainpop.co.il','School'), ('site','ted.com','School'),
  ('site','coursera.org','School'), ('site','edx.org','School'), ('site','codecademy.com','School'), ('site','w3schools.com','School'),
  ('site','stackoverflow.com','School'), ('site','github.com','School'), ('site','chatgpt.com','School'), ('site','claude.ai','School'),
  ('site','gemini.google.com','School'), ('site','translate.google.com','School'), ('site','morfix.co.il','School'), ('site','reverso.net','School'),
  ('site','google.com','Search'), ('site','google.co.il','Search'), ('site','bing.com','Search'), ('site','duckduckgo.com','Search'),
  ('site','yahoo.com','Search'), ('site','ecosia.org','Search'), ('site','search.brave.com','Search'),
  ('site','ynet.co.il','News'), ('site','mako.co.il','News'), ('site','walla.co.il','News'), ('site','haaretz.co.il','News'),
  ('site','themarker.com','News'), ('site','maariv.co.il','News'), ('site','israelhayom.co.il','News'), ('site','n12.co.il','News'),
  ('site','kan.org.il','News'), ('site','i24news.tv','News'), ('site','timesofisrael.com','News'), ('site','jpost.com','News'),
  ('site','calcalist.co.il','News'), ('site','globes.co.il','News'), ('site','bhol.co.il','News'), ('site','kikar.co.il','News'),
  ('site','0404.co.il','News'), ('site','rotter.net','News'), ('site','bbc.com','News'), ('site','bbc.co.uk','News'), ('site','cnn.com','News'),
  ('site','nytimes.com','News'), ('site','theguardian.com','News'), ('site','reuters.com','News'), ('site','apnews.com','News'),
  ('site','news.google.com','News'), ('site','msn.com','News'),
  ('site','youtube.com','Video'), ('site','youtu.be','Video'), ('site','youtube-nocookie.com','Video'), ('site','netflix.com','Video'),
  ('site','disneyplus.com','Video'), ('site','primevideo.com','Video'), ('site','max.com','Video'), ('site','hulu.com','Video'),
  ('site','vimeo.com','Video'), ('site','dailymotion.com','Video'), ('site','twitch.tv','Video'), ('site','kick.com','Video'),
  ('site','yes.co.il','Video'), ('site','hot.net.il','Video'), ('site','partner.co.il','Video'), ('site','cellcom.co.il','Video'),
  ('site','sdarot.tw','Video'), ('site','crunchyroll.com','Video'), ('site','apple.com','Tools'),
  ('site','spotify.com','Music'), ('site','music.youtube.com','Music'), ('site','music.apple.com','Music'), ('site','soundcloud.com','Music'),
  ('site','deezer.com','Music'), ('site','shazam.com','Music'), ('site','tab4u.com','Music'), ('site','ultimate-guitar.com','Music'),
  ('site','roblox.com','Games'), ('site','minecraft.net','Games'), ('site','poki.com','Games'), ('site','poki.co.il','Games'),
  ('site','crazygames.com','Games'), ('site','miniclip.com','Games'), ('site','coolmathgames.com','Games'), ('site','friv.com','Games'),
  ('site','y8.com','Games'), ('site','agame.com','Games'), ('site','kizi.com','Games'), ('site','silvergames.com','Games'),
  ('site','chess.com','Games'), ('site','lichess.org','Games'), ('site','steampowered.com','Games'), ('site','steamcommunity.com','Games'),
  ('site','epicgames.com','Games'), ('site','fortnite.com','Games'), ('site','ea.com','Games'), ('site','xbox.com','Games'),
  ('site','playstation.com','Games'), ('site','nintendo.com','Games'), ('site','itch.io','Games'), ('site','geoguessr.com','Games'),
  ('site','slither.io','Games'), ('site','krunker.io','Games'), ('site','shellshock.io','Games'), ('site','agar.io','Games'),
  ('site','skribbl.io','Games'), ('site','gartic.io','Games'), ('site','fandom.com','Games'), ('site','curseforge.com','Games'),
  ('site','tiktok.com','Social'), ('site','instagram.com','Social'), ('site','facebook.com','Social'), ('site','x.com','Social'),
  ('site','twitter.com','Social'), ('site','snapchat.com','Social'), ('site','reddit.com','Social'), ('site','pinterest.com','Social'),
  ('site','threads.net','Social'), ('site','tumblr.com','Social'), ('site','linkedin.com','Social'), ('site','quora.com','Social'),
  ('site','whatsapp.com','Messaging'), ('site','web.whatsapp.com','Messaging'), ('site','discord.com','Messaging'), ('site','discord.gg','Messaging'),
  ('site','telegram.org','Messaging'), ('site','web.telegram.org','Messaging'), ('site','messenger.com','Messaging'),
  ('site','mail.google.com','Messaging'), ('site','outlook.live.com','Messaging'), ('site','outlook.office.com','Messaging'),
  ('site','amazon.com','Shopping'), ('site','amazon.co.uk','Shopping'), ('site','aliexpress.com','Shopping'), ('site','ebay.com','Shopping'),
  ('site','temu.com','Shopping'), ('site','shein.com','Shopping'), ('site','ksp.co.il','Shopping'), ('site','ivory.co.il','Shopping'),
  ('site','bug.co.il','Shopping'), ('site','zap.co.il','Shopping'), ('site','yad2.co.il','Shopping'), ('site','terminalx.com','Shopping'),
  ('site','asos.com','Shopping'), ('site','ikea.com','Shopping'), ('site','etsy.com','Shopping'), ('site','wolt.com','Shopping'),
  ('site','sport5.co.il','Sports'), ('site','one.co.il','Sports'), ('site','sport1.maariv.co.il','Sports'), ('site','espn.com','Sports'),
  ('site','nba.com','Sports'), ('site','uefa.com','Sports'), ('site','fifa.com','Sports'), ('site','livescore.com','Sports'),
  ('site','sofascore.com','Sports'), ('site','flashscore.com','Sports'), ('site','flashscore.co.il','Sports'),
  ('app','robloxplayerbeta.exe','Games'), ('app','robloxstudiobeta.exe','Games'), ('app','minecraft.exe','Games'),
  ('app','minecraftlauncher.exe','Games'), ('app','javaw.exe','Games'), ('app','steam.exe','Games'), ('app','epicgameslauncher.exe','Games'),
  ('app','fortniteclient-win64-shipping.exe','Games'), ('app','valorant.exe','Games'), ('app','riotclientservices.exe','Games'),
  ('app','leagueclient.exe','Games'), ('app','xboxpcapp.exe','Games'), ('app','solitaire.exe','Games'), ('app','fifa23.exe','Games'),
  ('app','netflix.exe','Video'), ('app','vlc.exe','Video'), ('app','video.ui.exe','Video'), ('app','disneyplus.exe','Video'),
  ('app','spotify.exe','Music'), ('app','applemusic.exe','Music'),
  ('app','whatsapp.exe','Messaging'), ('app','whatsapp.root.exe','Messaging'), ('app','discord.exe','Messaging'),
  ('app','telegram.exe','Messaging'), ('app','ms-teams.exe','School'), ('app','teams.exe','School'), ('app','zoom.exe','School'),
  ('app','winword.exe','School'), ('app','excel.exe','School'), ('app','powerpnt.exe','School'), ('app','onenote.exe','School'),
  ('app','onenoteim.exe','School'), ('app','acrord32.exe','School'), ('app','acrobat.exe','School'), ('app','geogebra.exe','School'),
  ('app','scratch 3.exe','School'), ('app','code.exe','School'), ('app','notion.exe','School'),
  ('app','instagram.exe','Social'), ('app','tiktok.exe','Social'),
  ('app','explorer.exe','Tools'), ('app','notepad.exe','Tools'), ('app','systemsettings.exe','Tools'), ('app','applicationframehost.exe','Tools'),
  ('app','calc.exe','Tools'), ('app','calculatorapp.exe','Tools'), ('app','mspaint.exe','Tools'), ('app','snippingtool.exe','Tools'),
  ('app','taskmgr.exe','Tools'), ('app','searchhost.exe','Tools'), ('app','startmenuexperiencehost.exe','Tools'),
  ('app','shellexperiencehost.exe','Tools'), ('app','lockapp.exe','Tools'), ('app','photos.exe','Tools'), ('app','windowsterminal.exe','Tools')
  ) as v(kind, pattern, category)
on conflict (kind, pattern) do nothing;

-- "Needs a category": sites and apps used since `since` that match nothing, most time first. Runs as the caller, so RLS applies.
create or replace function childmonitor.uncategorized(since timestamptz)
returns table(kind text, name text, ms bigint) language sql stable security invoker set search_path = '' as $$
  select * from (
    select 'site'::text, w.domain, (sum(extract(epoch from w.ended_at - w.started_at)) * 1000)::bigint
      from childmonitor.web_sessions w
     where w.started_at >= since and coalesce(w.domain, '') <> ''
       and not exists (select 1 from childmonitor.site_categories s
                        where s.kind = 'site' and (w.domain = s.pattern or w.domain like '%.' || s.pattern))
     group by w.domain
    union all
    select 'app'::text, lower(a.process), (sum(extract(epoch from a.ended_at - a.started_at)) * 1000)::bigint
      from childmonitor.app_sessions a
     where a.started_at >= since and coalesce(a.process, '') <> ''
       and lower(a.process) not in ('chrome.exe', 'msedge.exe', 'firefox.exe', 'brave.exe', 'opera.exe', 'iexplore.exe')
       and not exists (select 1 from childmonitor.site_categories s where s.kind = 'app' and s.pattern = lower(a.process))
     group by lower(a.process)
  ) t(kind, name, ms)
  order by ms desc
  limit 100
$$;
revoke all on function childmonitor.uncategorized(timestamptz) from public, anon;
grant execute on function childmonitor.uncategorized(timestamptz) to authenticated;

-- Daily time limits per child, on one app (lowercase exe) or on a category (all its apps together).
-- extra_minutes is the parent's extension for the day extra_on (the home's time zone), so it lapses at midnight by itself.
create table if not exists childmonitor.time_limits (
  id uuid primary key default gen_random_uuid(),
  child_id uuid not null references childmonitor.children(id) on delete cascade,
  app text check (app = lower(app) and length(app) between 2 and 253),
  category text references childmonitor.categories(name) on update cascade on delete cascade,
  minutes int not null check (minutes between 0 and 1440),
  extra_minutes int not null default 0 check (extra_minutes between 0 and 1440),
  extra_on date,
  check ((app is null) <> (category is null)),
  unique (child_id, app),
  unique (child_id, category)
);
alter table childmonitor.time_limits enable row level security;
grant select, insert, update, delete on childmonitor.time_limits to authenticated;

-- Adds minutes to today's extension (a negative number takes some back, never below 0). Runs as the caller: RLS applies.
create or replace function childmonitor.extend_limit(lim uuid, add_minutes int)
returns void language sql security invoker set search_path = '' as $$
  update childmonitor.time_limits
     set extra_minutes = least(1440, greatest(0, add_minutes + case when extra_on = (now() at time zone childmonitor.home_timezone(home_id))::date then extra_minutes else 0 end)),
         extra_on = (now() at time zone childmonitor.home_timezone(home_id))::date
   where id = lim
$$;
revoke all on function childmonitor.extend_limit(uuid, int) from public, anon;
grant execute on function childmonitor.extend_limit(uuid, int) to authenticated;

-- What the laptop enforces: each limit with today's allowance and the exe names it covers.
create or replace function childmonitor.limits_for(dev uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', l.id,
           'name', coalesce(l.app, l.category),
           'minutes', l.minutes + case when l.extra_on = (now() at time zone h.timezone)::date then l.extra_minutes else 0 end,
           'apps', case when l.app is not null then jsonb_build_array(l.app) else
             coalesce((select jsonb_agg(s.pattern order by s.pattern) from childmonitor.site_categories s
                        where s.home_id = l.home_id and s.kind = 'app' and s.category = l.category), '[]'::jsonb) end)
         order by l.id), '[]'::jsonb)
    from childmonitor.time_limits l join childmonitor.devices d on d.child_id = l.child_id
    join childmonitor.homes h on h.id = l.home_id
   where d.id = dev
$$;
revoke all on function childmonitor.limits_for(uuid) from public, anon, authenticated;

-- ===== Separate homes: every row belongs to a home =====

-- One-time move from the single-admin layout: today's data becomes the first home (owner itai.bechor@gmail.com).
-- Skipped once children has home_id, so re-running this file changes nothing.
do $$
declare h uuid; owner uuid; t text;
  tables text[] := array['children', 'devices', 'app_sessions', 'web_sessions', 'device_events', 'device_users',
                         'categories', 'site_categories', 'time_limits', 'diagnostics'];
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'childmonitor' and table_name = 'children' and column_name = 'home_id') then return; end if;
  select id into owner from auth.users where email = 'itai.bechor@gmail.com' order by created_at limit 1;
  if owner is not null then
    insert into childmonitor.homes(name, timezone, created_by) values ('Bechor home', 'Asia/Jerusalem', owner) returning id into h;
    insert into childmonitor.home_members(home_id, user_id, role) values (h, owner, 'owner');
  elsif exists (select 1 from childmonitor.children) or exists (select 1 from childmonitor.diagnostics) then
    raise exception 'existing data but no account itai.bechor@gmail.com to own it';
  else
    delete from childmonitor.site_categories; -- only the old built-in seed; every new home gets its own copy
    delete from childmonitor.categories;
  end if;
  foreach t in array tables loop
    execute format('alter table childmonitor.%I add column home_id uuid references childmonitor.homes(id) on delete cascade', t);
    execute format('update childmonitor.%I set home_id = $1', t) using h;
    execute format('alter table childmonitor.%I alter column home_id set not null, alter column home_id set default childmonitor.my_home()', t);
    execute format('create index on childmonitor.%I (home_id)', t);
  end loop;

  -- A row can only point at a parent row of the same home.
  alter table childmonitor.children add unique (id, home_id);
  alter table childmonitor.devices add unique (id, home_id),
    add foreign key (child_id, home_id) references childmonitor.children(id, home_id) on delete cascade;
  alter table childmonitor.time_limits add foreign key (child_id, home_id) references childmonitor.children(id, home_id) on delete cascade;
  foreach t in array array['app_sessions', 'web_sessions', 'device_events', 'device_users'] loop
    execute format('alter table childmonitor.%I add foreign key (device_id, home_id) references childmonitor.devices(id, home_id) on delete cascade', t);
  end loop;

  -- Category names are unique per home.
  alter table childmonitor.site_categories drop constraint site_categories_category_fkey, drop constraint site_categories_pkey;
  alter table childmonitor.time_limits drop constraint time_limits_category_fkey;
  alter table childmonitor.categories drop constraint categories_pkey, add primary key (home_id, name);
  alter table childmonitor.site_categories add primary key (home_id, kind, pattern),
    add foreign key (home_id, category) references childmonitor.categories(home_id, name) on update cascade on delete cascade;
  alter table childmonitor.time_limits
    add foreign key (home_id, category) references childmonitor.categories(home_id, name) on update cascade on delete cascade;
end $$;

create or replace function childmonitor.copy_templates(h uuid) returns void
language sql security definer set search_path = '' as $$
  select set_config('childmonitor.copying', 'on', true); -- the activity log skips a new home's defaults
  insert into childmonitor.categories(home_id, name, color, position) select h, name, color, position from childmonitor.template_categories;
  insert into childmonitor.site_categories(home_id, kind, pattern, category, source)
  select h, kind, pattern, category, 'auto' from childmonitor.template_site_categories;
  select set_config('childmonitor.copying', 'off', true);
$$;
revoke all on function childmonitor.copy_templates(uuid) from public, anon, authenticated;

-- Parents see and change only their own home. public.is_admin() gets nothing here.
do $$
declare t text;
begin
  foreach t in array array['children', 'devices', 'categories', 'site_categories', 'time_limits', 'diagnostics'] loop
    execute format('drop policy if exists %I on childmonitor.%I', t || '_admin', t);
    execute format('drop policy if exists %I on childmonitor.%I', t || '_home', t);
    execute format('create policy %I on childmonitor.%I for all using (home_id = (select childmonitor.my_home())) with check (home_id = (select childmonitor.my_home()))', t || '_home', t);
  end loop;
  foreach t in array array['app_sessions', 'web_sessions', 'device_events', 'device_users'] loop
    execute format('drop policy if exists %I on childmonitor.%I', t || '_select', t);
    execute format('drop policy if exists %I on childmonitor.%I', t || '_home', t);
    execute format('create policy %I on childmonitor.%I for select using (home_id = (select childmonitor.my_home()))', t || '_home', t);
  end loop;
  drop policy if exists device_users_update on childmonitor.device_users;
  create policy device_users_update on childmonitor.device_users for update
    using (home_id = (select childmonitor.my_home())) with check (home_id = (select childmonitor.my_home()));
end $$;

create or replace function childmonitor.home_timezone(h uuid) returns text
language sql stable security definer set search_path = '' as $$
  select timezone from childmonitor.homes where id = h
$$;
revoke all on function childmonitor.home_timezone(uuid) from public, anon;
grant execute on function childmonitor.home_timezone(uuid) to authenticated;

-- Caps per home, so one home can't fill the shared database.
-- ponytail: count-then-insert can overshoot by a row or two under concurrent inserts; a per-home lock if that matters.
create or replace function childmonitor.enforce_cap() returns trigger
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  execute format('select count(*) from childmonitor.%I where home_id = $1', tg_table_name) into n using new.home_id;
  if n >= tg_argv[0]::int then raise exception 'limit reached: %', tg_table_name; end if;
  return new;
end $$;
revoke all on function childmonitor.enforce_cap() from public, anon, authenticated;
do $$
declare c record;
begin
  for c in select * from (values ('children', 10), ('devices', 20), ('categories', 200), ('site_categories', 2000), ('time_limits', 200)) v(t, n) loop
    execute format('drop trigger if exists cap on childmonitor.%I', c.t);
    execute format('create trigger cap before insert on childmonitor.%I for each row execute function childmonitor.enforce_cap(%s)', c.t, c.n);
  end loop;
end $$;

-- Diagnostics: a home keeps its newest 20.
create or replace function childmonitor.trim_diagnostics() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from childmonitor.diagnostics d where d.id in (
    select x.id from childmonitor.diagnostics x where x.home_id in (select distinct home_id from new_rows)
     and x.id not in (select y.id from childmonitor.diagnostics y where y.home_id = x.home_id order by y.id desc limit 20));
  return null;
end $$;
revoke all on function childmonitor.trim_diagnostics() from public, anon, authenticated;
drop trigger if exists keep_newest on childmonitor.diagnostics;
create trigger keep_newest after insert on childmonitor.diagnostics referencing new table as new_rows
  for each statement execute function childmonitor.trim_diagnostics();

-- Super admin (the operator, public.is_admin()): every home's accounts and laptops, never children's data.
-- Read-only; no table policy grants the operator anything.
create or replace function childmonitor.admin_overview() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return jsonb_build_object(
    'signups_open', coalesce((select value from childmonitor.settings where key = 'signups_open'), 'false'::jsonb),
    'homes', coalesce((select jsonb_agg(jsonb_build_object(
      'id', h.id, 'name', h.name, 'created_at', h.created_at, 'timezone', h.timezone,
      'children', (select count(*) from childmonitor.children c where c.home_id = h.id),
      'open_invites', (select count(*) from childmonitor.invites i where i.home_id = h.id and i.used_at is null and i.expires_at > now()),
      'members', coalesce((select jsonb_agg(jsonb_build_object('name', u.raw_user_meta_data->>'full_name', 'email', u.email, 'role', m.role)
                                            order by m.joined_at)
                             from childmonitor.home_members m join auth.users u on u.id = m.user_id where m.home_id = h.id), '[]'::jsonb),
      'devices', coalesce((select jsonb_agg(jsonb_build_object('name', d.name, 'agent_version', d.agent_version, 'last_seen_at', d.last_seen_at)
                                            order by d.name)
                             from childmonitor.devices d where d.home_id = h.id), '[]'::jsonb))
      order by h.created_at) from childmonitor.homes h), '[]'::jsonb));
end $$;

create or replace function childmonitor.admin_set_signups(open boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  insert into childmonitor.settings(key, value) values ('signups_open', to_jsonb(open))
  on conflict (key) do update set value = excluded.value;
  perform childmonitor.log_activity(null, case when open then 'signups_opened' else 'signups_closed' end, null);
end $$;
revoke all on function childmonitor.admin_overview() from public, anon;
revoke all on function childmonitor.admin_set_signups(boolean) from public, anon;
grant execute on function childmonitor.admin_overview() to authenticated;
grant execute on function childmonitor.admin_set_signups(boolean) to authenticated;

-- Short text only, so one home can't fill the shared database with long values.
do $$
declare c record;
begin
  for c in select * from (values
    ('children', 'children_name_len', 'length(name) <= 40'),
    ('children', 'children_offline_size', 'offline is null or length(offline::text) <= 1000'),
    ('devices', 'devices_name_len', 'length(name) <= 60'),
    ('categories', 'categories_color_len', 'length(color) <= 20')) v(t, n, expr) loop
    execute format('alter table childmonitor.%I drop constraint if exists %I', c.t, c.n);
    execute format('alter table childmonitor.%I add constraint %I check (%s)', c.t, c.n, c.expr);
  end loop;
end $$;

-- ===== Activity log: who changed what in a home, plus laptop milestones. Never what children do. =====
-- Written only by the triggers and functions below; parents read their own home's log, nobody edits it.
create table if not exists childmonitor.activity (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  home_id uuid references childmonitor.homes(id) on delete cascade, -- null: operator-level (home deleted, sign-ups)
  actor uuid,        -- the signed-in account; null for laptops
  actor_name text,   -- kept at write time, so it survives the account (the profile name, which its owner can edit)
  kind text not null,
  subject text,      -- the child, laptop, category or site; never shown to the operator
  detail jsonb
);
alter table childmonitor.activity add column if not exists actor_email text; -- the account email: what identifies the actor
create index if not exists activity_home_id on childmonitor.activity (home_id, id desc);
alter table childmonitor.activity enable row level security;
revoke all on childmonitor.activity from public, anon, authenticated;
grant select on childmonitor.activity to authenticated;
drop policy if exists activity_home on childmonitor.activity;
create policy activity_home on childmonitor.activity for select to authenticated using (home_id = (select childmonitor.my_home()));

create or replace function childmonitor.log_activity(home uuid, what text, subj text, info jsonb default null, laptop boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare who uuid := case when laptop then null else auth.uid() end;
begin
  -- inside a home's own deletion its rows are going away too
  if home is not null and not exists (select 1 from childmonitor.homes where id = home) then return; end if;
  insert into childmonitor.activity(home_id, actor, actor_name, actor_email, kind, subject, detail)
  select home, who, left(coalesce(u.raw_user_meta_data->>'full_name', u.email::text), 60), u.email::text, what, left(subj, 200), info
    from (select 1) one left join auth.users u on u.id = who;
end $$;

create or replace function childmonitor.member_label(member uuid) returns text
language sql stable security definer set search_path = '' as $$
  select u.email::text from auth.users u where u.id = member
$$;

-- Older versions trimmed on every insert; size is now kept in apply_retention.
drop trigger if exists keep_newest on childmonitor.activity;
drop function if exists childmonitor.trim_activity();

create or replace function childmonitor.log_homes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then perform childmonitor.log_activity(new.id, 'home_created', new.name);
  else perform childmonitor.log_activity(null, 'home_deleted', old.name); end if;
  return null;
end $$;

create or replace function childmonitor.log_members() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' and new.role = 'parent' then
    perform childmonitor.log_activity(new.home_id, 'parent_joined', childmonitor.member_label(new.user_id));
  elsif tg_op = 'DELETE' then
    perform childmonitor.log_activity(old.home_id, 'parent_removed', childmonitor.member_label(old.user_id));
  end if;
  return null;
end $$;

create or replace function childmonitor.log_invites() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then perform childmonitor.log_activity(new.home_id, 'invite_made', null);
  elsif old.used_at is null then perform childmonitor.log_activity(old.home_id, 'invite_revoked', null); end if;
  return null;
end $$;

create or replace function childmonitor.log_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then perform childmonitor.log_activity(new.home_id, 'child_added', new.name);
  elsif tg_op = 'DELETE' then perform childmonitor.log_activity(old.home_id, 'child_removed', old.name);
  else
    if new.name is distinct from old.name then
      perform childmonitor.log_activity(new.home_id, 'child_renamed', new.name, jsonb_build_object('from', old.name)); end if;
    if new.offline is distinct from old.offline then
      perform childmonitor.log_activity(new.home_id, 'schedule_changed', new.name); end if;
  end if;
  return null;
end $$;

create or replace function childmonitor.log_devices() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then perform childmonitor.log_activity(new.home_id, 'laptop_added', new.name); return null; end if;
  if tg_op = 'DELETE' then perform childmonitor.log_activity(old.home_id, 'laptop_removed', old.name); return null; end if;
  if new.name is distinct from old.name then
    perform childmonitor.log_activity(new.home_id, 'laptop_renamed', new.name, jsonb_build_object('from', old.name)); end if;
  if new.token_hash is distinct from old.token_hash then
    perform childmonitor.log_activity(new.home_id, 'laptop_reset', new.name); end if;
  if old.last_seen_at is null and new.last_seen_at is not null then
    perform childmonitor.log_activity(new.home_id, 'laptop_connected', new.name, null, true); end if;
  if old.agent_version is not null and new.agent_version is distinct from old.agent_version then
    perform childmonitor.log_activity(new.home_id, 'laptop_updated', new.name,
      jsonb_build_object('from', old.agent_version, 'to', new.agent_version), true); end if;
  return null;
end $$;

create or replace function childmonitor.log_limits() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r childmonitor.time_limits; subj text;
begin
  if tg_op = 'DELETE' then r := old; else r := new; end if;
  select c.name || ' · ' || coalesce(r.app, r.category) into subj from childmonitor.children c where c.id = r.child_id;
  if subj is null then return null; end if; -- the child is being removed
  if tg_op = 'INSERT' then
    perform childmonitor.log_activity(r.home_id, 'limit_added', subj, jsonb_build_object('to', r.minutes));
  elsif tg_op = 'DELETE' then
    perform childmonitor.log_activity(r.home_id, 'limit_removed', subj);
  else
    if new.minutes <> old.minutes then
      perform childmonitor.log_activity(r.home_id, 'limit_changed', subj, jsonb_build_object('from', old.minutes, 'to', new.minutes)); end if;
    if (new.extra_minutes, new.extra_on) is distinct from (old.extra_minutes, old.extra_on) then
      perform childmonitor.log_activity(r.home_id, 'limit_extended', subj, jsonb_build_object('to', new.extra_minutes)); end if;
  end if;
  return null;
end $$;

create or replace function childmonitor.log_categories() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('childmonitor.copying', true) = 'on' then return null; end if;
  if tg_op = 'INSERT' then perform childmonitor.log_activity(new.home_id, 'category_added', new.name);
  elsif tg_op = 'DELETE' then perform childmonitor.log_activity(old.home_id, 'category_removed', old.name);
  elsif new.name is distinct from old.name then
    perform childmonitor.log_activity(new.home_id, 'category_renamed', new.name, jsonb_build_object('from', old.name)); end if;
  return null;
end $$;

-- A site or app put in a category or taken out; one entry per statement, so a bulk change is one entry.
-- Changes that only follow a category rename or removal aren't logged.
create or replace function childmonitor.log_site_batch(h uuid, what text, n bigint, one text, cat text, ncats bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if n = 1 then perform childmonitor.log_activity(h, what, one, jsonb_build_object('category', cat));
  else perform childmonitor.log_activity(h, what, null, jsonb_build_object('count', n, 'category', case when ncats = 1 then cat end)); end if;
end $$;

create or replace function childmonitor.log_sites() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  if current_setting('childmonitor.copying', true) = 'on' then return null; end if;
  if tg_op = 'INSERT' then
    for r in select home_id h, count(*) n, min(pattern) p, min(category) c, count(distinct category) nc from new_rows group by home_id loop
      perform childmonitor.log_site_batch(r.h, 'site_categorized', r.n, r.p, r.c, r.nc); end loop;
  elsif tg_op = 'UPDATE' then
    for r in select n.home_id h, count(*) n, min(n.pattern) p, min(n.category) c, count(distinct n.category) nc
               from new_rows n join old_rows o on o.home_id = n.home_id and o.kind = n.kind and o.pattern = n.pattern
              where n.category is distinct from o.category
                and exists (select 1 from childmonitor.categories k where k.home_id = o.home_id and k.name = o.category)
              group by n.home_id loop
      perform childmonitor.log_site_batch(r.h, 'site_categorized', r.n, r.p, r.c, r.nc); end loop;
  else
    for r in select o.home_id h, count(*) n, min(o.pattern) p, min(o.category) c, count(distinct o.category) nc from old_rows o
              where exists (select 1 from childmonitor.categories k where k.home_id = o.home_id and k.name = o.category)
              group by o.home_id loop
      perform childmonitor.log_site_batch(r.h, 'site_uncategorized', r.n, r.p, r.c, r.nc); end loop;
  end if;
  return null;
end $$;

create or replace function childmonitor.log_diagnostics() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform childmonitor.log_activity(new.home_id, 'diagnostics_sent', null);
  return null;
end $$;

do $$
declare c record; ev text;
begin
  for c in select * from (values
    ('homes', 'log_homes', 'insert or delete'),
    ('home_members', 'log_members', 'insert or delete'),
    ('invites', 'log_invites', 'insert or delete'),
    ('children', 'log_children', 'insert or delete or update of name, offline'),
    ('devices', 'log_devices', 'insert or delete or update of name, token_hash, last_seen_at, agent_version'),
    ('time_limits', 'log_limits', 'insert or delete or update of minutes, extra_minutes, extra_on'),
    ('categories', 'log_categories', 'insert or delete or update of name'),
    ('diagnostics', 'log_diagnostics', 'insert')) v(t, f, ev) loop
    execute format('drop trigger if exists log on childmonitor.%I', c.t);
    execute format('create trigger log after %s on childmonitor.%I for each row execute function childmonitor.%I()', c.ev, c.t, c.f);
    execute format('revoke all on function childmonitor.%I() from public, anon, authenticated', c.f);
  end loop;
  revoke all on function childmonitor.log_activity(uuid, text, text, jsonb, boolean) from public, anon, authenticated;
  revoke all on function childmonitor.member_label(uuid) from public, anon, authenticated;
  revoke all on function childmonitor.log_sites() from public, anon, authenticated;
  revoke all on function childmonitor.log_site_batch(uuid, text, bigint, text, text, bigint) from public, anon, authenticated;
  drop trigger if exists log on childmonitor.site_categories;
  foreach ev in array array['insert', 'update', 'delete'] loop
    execute format('drop trigger if exists %I on childmonitor.site_categories', 'log_' || ev);
    execute format('create trigger %I after %s on childmonitor.site_categories referencing %s for each statement execute function childmonitor.log_sites()',
      'log_' || ev, ev, case ev when 'insert' then 'new table as new_rows' when 'delete' then 'old table as old_rows'
                              else 'old table as old_rows new table as new_rows' end);
  end loop;
  -- Laptops' connection and version are written only by ingest, the token only by create_device / reset_device_token.
  revoke insert, update on childmonitor.devices from authenticated;
  grant update (name, child_id) on childmonitor.devices to authenticated;
end $$;

drop function if exists childmonitor.admin_activity(bigint, int); -- its columns changed during development
-- Super admin feed: every home's activity, without subjects or details (only a deleted home's name).
create or replace function childmonitor.admin_activity(before bigint default null, lim int default 50)
returns table(id bigint, at timestamptz, home text, actor_name text, actor_email text, kind text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  return query
  select a.id, a.at, coalesce(h.name, case when a.kind = 'home_deleted' then a.subject end), a.actor_name, a.actor_email, a.kind
    from childmonitor.activity a left join childmonitor.homes h on h.id = a.home_id
   where before is null or a.id < before
   order by a.id desc
   limit greatest(1, least(lim, 200));
end $$;
revoke all on function childmonitor.admin_activity(bigint, int) from public, anon;
grant execute on function childmonitor.admin_activity(bigint, int) to authenticated;

commit;
