begin;
select plan(73);

-- as admin
set local test.admin = 'on';
insert into childmonitor.children(id,name,color) values ('00000000-0000-0000-0000-000000000001','Noa','#e66');
select lives_ok($$ select set_config('t.tok', childmonitor.create_device('00000000-0000-0000-0000-000000000001','Noa laptop'), true) $$, 'admin can create device');

-- non-admin authenticated user is refused by the function itself
set local test.admin = 'off';
set local role authenticated;
select throws_ok($$ select childmonitor.create_device('00000000-0000-0000-0000-000000000001','x') $$, 'forbidden');
reset role;

-- as anon: no execute permission at all
set local role anon;
select throws_ok($$ select childmonitor.create_device('00000000-0000-0000-0000-000000000001','x') $$, '42501', null, 'anon cannot call create_device');
select throws_ok($$ select childmonitor.ingest('nope','{}'::jsonb) $$, 'invalid token');
select is((childmonitor.ingest(current_setting('t.tok'), '{"agent_version":"0.1.0","app_sessions":[{"id":"10000000-0000-0000-0000-000000000001","win_user":"PC\\noa","process":"a.exe","exe_path":"C:\\a.exe","title":"A","started_at":"2026-11-18T10:00:00Z","ended_at":"2026-11-18T10:01:00Z"}]}'::jsonb))->>'accepted', '1', 'ingest accepts a row');
-- ingest is idempotent and extends ended_at
select childmonitor.ingest(current_setting('t.tok'), '{"app_sessions":[{"id":"10000000-0000-0000-0000-000000000001","win_user":"PC\\noa","process":"a.exe","exe_path":"C:\\a.exe","title":"A2","started_at":"2026-11-18T10:00:00Z","ended_at":"2026-11-18T10:09:00Z"}]}'::jsonb);
select throws_ok($$ select count(*) from childmonitor.app_sessions $$, '42501', null, 'anon cannot read tables');

-- web row: title truncated, domain derived
select childmonitor.ingest(current_setting('t.tok'), jsonb_build_object('web_sessions', jsonb_build_array(jsonb_build_object(
  'id','20000000-0000-0000-0000-000000000001','win_user','PC\noa','browser','chrome',
  'url','https://www.youtube.com/watch?v=x','title',repeat('t',400),
  'started_at','2026-11-18T10:00:00Z','ended_at','2026-11-18T10:01:00Z'))));

select ok(childmonitor.ingest(current_setting('t.tok'), '{}'::jsonb) ? 'supervised_sids', 'empty batch returns supervised_sids');

-- re-reporting users keeps supervised flag
select is((childmonitor.ingest(current_setting('t.tok'), '{"users":[{"sid":"S-1-5-21-1-1001","win_user":"PC\\noa","is_admin":false},{"sid":"S-1-5-21-1-500","win_user":"PC\\dad","is_admin":true}]}'::jsonb))->'supervised_sids', '["S-1-5-21-1-1001"]'::jsonb, 'new accounts: supervised = not is_admin');
reset role;
-- admin RLS exercised as authenticated
set local role authenticated;
set local test.admin = 'on';
select is((select count(*)::int from childmonitor.app_sessions), 1, 'admin sees app_sessions');
select is((select count(*)::int from childmonitor.devices), 1, 'admin sees devices');
select lives_ok($$ update childmonitor.device_users set supervised = (sid = 'S-1-5-21-1-500') $$, 'admin can update device_users');
select is((select count(*)::int from childmonitor.device_users where supervised), 1, 'admin update took effect');
set local test.admin = 'off';
select is((select count(*)::int from childmonitor.devices) + (select count(*)::int from childmonitor.app_sessions), 0, 'non-admin sees no devices or sessions');
with u as (update childmonitor.device_users set supervised = true returning 1) select is((select count(*)::int from u), 0, 'non-admin update affects 0 rows');
select throws_ok($$ truncate childmonitor.app_sessions $$, '42501', null, 'authenticated cannot truncate');
reset role;
set local role anon;
select is((childmonitor.ingest(current_setting('t.tok'), '{"users":[{"sid":"S-1-5-21-1-1001","win_user":"PC\\noa","is_admin":false},{"sid":"S-1-5-21-1-500","win_user":"PC\\dad","is_admin":true}]}'::jsonb))->'supervised_sids', '["S-1-5-21-1-500"]'::jsonb, 're-reporting users keeps supervised flag');
select throws_ok($$ update childmonitor.device_users set supervised = true $$, '42501', null, 'anon cannot update device_users');
reset role;

-- reset_device_token invalidates the old token
set local test.admin = 'on';
select lives_ok($$ select set_config('t.tok2', childmonitor.reset_device_token((select id from childmonitor.devices)), true) $$, 'admin can reset token');
set local test.admin = 'off';
select throws_ok($$ select childmonitor.ingest(current_setting('t.tok'),'{}'::jsonb) $$, 'invalid token');
select is((childmonitor.ingest(current_setting('t.tok2'),'{}'::jsonb))->>'ok', 'true', 'new token works');
select throws_ok($$ select childmonitor.ingest('zz\x','{}'::jsonb) $$, 'invalid token');

select is((select count(*)::int from childmonitor.app_sessions), 1, 'no duplicate on re-send');
select is((select ended_at from childmonitor.app_sessions), '2026-11-18T10:09:00Z'::timestamptz, 'ended_at extended');
select is((select length(title) from childmonitor.app_sessions), 2, 'title updated');
select isnt((select last_seen_at from childmonitor.devices), null, 'last_seen_at set');
select is((select length(title)::text || ' ' || domain from childmonitor.web_sessions), '300 www.youtube.com', 'web title truncated, domain derived');

-- retention: at most once per hour, for ALL devices (not only the ingesting one)
insert into childmonitor.devices(id, child_id, name, token_hash)
values ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-000000000001', 'other laptop', 'h-other');
insert into childmonitor.app_sessions(id, device_id, started_at, ended_at)
values ('30000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', now() - interval '91 days', now() - interval '91 days');
insert into childmonitor.device_events(id, device_id, kind, at)
values ('30000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', 'heartbeat', now() - interval '91 days');
update childmonitor.meta set value = now() - interval '2 hours' where key = 'retention_at';
set local role anon;
select childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb);
reset role;
select is((select count(*)::int from childmonitor.app_sessions where device_id = '00000000-0000-0000-0000-0000000000d2')
        + (select count(*)::int from childmonitor.device_events where device_id = '00000000-0000-0000-0000-0000000000d2'),
          0, 'retention deletes old rows of other devices');
insert into childmonitor.app_sessions(id, device_id, started_at, ended_at)
values ('30000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-0000000000d2', now() - interval '91 days', now() - interval '91 days');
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

-- client download bucket: private, admin-only
select is((select public from storage.buckets where id = 'childmonitor-client'), false, 'client bucket is private');
insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'ChildMonitor.zip');
set local role authenticated;
set local test.admin = 'off';
select is((select count(*)::int from storage.objects where bucket_id = 'childmonitor-client'), 0, 'non-admin cannot see client files');
select throws_ok($$ insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'x.zip') $$, '42501', null,
                 'non-admin cannot upload client files');
set local test.admin = 'on';
select is((select count(*)::int from storage.objects where bucket_id = 'childmonitor-client'), 1, 'admin can see client files');
select lives_ok($$ insert into storage.objects(bucket_id, name) values ('childmonitor-client', 'y.zip') $$, 'admin can upload client files');
reset role;

-- offline schedule goes back to the laptop
update childmonitor.children set offline = '{"enabled":true}' where id = (select child_id from childmonitor.devices where id = '00000000-0000-0000-0000-0000000000d2');
set local role anon;
select is((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'offline', '{"enabled":true}'::jsonb, 'ingest returns the child''s offline schedule');
reset role;

-- categories: renames carry the sites along; the queue lists only unknown sites and apps; admin-only
insert into childmonitor.web_sessions(id, device_id, win_user, browser, url, domain, title, started_at, ended_at) values
  ('40000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000d2', 'u', 'chrome', 'https://www.ynet.co.il/x', 'www.ynet.co.il', '', now() - interval '1 hour', now() - interval '50 minutes'),
  ('40000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000d2', 'u', 'chrome', 'https://odd.example/x', 'odd.example', '', now() - interval '1 hour', now() - interval '40 minutes');
set local role authenticated;
set local test.admin = 'on';
select is((select array_agg(name order by name) from childmonitor.uncategorized(now() - interval '1 day') where kind = 'site'),
          array['odd.example'], 'queue lists unknown sites only (subdomains of known sites are covered)');
update childmonitor.categories set name = 'Headlines' where name = 'News';
select is((select category from childmonitor.site_categories where kind = 'site' and pattern = 'ynet.co.il'), 'Headlines', 'renaming a category keeps its sites');
set local test.admin = 'off';
select is((select count(*)::int from childmonitor.site_categories), 0, 'non-admin cannot read site categories');
select throws_ok($$ insert into childmonitor.site_categories(kind, pattern, category) values ('site', 'x.com', 'Games') $$, '42501', null,
                 'non-admin cannot set categories');
reset role;

-- time limits: the laptop gets each limit with today's extension and the exe names it covers
insert into childmonitor.time_limits(id, child_id, app, category, minutes) values
  ('50000000-0000-0000-0000-000000000001', (select child_id from childmonitor.devices where id = '00000000-0000-0000-0000-0000000000d2'), 'robloxplayerbeta.exe', null, 120),
  ('50000000-0000-0000-0000-000000000002', (select child_id from childmonitor.devices where id = '00000000-0000-0000-0000-0000000000d2'), null, 'Games', 60);
insert into childmonitor.site_categories(kind, pattern, category) values ('app', 'zzgame.exe', 'Games') on conflict (kind, pattern) do update set category = 'Games';
set local role authenticated;
set local test.admin = 'on';
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000001', 30);
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000001', 15);
select childmonitor.extend_limit('50000000-0000-0000-0000-000000000002', -10);
set local test.admin = 'off';
select is((select count(*)::int from childmonitor.time_limits), 0, 'non-admin cannot read time limits');
reset role;
set local role anon;
select is((select l->'minutes' from jsonb_array_elements((childmonitor.ingest(current_setting('t.tok2'), '{}'::jsonb))->'limits') l where l->>'name' = 'robloxplayerbeta.exe'),
          '165'::jsonb, 'app limit includes today''s extensions');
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

-- diagnostics: admin-only
set local role authenticated;
set local test.admin = 'off';
select throws_ok($$ insert into childmonitor.diagnostics(body) values ('x') $$, '42501', null, 'non-admin cannot send diagnostics');
set local test.admin = 'on';
select lives_ok($$ insert into childmonitor.diagnostics(body) values ('report') $$, 'admin can send diagnostics');
set local test.admin = 'off';
select is((select count(*)::int from childmonitor.diagnostics), 0, 'non-admin cannot read diagnostics');
reset role;

-- ===== Homes, members, invites (Task 1) =====
reset role;
\set UA '{"sub":"a0000000-0000-0000-0000-00000000000a","email":"a@x.test","app_metadata":{"provider":"google"}}'
\set UB '{"sub":"b0000000-0000-0000-0000-00000000000b","email":"b@x.test","app_metadata":{"provider":"google"}}'
\set UC '{"sub":"c0000000-0000-0000-0000-00000000000c","email":"c@x.test","app_metadata":{"provider":"google"}}'
insert into auth.users(id, email, raw_user_meta_data) values
  ('a0000000-0000-0000-0000-00000000000a', 'a@x.test', '{"full_name":"Ann"}'),
  ('b0000000-0000-0000-0000-00000000000b', 'b@x.test', '{"full_name":"Ben"}'),
  ('c0000000-0000-0000-0000-00000000000c', 'c@x.test', '{}'),
  ('d0000000-0000-0000-0000-00000000000d', 'd@x.test', '{}'),
  ('e0000000-0000-0000-0000-00000000000e', 'e@x.test', '{}');
update childmonitor.settings set value = 'false' where key = 'signups_open';
set local role anon;
select throws_ok($$ select childmonitor.create_home('x', 'UTC') $$, '42501', null, 'anon cannot create a home');
reset role;
set local role authenticated;
set local test.admin = 'off';
select set_config('request.jwt.claims', :'UA', true);
select throws_ok($$ select childmonitor.create_home('Ann home', 'UTC') $$, 'signups closed');
select throws_ok($$ select count(*) from childmonitor.homes $$, '42501', null, 'parents cannot read homes directly');
reset role;
update childmonitor.settings set value = 'true' where key = 'signups_open';
set local role authenticated;
select throws_ok($$ select childmonitor.create_home('Ann home', 'Not/AZone') $$, 'bad timezone');
select lives_ok($$ select set_config('t.ha', childmonitor.create_home('Ann home', 'Europe/London')::text, true) $$, 'a signed-in parent can create a home');
select is((select name || ' ' || timezone || ' ' || role from childmonitor.my_home_info()), 'Ann home Europe/London owner', 'creator is the owner');
select throws_ok($$ select childmonitor.create_home('Second', 'UTC') $$, 'already in a home');
select lives_ok($$ select set_config('t.inv', childmonitor.make_invite(), true) $$, 'owner can make an invite');
select set_config('request.jwt.claims', :'UB', true);
select is(childmonitor.redeem_invite(current_setting('t.inv'))::text, current_setting('t.ha'), 'invite joins the home');
select is((select role from childmonitor.my_home_info()), 'parent', 'invited parent has role parent');
select throws_ok($$ select childmonitor.remove_parent('a0000000-0000-0000-0000-00000000000a') $$, 'forbidden');
select throws_ok($$ select childmonitor.delete_home() $$, 'forbidden');
select set_config('request.jwt.claims', :'UC', true);
select throws_ok(format('select childmonitor.redeem_invite(%L)', current_setting('t.inv')), 'invalid invite', 'an invite works once');
select is(childmonitor.my_home(), null, 'outsider has no home');
select is((select count(*)::int from childmonitor.list_members()), 0, 'outsider sees no members');
select set_config('request.jwt.claims', :'UA', true);
select is((select string_agg(coalesce(name, '-') || ' ' || email || ' ' || role, ', ' order by role, email) from childmonitor.list_members()),
          'Ann a@x.test owner, Ben b@x.test parent', 'owner sees the members');
select set_config('t.inv2', childmonitor.make_invite(), true);
select set_config('t.inv3', childmonitor.make_invite(), true);
select throws_ok($$ select childmonitor.make_invite() $$, 'home is full');
select is((select count(*)::int from childmonitor.list_invites()), 2, 'open invites are listed');
select lives_ok($$ select childmonitor.revoke_invite((select id from childmonitor.list_invites() order by id limit 1)) $$, 'owner can revoke an invite');
reset role;
update childmonitor.invites set expires_at = now() - interval '1 minute' where used_at is null;
set local role authenticated;
select set_config('request.jwt.claims', :'UC', true);
select throws_ok(format('select childmonitor.redeem_invite(%L)', current_setting('t.inv3')), 'invalid invite', 'an expired invite fails');
select set_config('request.jwt.claims', :'UA', true);
select lives_ok($$ select childmonitor.remove_parent('b0000000-0000-0000-0000-00000000000b') $$, 'owner can remove a parent');
select throws_ok($$ select childmonitor.remove_parent('a0000000-0000-0000-0000-00000000000a') $$, 'unknown member');
select set_config('request.jwt.claims', :'UB', true);
select is(childmonitor.my_home(), null, 'a removed parent has no home');
reset role;

select * from finish();
rollback;
