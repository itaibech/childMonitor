begin;
select plan(149);

-- Parents: A (home A), B (home B), C/D/E (invites). Act as one with: set local role authenticated + request.jwt.claims.
\set UA '{"sub":"a0000000-0000-0000-0000-00000000000a","email":"a@x.test","app_metadata":{"provider":"google"}}'
\set UB '{"sub":"b0000000-0000-0000-0000-00000000000b","email":"b@x.test","app_metadata":{"provider":"google"}}'
\set UC '{"sub":"c0000000-0000-0000-0000-00000000000c","email":"c@x.test","app_metadata":{"provider":"google"}}'
\set UD '{"sub":"d0000000-0000-0000-0000-00000000000d","email":"d@x.test","app_metadata":{"provider":"google"}}'
\set UE '{"sub":"e0000000-0000-0000-0000-00000000000e","email":"e@x.test","app_metadata":{"provider":"google"}}'
insert into auth.users(id, email, raw_user_meta_data) values
  ('a0000000-0000-0000-0000-00000000000a', 'a@x.test', '{"full_name":"Ann"}'),
  ('b0000000-0000-0000-0000-00000000000b', 'b@x.test', '{"full_name":"Ben"}'),
  ('c0000000-0000-0000-0000-00000000000c', 'c@x.test', '{}'),
  ('d0000000-0000-0000-0000-00000000000d', 'd@x.test', '{}'),
  ('e0000000-0000-0000-0000-00000000000e', 'e@x.test', '{}');
set local test.admin = 'off';
select set_config('t.ntmpl', (select count(*)::text from childmonitor.template_site_categories), true);

-- ===== Creating homes =====
update childmonitor.settings set value = 'false' where key = 'signups_open';
set local role anon;
select throws_ok($$ select childmonitor.create_home('x', 'UTC') $$, '42501', null, 'anon cannot create a home');
reset role;
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select throws_ok($$ select childmonitor.create_home('Ann home', 'UTC') $$, 'signups closed');
select throws_ok($$ select count(*) from childmonitor.homes $$, '42501', null, 'parents cannot read homes directly');
reset role;
update childmonitor.settings set value = 'true' where key = 'signups_open';
set local role authenticated;
select throws_ok($$ select childmonitor.create_home('Ann home', 'Not/AZone') $$, 'bad timezone');
select lives_ok($$ select set_config('t.ha', childmonitor.create_home('Ann home', 'Asia/Jerusalem')::text, true) $$, 'a signed-in parent can create a home');
select is((select name || ' ' || timezone || ' ' || role from childmonitor.my_home_info()), 'Ann home Asia/Jerusalem owner', 'creator is the owner');
select throws_ok($$ select childmonitor.create_home('Second', 'UTC') $$, 'already in a home');
select is((select count(*)::int from childmonitor.categories), 11, 'a new home gets the default categories');
select is((select count(*)::int from childmonitor.site_categories), current_setting('t.ntmpl')::int, 'a new home gets the built-in list');
insert into childmonitor.children(id, name, color) values ('00000000-0000-0000-0000-000000000001', 'Noa', '#e66');
select lives_ok($$ select set_config('t.tok', childmonitor.create_device('00000000-0000-0000-0000-000000000001', 'Noa laptop'), true) $$, 'parent can create a device');
select set_config('request.jwt.claims', :'UB', true);
select set_config('t.hb', childmonitor.create_home('Ben home', 'UTC')::text, true);
insert into childmonitor.children(id, name, color) values ('00000000-0000-0000-0000-000000000002', 'Dan', '#66e');
select throws_ok($$ select childmonitor.create_device('00000000-0000-0000-0000-000000000001', 'x') $$, 'forbidden');
reset role;

-- ===== Laptop upload (anon, token only) =====
set local role anon;
select throws_ok($$ select childmonitor.create_device('00000000-0000-0000-0000-000000000001','x') $$, '42501', null, 'anon cannot call create_device');
select throws_ok($$ select childmonitor.ingest('nope','{}'::jsonb) $$, 'invalid token');
select is((childmonitor.ingest(current_setting('t.tok'), '{"agent_version":"0.1.0","app_sessions":[{"id":"10000000-0000-0000-0000-000000000001","win_user":"PC\\noa","process":"a.exe","exe_path":"C:\\a.exe","title":"A","started_at":"2026-11-18T10:00:00Z","ended_at":"2026-11-18T10:01:00Z"}]}'::jsonb))->>'accepted', '1', 'ingest accepts a row');
select childmonitor.ingest(current_setting('t.tok'), '{"app_sessions":[{"id":"10000000-0000-0000-0000-000000000001","win_user":"PC\\noa","process":"a.exe","exe_path":"C:\\a.exe","title":"A2","started_at":"2026-11-18T10:00:00Z","ended_at":"2026-11-18T10:09:00Z"}]}'::jsonb);
select throws_ok($$ select count(*) from childmonitor.app_sessions $$, '42501', null, 'anon cannot read tables');
select childmonitor.ingest(current_setting('t.tok'), jsonb_build_object('web_sessions', jsonb_build_array(jsonb_build_object(
  'id','20000000-0000-0000-0000-000000000001','win_user','PC\noa','browser','chrome',
  'url','https://www.youtube.com/watch?v=x','title',repeat('t',400),
  'started_at','2026-11-18T10:00:00Z','ended_at','2026-11-18T10:01:00Z'))));
select ok(childmonitor.ingest(current_setting('t.tok'), '{}'::jsonb) ? 'supervised_sids', 'empty batch returns supervised_sids');
select is((childmonitor.ingest(current_setting('t.tok'), '{"users":[{"sid":"S-1-5-21-1-1001","win_user":"PC\\noa","is_admin":false},{"sid":"S-1-5-21-1-500","win_user":"PC\\dad","is_admin":true}]}'::jsonb))->'supervised_sids', '["S-1-5-21-1-1001"]'::jsonb, 'new accounts: supervised = not is_admin');
reset role;
select is((select count(*)::int from childmonitor.app_sessions where home_id = current_setting('t.ha')::uuid), 1, 'uploaded rows belong to the laptop''s home');

-- ===== Each home sees only itself =====
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select is((select count(*)::int from childmonitor.app_sessions), 1, 'parent sees own app_sessions');
select is((select count(*)::int from childmonitor.devices), 1, 'parent sees own devices');
select lives_ok($$ update childmonitor.device_users set supervised = (sid = 'S-1-5-21-1-500') $$, 'parent can update device_users');
select is((select count(*)::int from childmonitor.device_users where supervised), 1, 'parent update took effect');
select set_config('request.jwt.claims', :'UB', true);
select is((select count(*)::int from childmonitor.devices) + (select count(*)::int from childmonitor.app_sessions), 0, 'other home sees no devices or sessions');
with u as (update childmonitor.device_users set supervised = true returning 1) select is((select count(*)::int from u), 0, 'other home update affects 0 rows');
select throws_ok($$ truncate childmonitor.app_sessions $$, '42501', null, 'authenticated cannot truncate');
select is((select count(*)::int from childmonitor.children), 1, 'other home sees only its own child');
with u as (update childmonitor.children set name = 'x' where id = '00000000-0000-0000-0000-000000000001' returning 1) select is((select count(*)::int from u), 0, 'other home cannot rename a child');
select throws_ok($$ insert into childmonitor.time_limits(child_id, app, minutes) values ('00000000-0000-0000-0000-000000000001', 'a.exe', 10) $$, '23503', null, 'other home cannot add a limit on a child it doesn''t own');
select throws_ok(format('insert into childmonitor.children(name, home_id) values (%L, %L)', 'Sneak', current_setting('t.ha')), '42501', null, 'other home cannot add a child to a home it isn''t in');
delete from childmonitor.categories;
reset role;
select is((select count(*)::int from childmonitor.categories where home_id = current_setting('t.ha')::uuid), 11, 'another home deleting its categories leaves these alone');
select set_config('t.dev', (select id::text from childmonitor.devices where home_id = current_setting('t.ha')::uuid), true);
set local role authenticated;
select set_config('request.jwt.claims', :'UB', true);
select throws_ok(format('select childmonitor.reset_device_token(%L)', current_setting('t.dev')), 'forbidden');
reset role;
set local role anon;
select is((childmonitor.ingest(current_setting('t.tok'), '{"users":[{"sid":"S-1-5-21-1-1001","win_user":"PC\\noa","is_admin":false},{"sid":"S-1-5-21-1-500","win_user":"PC\\dad","is_admin":true}]}'::jsonb))->'supervised_sids', '["S-1-5-21-1-500"]'::jsonb, 're-reporting users keeps supervised flag');
select throws_ok($$ update childmonitor.device_users set supervised = true $$, '42501', null, 'anon cannot update device_users');
reset role;

-- reset_device_token invalidates the old token
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select lives_ok(format('select set_config(%L, childmonitor.reset_device_token(%L), true)', 't.tok2', current_setting('t.dev')), 'parent can reset token');
reset role;
set local role anon;
select throws_ok($$ select childmonitor.ingest(current_setting('t.tok'),'{}'::jsonb) $$, 'invalid token');
select is((childmonitor.ingest(current_setting('t.tok2'),'{}'::jsonb))->>'ok', 'true', 'new token works');
select throws_ok($$ select childmonitor.ingest('zz\x','{}'::jsonb) $$, 'invalid token');
reset role;

select is((select count(*)::int from childmonitor.app_sessions), 1, 'no duplicate on re-send');
select is((select ended_at from childmonitor.app_sessions), '2026-11-18T10:09:00Z'::timestamptz, 'ended_at extended');
select is((select length(title) from childmonitor.app_sessions), 2, 'title updated');
select isnt((select last_seen_at from childmonitor.devices where id = current_setting('t.dev')::uuid), null, 'last_seen_at set');
select is((select length(title)::text || ' ' || domain from childmonitor.web_sessions), '300 www.youtube.com', 'web title truncated, domain derived');

-- retention: at most once per hour, for ALL devices (not only the ingesting one)
insert into childmonitor.devices(id, child_id, home_id, name, token_hash)
values ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-000000000001', current_setting('t.ha')::uuid, 'other laptop', 'h-other');
insert into childmonitor.app_sessions(id, device_id, home_id, started_at, ended_at)
values ('30000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', current_setting('t.ha')::uuid, now() - interval '91 days', now() - interval '91 days');
insert into childmonitor.device_events(id, device_id, home_id, kind, at)
values ('30000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', current_setting('t.ha')::uuid, 'heartbeat', now() - interval '91 days');
update childmonitor.meta set value = now() - interval '2 hours' where key = 'retention_at';
set local role anon;
select childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb);
reset role;
select is((select count(*)::int from childmonitor.app_sessions where device_id = '00000000-0000-0000-0000-0000000000d2')
        + (select count(*)::int from childmonitor.device_events where device_id = '00000000-0000-0000-0000-0000000000d2'),
          0, 'retention deletes old rows of other devices');
insert into childmonitor.app_sessions(id, device_id, home_id, started_at, ended_at)
values ('30000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-0000000000d2', current_setting('t.ha')::uuid, now() - interval '91 days', now() - interval '91 days');
set local role anon;
select childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb);
reset role;
select is((select count(*)::int from childmonitor.app_sessions where id = '30000000-0000-0000-0000-000000000003'), 1,
          'retention runs at most once per hour');
update childmonitor.meta set value = now() - interval '61 minutes' where key = 'retention_at';
set local role anon;
select childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb);
select throws_ok($$ select * from childmonitor.meta $$, '42501', null, 'anon cannot read meta');
reset role;
select is((select count(*)::int from childmonitor.app_sessions where id = '30000000-0000-0000-0000-000000000003'), 0,
          'retention runs again after an hour');

-- client download bucket: private, admin uploads
select is((select public from storage.buckets where id = 'childmonitor-client'), false, 'client bucket is private');
insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'ChildMonitor.zip');
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select throws_ok($$ insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'x.zip') $$, '42501', null,
                 'parents cannot upload client files');
set local test.admin = 'on';
select lives_ok($$ insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'y.zip') $$, 'admin can upload client files');
set local test.admin = 'off';
reset role;

-- offline schedule goes back to the laptop
update childmonitor.children set offline = '{"enabled":true}' where id = '00000000-0000-0000-0000-000000000001';
set local role anon;
select is((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'offline', '{"enabled":true}'::jsonb, 'ingest returns the child''s offline schedule');
reset role;

-- categories: renames carry the sites along, per home; the queue lists only unknown sites and apps
insert into childmonitor.web_sessions(id, device_id, home_id, win_user, browser, url, domain, title, started_at, ended_at) values
  ('40000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', current_setting('t.ha')::uuid, 'u', 'chrome', 'https://www.ynet.co.il/x', 'www.ynet.co.il', '', now() - interval '1 hour', now() - interval '50 minutes'),
  ('40000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', current_setting('t.ha')::uuid, 'u', 'chrome', 'https://odd.example/x', 'odd.example', '', now() - interval '1 hour', now() - interval '40 minutes');
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select is((select array_agg(name order by name) from childmonitor.uncategorized(now() - interval '1 day') where kind = 'site'),
          array['odd.example'], 'queue lists unknown sites only (subdomains of known sites are covered)');
update childmonitor.categories set name = 'Headlines' where name = 'News';
select is((select category from childmonitor.site_categories where kind = 'site' and pattern = 'ynet.co.il'), 'Headlines', 'renaming a category keeps its sites');
select set_config('request.jwt.claims', :'UB', true);
select is((select count(*)::int from childmonitor.uncategorized(now() - interval '1 day')), 0, 'other home''s queue is empty');
select is((select count(*)::int from childmonitor.site_categories where home_id = current_setting('t.ha')::uuid), 0, 'other home cannot read these site categories');
select throws_ok(format('insert into childmonitor.site_categories(home_id, kind, pattern, category) values (%L, %L, %L, %L)', current_setting('t.ha'), 'site', 'x.com', 'Games'), '42501', null,
                 'other home cannot set these categories');
reset role;

-- time limits: the laptop gets each limit with today's extension and the exe names it covers
insert into childmonitor.time_limits(id, child_id, home_id, app, category, minutes) values
  ('50000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', current_setting('t.ha')::uuid, 'robloxplayerbeta.exe', null, 120),
  ('50000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', current_setting('t.ha')::uuid, null, 'Games', 60);
insert into childmonitor.site_categories(home_id, kind, pattern, category) values (current_setting('t.ha')::uuid, 'app', 'zzgame.exe', 'Games');
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000001', 30);
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000001', 15);
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000002', -10);
select set_config('request.jwt.claims', :'UB', true);
select is((select count(*)::int from childmonitor.time_limits), 0, 'other home cannot read time limits');
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000001', 600);
reset role;
set local role anon;
select is((select l->'minutes' from jsonb_array_elements((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'limits') l where l->>'name' = 'robloxplayerbeta.exe'),
          '165'::jsonb, 'app limit includes today''s extensions (and not the other home''s attempt)');
select is((select l->'minutes' from jsonb_array_elements((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'limits') l where l->>'name' = 'Games'),
          '60'::jsonb, 'taking time back never goes below the base limit');
select ok((select (l->'apps') ? 'zzgame.exe' from jsonb_array_elements((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'limits') l where l->>'name' = 'Games'),
          'category limit covers the category''s apps');
reset role;
update childmonitor.time_limits set extra_on = current_date - 2 where id = '50000000-0000-0000-0000-000000000001';
select is((select l->'minutes' from jsonb_array_elements(childmonitor.limits_for('00000000-0000-0000-0000-0000000000d2')) l where l->>'name' = 'robloxplayerbeta.exe'),
          '120'::jsonb, 'an old extension has lapsed');

-- child photo: only small inline images
select throws_ok($$ update childmonitor.children set photo = 'javascript:alert(1)' $$, '23514', null, 'photo must be an image data URL');
select lives_ok($$ update childmonitor.children set photo = 'data:image/jpeg;base64,AAAA' $$, 'photo accepts a small image');

-- diagnostics: per home
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ insert into childmonitor.diagnostics(body) values ('report A') $$, 'parent can send diagnostics');
select set_config('request.jwt.claims', :'UB', true);
select lives_ok($$ insert into childmonitor.diagnostics(body) values ('report B') $$, 'other parent can send diagnostics');
select is((select string_agg(body, ',') from childmonitor.diagnostics), 'report B', 'each home reads only its own diagnostics');
select set_config('request.jwt.claims', :'UC', true);
select throws_ok($$ insert into childmonitor.diagnostics(body) values ('x') $$, null, null, 'someone with no home cannot send diagnostics');
select is((select count(*)::int from childmonitor.children) + (select count(*)::int from childmonitor.categories), 0, 'someone with no home sees nothing');
reset role;

-- ===== Home-aware functions, caps, time zones (Task 3) =====
-- B's own 'Games' has an app A doesn't; A's Games limit must not pick it up.
insert into childmonitor.categories(home_id, name) values (current_setting('t.hb')::uuid, 'Games');
insert into childmonitor.site_categories(home_id, kind, pattern, category) values (current_setting('t.hb')::uuid, 'app', 'bonly.exe', 'Games')
  on conflict do nothing;
set local role anon;
select ok(not (select (l->'apps') ? 'bonly.exe' from jsonb_array_elements((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'limits') l where l->>'name' = 'Games'),
          'a category limit covers only its own home''s apps');
select throws_ok(format('select childmonitor.ingest(%L, %L::jsonb)', current_setting('t.tok2'),
  jsonb_build_object('events', (select jsonb_agg(jsonb_build_object('id', gen_random_uuid(), 'kind', 'x', 'at', now())) from generate_series(1, 501)))),
  'batch too large');
select is((childmonitor.ingest(current_setting('t.tok2'),
  jsonb_build_object('events', (select jsonb_agg(jsonb_build_object('id', gen_random_uuid(), 'kind', 'x', 'at', now())) from generate_series(1, 500)))))->>'accepted',
  '500', 'a full 500-row batch is accepted');
reset role;
-- "today" follows the home's time zone (two zones 26 hours apart, so a fixed zone can't pass both)
insert into childmonitor.time_limits(id, child_id, home_id, app, minutes)
values ('50000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-000000000002', current_setting('t.hb')::uuid, 'b.exe', 30);
set local role authenticated;
select set_config('request.jwt.claims', :'UB', true);
reset role; update childmonitor.homes set timezone = 'Pacific/Kiritimati' where id = current_setting('t.hb')::uuid; set local role authenticated;
select childmonitor.extend_limit('50000000-0000-0000-0000-0000000000b1', 10);
reset role;
select is((select extra_on from childmonitor.time_limits where id = '50000000-0000-0000-0000-0000000000b1'), (now() at time zone 'Pacific/Kiritimati')::date, 'extra time uses the home''s day (UTC+14)');
update childmonitor.homes set timezone = 'Etc/GMT+12' where id = current_setting('t.hb')::uuid;
set local role authenticated;
select childmonitor.extend_limit('50000000-0000-0000-0000-0000000000b1', 10);
reset role;
select is((select extra_on from childmonitor.time_limits where id = '50000000-0000-0000-0000-0000000000b1'), (now() at time zone 'Etc/GMT+12')::date, 'extra time uses the home''s day (UTC-12)');
-- caps per home
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ insert into childmonitor.children(name) select 'kid ' || i from generate_series(1, 9) i $$, 'a home can have 10 children');
select throws_ok($$ insert into childmonitor.children(name) values ('eleventh') $$, 'limit reached: children');
insert into childmonitor.diagnostics(body) select 'r' || i from generate_series(1, 25) i;
select is((select count(*)::int from childmonitor.diagnostics), 20, 'a home keeps its newest 20 diagnostics');
-- client zip: any parent with a home can download it; nothing else in the bucket
select is((select string_agg(name, ',') from storage.objects where bucket_id = 'childmonitor-client'), 'ChildMonitor.zip', 'a parent can download the client zip only');
select set_config('request.jwt.claims', :'UC', true);
select is((select count(*)::int from storage.objects where bucket_id = 'childmonitor-client'), 0, 'someone with no home cannot download the client');
reset role;

-- Final review: more caps against filling the shared database
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ insert into childmonitor.time_limits(child_id, app, minutes) select '00000000-0000-0000-0000-000000000001', 'x' || i || '.exe', 10 from generate_series(1, 198) i $$, 'a home can have 200 time limits');
select throws_ok($$ insert into childmonitor.time_limits(child_id, app, minutes) values ('00000000-0000-0000-0000-000000000001', 'one-more.exe', 10) $$, 'limit reached: time_limits');
select throws_ok($$ update childmonitor.children set name = repeat('n', 41) where id = '00000000-0000-0000-0000-000000000001' $$, '23514', null, 'child names are short');
select throws_ok($$ update childmonitor.devices set name = repeat('n', 61) $$, '23514', null, 'laptop names are short');
select throws_ok($$ update childmonitor.categories set color = repeat('c', 21) where name = 'School' $$, '23514', null, 'colors are short');
select throws_ok($$ update childmonitor.children set offline = jsonb_build_object('x', repeat('o', 2000)) $$, '23514', null, 'offline settings are small');
reset role;

-- ===== Super admin overview (Task 6): every home, no children's data =====
set local role authenticated;
select set_config('request.jwt.claims', :'UB', true);
select throws_ok($$ select childmonitor.admin_overview() $$, 'forbidden');
select throws_ok($$ select childmonitor.admin_set_signups(false) $$, 'forbidden');
select set_config('request.jwt.claims', :'UE', true);
set local test.admin = 'on';
select is((select count(*)::int from jsonb_array_elements(childmonitor.admin_overview()->'homes') h where h->>'name' in ('Ann home', 'Ben home')), 2, 'super admin sees every home');
select is((select h->>'children' from jsonb_array_elements(childmonitor.admin_overview()->'homes') h where h->>'name' = 'Ann home'), '10', 'children are counted, not listed');
select is((select h->'members'->0->>'email' from jsonb_array_elements(childmonitor.admin_overview()->'homes') h where h->>'name' = 'Ann home'), 'a@x.test', 'super admin sees the parents');
select is((select h->'devices'->0->>'name' from jsonb_array_elements(childmonitor.admin_overview()->'homes') h where h->>'name' = 'Ann home'), 'Noa laptop', 'super admin sees laptop names');
select ok(childmonitor.admin_overview()::text !~ '(Noa"|Dan|a\.exe|youtube|robloxplayerbeta|report)', 'no child names, apps, sites, limits or diagnostics');
select is((select count(*)::int from childmonitor.children) + (select count(*)::int from childmonitor.app_sessions), 0, 'super admin cannot read the tables');
select lives_ok($$ select childmonitor.admin_set_signups(false) $$, 'super admin can close sign-ups');
select is(childmonitor.admin_overview()->'signups_open', 'false'::jsonb, 'overview shows the sign-up switch');
set local test.admin = 'off';
reset role;

-- ===== Invites and members =====
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ select set_config('t.inv', childmonitor.make_invite(), true) $$, 'owner can make an invite');
select set_config('request.jwt.claims', :'UC', true);
select is(childmonitor.redeem_invite(current_setting('t.inv'))::text, current_setting('t.ha'), 'invite joins the home');
select is((select role from childmonitor.my_home_info()), 'parent', 'invited parent has role parent');
select is((select count(*)::int from childmonitor.children), 10, 'invited parent sees the home''s children');
select throws_ok($$ select childmonitor.remove_parent('a0000000-0000-0000-0000-00000000000a') $$, 'forbidden');
select throws_ok($$ select childmonitor.delete_home() $$, 'forbidden');
select throws_ok($$ select childmonitor.make_invite() $$, 'forbidden', 'only the owner makes invites');
select set_config('request.jwt.claims', :'UB', true);
select throws_ok(format('select childmonitor.redeem_invite(%L)', current_setting('t.inv')), 'already in a home');
select set_config('request.jwt.claims', :'UD', true);
select throws_ok(format('select childmonitor.redeem_invite(%L)', current_setting('t.inv')), 'invalid invite', 'an invite works once');
select is(childmonitor.my_home(), null, 'outsider has no home');
select is((select count(*)::int from childmonitor.list_members()), 0, 'outsider sees no members');
select set_config('request.jwt.claims', :'UA', true);
select is((select string_agg(coalesce(name, '-') || ' ' || email || ' ' || role, ', ' order by role, email) from childmonitor.list_members()),
          'Ann a@x.test owner, - c@x.test parent', 'owner sees the members');
select set_config('t.inv2', childmonitor.make_invite(), true);
select set_config('t.inv3', childmonitor.make_invite(), true);
select throws_ok($$ select childmonitor.make_invite() $$, 'home is full');
select is((select count(*)::int from childmonitor.list_invites()), 2, 'open invites are listed');
select lives_ok($$ select childmonitor.revoke_invite((select id from childmonitor.list_invites() order by id limit 1)) $$, 'owner can revoke an invite');
reset role;
update childmonitor.invites set expires_at = now() - interval '1 minute' where used_at is null;
set local role authenticated;
select set_config('request.jwt.claims', :'UE', true);
select throws_ok(format('select childmonitor.redeem_invite(%L)', current_setting('t.inv3')), 'invalid invite', 'an expired invite fails');
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ select childmonitor.remove_parent('c0000000-0000-0000-0000-00000000000c') $$, 'owner can remove a parent');
select throws_ok($$ select childmonitor.remove_parent('a0000000-0000-0000-0000-00000000000a') $$, 'unknown member');
select set_config('request.jwt.claims', :'UC', true);
select is(childmonitor.my_home(), null, 'a removed parent has no home');
select set_config('request.jwt.claims', :'UB', true);
select lives_ok($$ select childmonitor.delete_home() $$, 'owner can delete the home');
reset role;
select is((select count(*)::int from childmonitor.children where home_id = current_setting('t.hb')::uuid)
        + (select count(*)::int from childmonitor.categories where home_id = current_setting('t.hb')::uuid)
        + (select count(*)::int from childmonitor.diagnostics where home_id = current_setting('t.hb')::uuid), 0, 'deleting a home deletes everything in it');
select is((select count(*)::int from childmonitor.children where home_id = current_setting('t.ha')::uuid), 10, 'other homes are untouched');

-- ===== Activity log =====
-- Everything above ran in this transaction, so its activity is already logged.
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select ok((select array_agg(distinct kind) from childmonitor.activity)
          @> array['home_created', 'child_added', 'laptop_added', 'laptop_connected', 'laptop_reset', 'invite_made',
                   'invite_revoked', 'parent_joined', 'parent_removed', 'diagnostics_sent', 'limit_extended'],
          'the home log has account and laptop events');
select is((select actor_name || ' ' || subject from childmonitor.activity where kind = 'child_added' and subject = 'Noa'), 'Ann Noa', 'entries name who did it and to what');
select is((select count(*)::int from childmonitor.activity where kind = 'laptop_connected' and actor is null and subject = 'Noa laptop'), 1, 'laptop events have no actor');
select is((select count(*)::int from childmonitor.activity where kind = 'parent_joined' and subject = 'c@x.test'), 1, 'a joining parent is logged by email when they have no name');
select is((select count(*)::int from childmonitor.activity where home_id is distinct from current_setting('t.ha')::uuid), 0, 'a home reads only its own log');
select is((select count(*)::int from childmonitor.activity where kind = 'category_added'), 0, 'setting up default categories is not logged');
select throws_ok($$ insert into childmonitor.activity(home_id, kind) values (childmonitor.my_home(), 'x') $$, '42501', null, 'parents cannot write the log');
select throws_ok($$ delete from childmonitor.activity $$, '42501', null, 'parents cannot delete the log');
select throws_ok($$ update childmonitor.activity set kind = 'x' $$, '42501', null, 'parents cannot edit the log');
select throws_ok($$ update childmonitor.devices set last_seen_at = null $$, '42501', null, 'parents cannot fake a laptop connecting');
select throws_ok($$ update childmonitor.devices set agent_version = '9.9' $$, '42501', null, 'parents cannot fake a client update');
select throws_ok($$ insert into childmonitor.devices(child_id, name, token_hash) values ('00000000-0000-0000-0000-000000000001', 'x', 'h') $$, '42501', null, 'parents add laptops only through create_device');
select lives_ok($$ update childmonitor.devices set name = 'Noa laptop' where name = 'Noa laptop' $$, 'parents can still rename a laptop');
select is((select actor_email from childmonitor.activity where kind = 'child_added' and subject = 'Noa'), 'a@x.test', 'entries keep the account email, which the parent cannot change');
insert into childmonitor.site_categories(kind, pattern, category) values ('site', 'zzbulk1.example', 'Games'), ('site', 'zzbulk2.example', 'Games'), ('site', 'zzbulk3.example', 'Games');
select is((select detail->>'count' from childmonitor.activity where kind = 'site_categorized' and detail->>'count' is not null), '3', 'a bulk change is one entry');
delete from childmonitor.time_limits where id = (select id from childmonitor.time_limits where id::text not like '50000000%' limit 1); -- under the cap
select set_config('t.act0', (select max(id)::text from childmonitor.activity), true);
update childmonitor.children set name = 'Noa B' where id = '00000000-0000-0000-0000-000000000001';
update childmonitor.children set offline = '{"enabled":false}' where id = '00000000-0000-0000-0000-000000000001';
insert into childmonitor.categories(name, color, position) values ('Chess', '#123456', 50);
update childmonitor.categories set name = 'Board games' where name = 'Chess';
insert into childmonitor.site_categories(kind, pattern, category) values ('site', 'zzchess.example', 'Board games');
insert into childmonitor.time_limits(id, child_id, app, minutes) values ('50000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-000000000001', 'chess.exe', 30);
update childmonitor.time_limits set minutes = 45 where id = '50000000-0000-0000-0000-0000000000a1';
delete from childmonitor.time_limits where id = '50000000-0000-0000-0000-0000000000a1';
delete from childmonitor.categories where name = 'Board games';
select is((select detail->>'from' from childmonitor.activity where kind = 'child_renamed' and subject = 'Noa B'), 'Noa', 'a rename keeps the old name');
select is((select count(*)::int from childmonitor.activity where kind = 'schedule_changed' and subject = 'Noa B'), 1, 'offline schedule changes are logged');
select is((select string_agg(kind || ':' || subject, ',' order by id) from childmonitor.activity where id > current_setting('t.act0')::bigint and (kind like 'category%' or kind like 'site%')),
          'category_added:Chess,category_renamed:Board games,site_categorized:zzchess.example,category_removed:Board games', 'category changes are logged');
select is((select string_agg(kind || ':' || subject || ':' || coalesce(detail->>'from', '') || '>' || coalesce(detail->>'to', ''), ',' order by id)
             from childmonitor.activity where subject like '%chess.exe'),
          'limit_added:Noa B · chess.exe:>30,limit_changed:Noa B · chess.exe:30>45,limit_removed:Noa B · chess.exe:>', 'limit changes are logged with minutes');
reset role;
set local role anon;
select childmonitor.ingest(current_setting('t.tok2'), '{"agent_version":"9.9.9"}'::jsonb);
reset role;
select is((select count(*)::int from childmonitor.activity where kind = 'laptop_updated' and detail->>'to' = '9.9.9'), 1, 'a client update is logged');
select is((select count(*)::int from childmonitor.activity where home_id = current_setting('t.hb')::uuid), 0, 'a deleted home''s log goes with it');
select is((select count(*)::int from childmonitor.activity where kind = 'home_deleted' and home_id is null and subject = 'Ben home'), 1, 'deleting a home is logged for the operator');
-- super admin feed: every home, never the subject
set local role authenticated;
select set_config('request.jwt.claims', :'UA', true);
select throws_ok($$ select * from childmonitor.admin_activity() $$, 'forbidden');
set local test.admin = 'on';
select ok((select count(*) from childmonitor.admin_activity(null, 200) where home = 'Ann home' and kind = 'category_added') > 0, 'super admin sees activity in every home');
select is((select home from childmonitor.admin_activity(null, 200) where kind = 'home_deleted'), 'Ben home', 'super admin sees which home was deleted');
select is((select count(*)::int from childmonitor.admin_activity(null, 200) where kind = 'signups_closed'), 1, 'sign-up changes are logged');
select ok((select string_agg(row_to_json(x)::text, '') from childmonitor.admin_activity(null, 200) x) !~ '(Noa|Dan|chess|lichess|Chess|laptop")', 'the feed never shows children, laptops, apps or sites');
select is((select count(*)::int from childmonitor.admin_activity((select max(id) from childmonitor.activity), 3)), 3, 'the feed pages by id');
set local test.admin = 'off';
reset role;
-- size: newest 5000 per home, 180 days
insert into childmonitor.activity(home_id, kind) select current_setting('t.ha')::uuid, 'filler' from generate_series(1, 20100);
insert into childmonitor.activity(home_id, kind, at) values (current_setting('t.ha')::uuid, 'ancient', now() - interval '181 days');
update childmonitor.meta set value = now() - interval '2 hours' where key = 'retention_at';
select childmonitor.apply_retention();
select is((select count(*)::int from childmonitor.activity where kind = 'ancient'), 0, 'entries older than 180 days are deleted');
select is((select count(*)::int from childmonitor.activity where home_id = current_setting('t.ha')::uuid), 20000, 'a home keeps at most its newest 20000 entries');

-- release security: laptop uploads are rate limited, version strings are cut
update childmonitor.devices set ingest_calls = 120, ingest_window = now() - interval '9 minutes'
 where token_hash = childmonitor.token_hash(current_setting('t.tok2'));
set local role anon;
select throws_ok(format('select childmonitor.ingest(%L, %L::jsonb)', current_setting('t.tok2'), '{}'),
                 'PT429', 'rate limited', 'a laptop over 120 uploads in 10 minutes gets HTTP 429');
reset role;
update childmonitor.devices set ingest_window = now() - interval '11 minutes'
 where token_hash = childmonitor.token_hash(current_setting('t.tok2'));
set local role anon;
select is((childmonitor.ingest(current_setting('t.tok2'), jsonb_build_object('agent_version', repeat('v', 100))))->>'ok', 'true', 'a new 10-minute window lets it upload again');
reset role;
select is((select ingest_calls from childmonitor.devices where token_hash = childmonitor.token_hash(current_setting('t.tok2'))), 1, 'the count starts over in the new window');
select is((select length(agent_version) from childmonitor.devices where token_hash = childmonitor.token_hash(current_setting('t.tok2'))), 32, 'the client version is cut to 32 characters');

select * from finish();
rollback;
