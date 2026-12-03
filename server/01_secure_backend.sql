-- ============================================================================
-- SSEDDUME LABS v0.7 — SECURE BACKEND (Supabase / PostgreSQL)
-- ----------------------------------------------------------------------------
-- Run this ONCE in Supabase > SQL Editor (as the project owner), then do the
-- "AFTER RUNNING" steps at the bottom. Safe to run again (idempotent).
--
-- This brings Sseddume Labs to the same security level as TUKOLE v10:
--   * Roles and permissions are decided ONLY by the server (never by the phone).
--   * Passwords are bcrypt-hashed on the server and never leave it.
--   * All tables live in a private schema (sl). The public key cannot read or
--     write any table; the app can only call the sl_* functions below.
--   * Every record a phone uploads is checked against the worker's real
--     permissions, shape, size and history rules before it is accepted.
--   * Licence status / expiry, worker limit and phone (device) limit are enforced
--     here, not in the app.
--   * Login is throttled (per person and per shop); the installer master password
--     is throttled too; passwords must pass a strength check.
--   * No secret (service) key is needed anywhere: the old "team-admin" Edge
--     Function and ACTIVATION_CODE are retired.
--   * Existing v0.6 shops are migrated automatically (shop code, usernames,
--     passwords, permissions and all records are kept).
-- ============================================================================

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists sl;
revoke all on schema sl from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 1. TABLES (private schema)
-- ----------------------------------------------------------------------------
create table if not exists sl.config (
  id             text primary key default 'MAIN',
  installer_hash text not null
);
-- Seed an UNUSABLE installer password (random). You must set a real one: see the notes at the bottom.
insert into sl.config (id, installer_hash)
values ('MAIN', extensions.crypt(encode(extensions.gen_random_bytes(24), 'hex'), extensions.gen_salt('bf', 10)))
on conflict (id) do nothing;

create table if not exists sl.licenses (
  license_key text primary key,
  plan        text not null default 'STARTER_3' check (plan in ('STARTER_3','PRO_6')),
  status      text not null default 'ACTIVE'    check (status in ('ACTIVE','SUSPENDED')),
  expires_at  timestamptz,
  max_workers int,
  max_devices int,
  shop_id     uuid unique,
  shop_name   text,
  claimed_at  timestamptz,
  created_at  timestamptz not null default now()
);

create table if not exists sl.shops (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  license_key text not null references sl.licenses (license_key),
  name        text not null,
  created_at  timestamptz not null default now()
);

create table if not exists sl.accounts (
  id            uuid primary key default gen_random_uuid(),
  shop_id       uuid not null references sl.shops (id) on delete cascade,
  local_id      text not null,      -- the id the app uses for this person in every record
  username      text not null check (username ~ '^[a-z0-9._-]{2,32}$'),
  display_name  text not null check (length(display_name) between 1 and 80),
  password_hash text not null,
  role          text not null check (role in ('owner','manager','cashier','stock')),
  perms         text,               -- null = the role's default permissions
  active        boolean not null default true,
  created_at    timestamptz not null default now(),
  unique (shop_id, local_id),
  unique (shop_id, username)
);
-- Exactly one owner per shop, enforced by the database itself.
create unique index if not exists accounts_one_owner on sl.accounts (shop_id) where role = 'owner';

-- The owner can never be demoted and nobody can be promoted to owner; a person never moves shop.
create or replace function sl.lock_role() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.role is distinct from old.role and (old.role = 'owner' or new.role = 'owner') then
    raise exception 'ROLE_IMMUTABLE' using errcode = 'PT403';
  end if;
  if new.shop_id is distinct from old.shop_id then
    raise exception 'SHOP_IMMUTABLE' using errcode = 'PT403';
  end if;
  return new;
end $$;
drop trigger if exists accounts_lock_role on sl.accounts;
create trigger accounts_lock_role before update on sl.accounts for each row execute function sl.lock_role();

create table if not exists sl.sessions (
  token_hash bytea primary key,
  account_id uuid not null references sl.accounts (id) on delete cascade,
  shop_id    uuid not null,
  device_id  text not null,
  seat_ok    boolean not null default true,
  created_at timestamptz not null default now(),
  last_seen  timestamptz not null default now(),
  expires_at timestamptz not null
);
create index if not exists sessions_account on sl.sessions (account_id);

create table if not exists sl.devices (
  shop_id     uuid not null,
  device_id   text not null,
  active_user text,
  role        text,
  app_version text,
  last_seen   timestamptz not null default now(),
  primary key (shop_id, device_id)
);

-- Every shop record (products, sales, stock moves, payments...) as one row each.
create table if not exists sl.records (
  shop_id    uuid   not null references sl.shops (id) on delete cascade,
  tbl        text   not null,
  id         text   not null,
  data       jsonb,
  deleted    boolean not null default false,
  client_ts  bigint not null,           -- when the phone made the change (newest change wins)
  device     text,
  actor      uuid,                      -- the account that the SERVER saw uploading it
  server_seq bigint not null default 0, -- order of arrival; phones pull by this
  primary key (shop_id, tbl, id)
);
create index if not exists records_pull on sl.records (shop_id, server_seq);
create sequence if not exists sl.seq;

create table if not exists sl.attempts (
  key text not null,
  at  timestamptz not null default now()
);
create index if not exists attempts_key_at on sl.attempts (key, at);

-- Lock every table: RLS on, no policies, no grants. (The API role cannot even see schema sl.)
alter table sl.config   enable row level security;
alter table sl.licenses enable row level security;
alter table sl.shops    enable row level security;
alter table sl.accounts enable row level security;
alter table sl.sessions enable row level security;
alter table sl.devices  enable row level security;
alter table sl.records  enable row level security;
alter table sl.attempts enable row level security;
revoke all on all tables    in schema sl from public, anon, authenticated;
revoke all on all sequences in schema sl from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 2. INTERNAL HELPERS (not callable from the API)
-- ----------------------------------------------------------------------------
drop type if exists sl.ctx cascade;
create type sl.ctx as (
  account_id uuid, shop_id uuid, local_id text, username text, display_name text,
  role text, perms text[], device_id text, seat_ok boolean
);

create or replace function sl.idok(x text) returns boolean language sql immutable set search_path = '' as $$
  select coalesce(x ~ '^[A-Za-z0-9._:-]{4,100}$', false)
$$;

-- record ids can be product barcodes, so they may hold more characters (but never control characters)
create or replace function sl.rid_ok(x text) returns boolean language sql immutable set search_path = '' as $$
  select coalesce(x ~ '^[^[:cntrl:]]{1,120}$', false)
$$;

create or replace function sl.n(x text) returns numeric language plpgsql immutable set search_path = '' as $$
begin return x::numeric; exception when others then return null; end $$;

create or replace function sl.now_ms() returns bigint language sql stable set search_path = '' as $$
  select (extract(epoch from clock_timestamp()) * 1000)::bigint
$$;

-- What a role may do when the owner has not ticked custom permissions (mirrors the app's can()).
create or replace function sl.eff_perms(p_role text, p_perms text) returns text[]
language sql immutable set search_path = '' as $$
  select case
    when p_role = 'owner' then array['sell','voidSale','viewCost','editProducts','stockIn','adjustStock','customers',
         'creditOverride','reports','profit','team','settings','orders','expenses','deleteData','suppliers','closeCash']
    when p_perms is not null then array(
         select x from unnest(string_to_array(p_perms, ',')) x
          where x = any (array['sell','voidSale','viewCost','editProducts','stockIn','adjustStock','customers',
                'creditOverride','reports','profit','orders','expenses','deleteData','suppliers','closeCash']))
    when p_role = 'manager' then array['sell','voidSale','viewCost','editProducts','stockIn','adjustStock','customers',
         'creditOverride','reports','profit','orders','expenses','deleteData','suppliers','closeCash']
    when p_role = 'cashier' then array['sell','customers','orders','closeCash']
    when p_role = 'stock'   then array['editProducts','stockIn','adjustStock','viewCost']
    else array[]::text[] end
$$;

create or replace function sl.can_any(c sl.ctx, need text[]) returns boolean language sql immutable set search_path = '' as $$
  select c.role = 'owner' or c.perms && need
$$;

create or replace function sl.limits(p_license_key text, out max_workers int, out max_devices int)
language sql stable set search_path = '' as $$
  select coalesce(l.max_workers, case when l.plan = 'PRO_6' then 5 else 2 end),
         coalesce(l.max_devices, case when l.plan = 'PRO_6' then 6 else 3 end)
  from sl.licenses l where l.license_key = p_license_key
$$;

create or replace function sl.license_blocked(p_license_key text) returns boolean language sql stable set search_path = '' as $$
  select coalesce(l.status <> 'ACTIVE' or (l.expires_at is not null and l.expires_at < now()), true)
  from sl.licenses l where l.license_key = p_license_key
$$;

create or replace function sl.check_password(p_pw text, p_user text) returns text language plpgsql immutable set search_path = '' as $$
begin
  if p_pw is null or length(p_pw) < 6 then return 'PASSWORD_TOO_SHORT'; end if;
  if length(p_pw) > 72 then return 'PASSWORD_TOO_LONG'; end if;
  if lower(p_pw) = any (array['123456','1234567','12345678','111111','000000','123123','password','qwerty',
                              'sseddume','admin123','abcdef','654321','000000','121212','222222'])
     or lower(p_pw) = lower(coalesce(p_user, '')) then
    return 'PASSWORD_TOO_WEAK';
  end if;
  return null;
end $$;

create or replace function sl.throttled(p_key text, p_max int, p_window interval) returns boolean language plpgsql set search_path = '' as $$
begin
  if random() < 0.02 then delete from sl.attempts where at < now() - interval '1 day'; end if;
  return (select count(*) from sl.attempts where key = p_key and at > now() - p_window) >= p_max;
end $$;

create or replace function sl.fail(p_key text) returns void language sql set search_path = '' as $$
  insert into sl.attempts (key) values (p_key)
$$;

-- Resolve a session token into who the caller REALLY is (role/perms always come from the database).
create or replace function sl.auth(p_token text, p_need_seat boolean default true) returns sl.ctx
language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; h bytea;
begin
  if p_token is null or length(p_token) < 32 or length(p_token) > 128 then
    raise exception 'SESSION_INVALID' using errcode = 'PT401';
  end if;
  h := extensions.digest(p_token, 'sha256');
  select a.id, a.shop_id, a.local_id, a.username, a.display_name, a.role,
         sl.eff_perms(a.role, a.perms), s.device_id, s.seat_ok
    into c
    from sl.sessions s join sl.accounts a on a.id = s.account_id
   where s.token_hash = h and s.expires_at > now() and a.active;
  if not found then raise exception 'SESSION_INVALID' using errcode = 'PT401'; end if;
  update sl.sessions set last_seen = now(), expires_at = now() + interval '30 days'
   where token_hash = h and last_seen < now() - interval '1 hour';
  if p_need_seat and not c.seat_ok then raise exception 'DEVICE_LIMIT' using errcode = 'PT403'; end if;
  return c;
end $$;

create or replace function sl.require_owner(c sl.ctx) returns void language plpgsql set search_path = '' as $$
begin
  if c.role <> 'owner' then raise exception 'OWNER_ONLY' using errcode = 'PT403'; end if;
end $$;

-- The shop's people (never includes passwords). Every phone needs the names to show "who did what".
create or replace function sl.members_json(p_shop uuid) returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('local_id', local_id, 'username', username, 'display_name', display_name,
                                               'role', role, 'active', active, 'perms', perms) order by created_at), '[]'::jsonb)
    from sl.accounts where shop_id = p_shop
$$;

create or replace function sl.me_json(c sl.ctx) returns jsonb language plpgsql stable set search_path = '' as $$
declare s sl.shops; l sl.licenses; lim record;
begin
  select * into s from sl.shops where id = c.shop_id;
  select * into l from sl.licenses where license_key = s.license_key;
  select * into lim from sl.limits(s.license_key);
  return jsonb_build_object(
    'account', jsonb_build_object('id', c.account_id, 'localId', c.local_id, 'username', c.username,
                                  'displayName', c.display_name, 'role', c.role, 'perms', to_jsonb(c.perms)),
    'shop', jsonb_build_object('id', s.id, 'code', s.code, 'name', s.name),
    'license', jsonb_build_object('plan', l.plan, 'status', l.status, 'expiresAt', l.expires_at,
                                  'blocked', sl.license_blocked(l.license_key),
                                  'maxWorkers', lim.max_workers, 'maxDevices', lim.max_devices,
                                  'key', case when c.role = 'owner' then l.license_key else null end),
    'seatOk', c.seat_ok,
    'serverTime', now());
end $$;

-- Create a login session and (if a seat is free) register the phone.
create or replace function sl.start_session(p_account_id uuid, p_device text, p_app text, p_owner_may_overflow boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sl.accounts; lk text; maxd int; n int; seat boolean := true; tok text;
begin
  select * into a from sl.accounts where id = p_account_id;
  select license_key into lk from sl.shops where id = a.shop_id;
  select max_devices into maxd from sl.limits(lk);
  if not exists (select 1 from sl.devices where shop_id = a.shop_id and device_id = p_device) then
    select count(*) into n from sl.devices where shop_id = a.shop_id and last_seen > now() - interval '14 days';
    if n >= maxd then seat := false; end if;
  end if;
  if not seat and not (p_owner_may_overflow and a.role = 'owner') then
    return jsonb_build_object('ok', false, 'error', 'DEVICE_LIMIT');
  end if;
  if seat then
    insert into sl.devices (shop_id, device_id, active_user, role, app_version, last_seen)
    values (a.shop_id, p_device, a.display_name || ' (@' || a.username || ')', a.role, left(coalesce(p_app, ''), 40), now())
    on conflict (shop_id, device_id) do update
      set active_user = excluded.active_user, role = excluded.role, app_version = excluded.app_version, last_seen = now();
  end if;
  delete from sl.sessions where account_id = a.id and device_id = p_device;
  delete from sl.sessions where expires_at < now();
  tok := encode(extensions.gen_random_bytes(32), 'hex');
  insert into sl.sessions (token_hash, account_id, shop_id, device_id, seat_ok, expires_at)
  values (extensions.digest(tok, 'sha256'), a.id, a.shop_id, p_device, seat, now() + interval '30 days');
  return jsonb_build_object('ok', true, 'token', tok, 'seatOk', seat);
end $$;

-- Start a session and package the answer the app needs (token, who I am, the shop's people).
create or replace function sl.session_reply(p_account_id uuid, p_device text, p_app text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare sess jsonb; c sl.ctx; a sl.accounts;
begin
  select * into a from sl.accounts where id = p_account_id;
  sess := sl.start_session(p_account_id, p_device, p_app, true);
  if not (sess->>'ok')::boolean then return sess; end if;
  c := sl.auth(sess->>'token', false);
  return jsonb_build_object('ok', true, 'token', sess->>'token', 'me', sl.me_json(c), 'members', sl.members_json(a.shop_id));
end $$;

-- Installer-password check with brute-force throttling. Returns NULL when OK, else an error code.
create or replace function sl.installer_check(p_pw text, p_license text) returns text language plpgsql security definer set search_path = '' as $$
declare h text; k1 text := 'inst:*'; k2 text := 'inst:' || lower(coalesce(p_license, ''));
begin
  if sl.throttled(k1, 30, interval '15 minutes') or sl.throttled(k2, 8, interval '15 minutes') then
    return 'TOO_MANY_ATTEMPTS';
  end if;
  select installer_hash into h from sl.config where id = 'MAIN';
  if h is null or p_pw is null or p_pw = '' or extensions.crypt(p_pw, h) <> h then
    perform sl.fail(k1); perform sl.fail(k2);
    return 'INVALID_INSTALLER_PASSWORD';
  end if;
  return null;
end $$;

-- ---- What each shared table needs --------------------------------------------------------------
-- key_col: the column that holds the record id. need: permission(s) of which ONE is required (null = any member).
-- append_only: history that may never be edited. del_need: who may delete (null = nobody).
create or replace function sl.table_rule(t text)
returns table (key_col text, need text[], append_only boolean, del_need text[], has_user boolean)
language sql immutable set search_path = '' as $$
  select r.key_col, r.need, r.append_only, r.del_need, r.has_user from (values
    ('products',          'id',   array['editProducts','stockIn'],                        false, null::text[],             false),
    ('product_units',     'id',   array['editProducts'],                                  false, array['editProducts'],    false),
    ('product_codes',     'code', array['editProducts','stockIn'],                        false, array['editProducts'],    false),
    ('stock_moves',       'id',   null::text[],                                           true,  null::text[],             true),
    ('customers',         'id',   array['customers','sell'],                              false, null::text[],             false),
    ('sales',             'id',   array['sell'],                                          false, null::text[],             true),
    ('sale_items',        'id',   array['sell'],                                          true,  null::text[],             false),
    ('payments',          'id',   array['sell','customers'],                              true,  null::text[],             true),
    ('credit_ledger',     'id',   array['sell','customers','voidSale','creditOverride'],  true,  null::text[],             true),
    ('audit_log',         'id',   null::text[],                                           true,  null::text[],             true),
    ('special_orders',    'id',   array['orders'],                                        false, null::text[],             true),
    ('order_payments',    'id',   array['orders'],                                        true,  null::text[],             true),
    ('expenses',          'id',   array['expenses'],                                      false, array['deleteData'],      true),
    ('suppliers',         'id',   array['suppliers','stockIn'],                           false, null::text[],             false),
    ('supplier_ledger',   'id',   array['suppliers','stockIn'],                           true,  null::text[],             true),
    ('supplier_payments', 'id',   array['suppliers','stockIn'],                           true,  null::text[],             true),
    ('shifts',            'id',   array['closeCash'],                                     true,  null::text[],             true),
    ('settings',          'k',    array['settings'],                                      false, array['settings'],        false)
  ) as r(tbl, key_col, need, append_only, del_need, has_user)
  where r.tbl = t
$$;

-- Per-record authorisation + sanity checks. Returns NULL when the record is acceptable.
create or replace function sl.check_record(c sl.ctx, tb text, rid text, d jsonb, del boolean, ex sl.records)
returns text language plpgsql stable set search_path = '' as $$
declare r record; need text[]; uid text; m sl.accounts; k text; val jsonb; kind text; st text;
begin
  select * into r from sl.table_rule(tb);
  if not found then return 'UNKNOWN_TABLE'; end if;
  if not sl.rid_ok(rid) then return 'BAD_ID'; end if;

  -- deleting
  if del then
    if r.del_need is null then return 'DELETE_NOT_ALLOWED'; end if;
    if not sl.can_any(c, r.del_need) then return 'NO_PERMISSION'; end if;
    return null;
  end if;

  if coalesce(jsonb_typeof(d), '') <> 'object' then return 'BAD_PAYLOAD'; end if;
  if octet_length(d::text) > 20000 then return 'PAYLOAD_TOO_LARGE'; end if;
  if (d->>r.key_col) is distinct from rid then return 'KEY_MISMATCH'; end if;

  -- flat rows only; numbers and text must be sensible
  for k, val in select * from jsonb_each(d) loop
    if jsonb_typeof(val) in ('object', 'array') then return 'BAD_PAYLOAD'; end if;
    if jsonb_typeof(val) = 'number' and abs((val #>> '{}')::numeric) > 10000000000000 then return 'BAD_PAYLOAD'; end if;
    if jsonb_typeof(val) = 'string' and length(val #>> '{}') > 2000 then return 'BAD_PAYLOAD'; end if;
  end loop;

  -- who may write this table
  need := r.need;
  if tb = 'stock_moves' then
    kind := d->>'kind';
    need := case kind when 'sale' then array['sell'] when 'void' then array['voidSale']
                      when 'in' then array['stockIn'] else array['adjustStock'] end;
  end if;
  if need is not null and not sl.can_any(c, need) then return 'NO_PERMISSION'; end if;

  -- history rules
  if ex.id is not null then
    if r.append_only then
      if ex.deleted or ex.data is distinct from d then return 'IMMUTABLE'; end if;
    elsif tb = 'sales' then
      if ex.deleted or (ex.data - 'status') is distinct from (d - 'status') then return 'IMMUTABLE'; end if;
      if ex.data->>'status' is distinct from d->>'status' then
        if not (ex.data->>'status' = 'done' and d->>'status' = 'void') then return 'BAD_PAYLOAD'; end if;
        if not sl.can_any(c, array['voidSale']) then return 'NO_PERMISSION'; end if;
      end if;
    end if;
  end if;

  -- the record must carry a real person of THIS shop; a worker can only write in their own name
  if r.has_user then
    uid := d->>'user_id';
    if uid is null then return 'ACTOR_MISMATCH'; end if;
    if ex.id is not null and not ex.deleted then
      if ex.data->>'user_id' is distinct from uid then return 'ACTOR_MISMATCH'; end if;
    elsif uid <> c.local_id then
      select * into m from sl.accounts where shop_id = c.shop_id and local_id = uid;
      if not found then
        -- phone-only workers made before the shop went online are not in the list: only the owner may upload their history
        if c.role <> 'owner' then return 'ACTOR_MISMATCH'; end if;
      elsif c.role <> 'owner' then
        -- a colleague's offline work uploaded from a shared phone: allowed only for money/stock records that colleague
        -- is entitled to make (never the owner's name). The server still records WHO uploaded it.
        if tb = 'audit_log' or need is null or m.role = 'owner' or not (sl.eff_perms(m.role, m.perms) && need) then return 'ACTOR_MISMATCH'; end if;
      end if;
    end if;
  end if;

  -- table-specific sanity
  if tb = 'sales' then
    if coalesce(sl.n(d->>'total'), -1) < 0 or (d->>'status') not in ('done', 'void') then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'sale_items' then
    if coalesce(sl.n(d->>'qty'), 0) <= 0 or coalesce(sl.n(d->>'line_total'), -1) < 0 or coalesce(sl.n(d->>'cost'), -1) < 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'stock_moves' then
    if sl.n(d->>'qty') is null or sl.n(d->>'qty') = 0 or sl.n(d->>'value') is null then return 'BAD_PAYLOAD'; end if;
    if (kind = 'sale' and sl.n(d->>'qty') > 0) or (kind in ('in', 'void') and sl.n(d->>'qty') < 0) then return 'BAD_PAYLOAD'; end if;
  elsif tb in ('payments', 'expenses', 'order_payments', 'supplier_payments') then
    if coalesce(sl.n(d->>'amount'), 0) <= 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb in ('credit_ledger', 'supplier_ledger') then
    if sl.n(d->>'amount') is null or sl.n(d->>'amount') = 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'products' then
    if coalesce(sl.n(d->>'price'), -1) < 0 or coalesce(sl.n(d->>'price_qty'), 0) <= 0
       or length(coalesce(d->>'name', '')) not between 1 and 200 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'product_units' then
    if coalesce(sl.n(d->>'base_qty'), 0) <= 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'customers' then
    if coalesce(sl.n(d->>'credit_limit'), 0) < 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'special_orders' then
    if coalesce(sl.n(d->>'price'), 0) < 0 then return 'BAD_PAYLOAD'; end if;
  elsif tb = 'settings' then
    if rid not in ('shop_name', 'rounding', 'block_oversell', 'opening_float') then return 'BAD_PAYLOAD'; end if;
    st := d->>'v';
    if rid = 'shop_name' and length(trim(coalesce(st, ''))) not between 1 and 80 then return 'BAD_PAYLOAD'; end if;
    if rid in ('rounding', 'opening_float') and coalesce(sl.n(st), -1) < 0 then return 'BAD_PAYLOAD'; end if;
    if rid = 'block_oversell' and coalesce(st, '') not in ('0', '1') then return 'BAD_PAYLOAD'; end if;
  end if;
  return null;
end $$;

-- ----------------------------------------------------------------------------
-- 3. PUBLIC API (the ONLY thing the app can call)
-- ----------------------------------------------------------------------------

-- 3.1 Activate a brand-new shop (licence key + installer password). Creates the owner account.
create or replace function public.sl_activate_shop(
  p_license_key text, p_installer_password text, p_shop_name text, p_owner_name text,
  p_owner_username text, p_owner_password text, p_local_id text, p_device_id text, p_app_version text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare lic sl.licenses; err text; sid uuid; scode text; accid uuid; uname text := lower(trim(coalesce(p_owner_username, '')));
        chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; i int; b bytea;
begin
  p_license_key := upper(trim(coalesce(p_license_key, '')));
  if p_device_id !~ '^[A-Za-z0-9_-]{4,64}$' then return jsonb_build_object('ok', false, 'error', 'BAD_DEVICE'); end if;
  if not sl.idok(p_local_id) then return jsonb_build_object('ok', false, 'error', 'BAD_INPUT'); end if;
  if length(trim(coalesce(p_shop_name, ''))) < 2 or length(p_shop_name) > 80 then return jsonb_build_object('ok', false, 'error', 'BAD_SHOP_NAME'); end if;
  if length(trim(coalesce(p_owner_name, ''))) < 1 or length(p_owner_name) > 80 then return jsonb_build_object('ok', false, 'error', 'BAD_OWNER_NAME'); end if;
  if uname !~ '^[a-z0-9._-]{2,32}$' then return jsonb_build_object('ok', false, 'error', 'BAD_USERNAME'); end if;
  err := sl.check_password(p_owner_password, uname);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;

  err := sl.installer_check(p_installer_password, p_license_key);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;

  select * into lic from sl.licenses where license_key = p_license_key for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'INVALID_LICENSE'); end if;
  if lic.status <> 'ACTIVE' then return jsonb_build_object('ok', false, 'error', 'LICENSE_SUSPENDED'); end if;
  if lic.expires_at is not null and lic.expires_at < now() then return jsonb_build_object('ok', false, 'error', 'LICENSE_EXPIRED'); end if;
  if lic.shop_id is not null then return jsonb_build_object('ok', false, 'error', 'LICENSE_ALREADY_USED'); end if;

  loop
    b := extensions.gen_random_bytes(6);
    scode := '';
    for i in 0..5 loop scode := scode || substr(chars, (get_byte(b, i) % 32) + 1, 1); end loop;
    exit when not exists (select 1 from sl.shops where code = scode);
  end loop;

  insert into sl.shops (code, license_key, name) values (scode, lic.license_key, trim(p_shop_name)) returning id into sid;
  update sl.licenses set shop_id = sid, shop_name = trim(p_shop_name), claimed_at = now() where license_key = lic.license_key;
  insert into sl.accounts (shop_id, local_id, username, display_name, password_hash, role)
  values (sid, p_local_id, uname, trim(p_owner_name), extensions.crypt(p_owner_password, extensions.gen_salt('bf', 10)), 'owner')
  returning id into accid;
  return sl.session_reply(accid, p_device_id, p_app_version);
end $$;

-- 3.2 Sign in
create or replace function public.sl_login(
  p_shop_code text, p_username text, p_password text, p_device_id text, p_app_version text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a sl.accounts; sid uuid; k1 text; k2 text; good boolean := false; dummy text := '$2a$10$abcdefghijklmnopqrstuuAbCdEfGhIjKlMnOpQrStUvWxYzAbCdE';
begin
  p_shop_code := upper(trim(coalesce(p_shop_code, '')));
  p_username := lower(trim(coalesce(p_username, '')));
  if p_device_id !~ '^[A-Za-z0-9_-]{4,64}$' or length(p_shop_code) > 40 or length(p_username) > 40 or length(coalesce(p_password, '')) > 200 then
    return jsonb_build_object('ok', false, 'error', 'INVALID_CREDENTIALS');
  end if;
  k1 := 'login:' || p_shop_code || ':' || p_username;
  k2 := 'login:' || p_shop_code || ':*';
  if sl.throttled(k1, 6, interval '15 minutes') or sl.throttled(k2, 40, interval '15 minutes') then
    return jsonb_build_object('ok', false, 'error', 'TOO_MANY_ATTEMPTS');
  end if;
  select id into sid from sl.shops where code = p_shop_code;
  if sid is not null then
    select * into a from sl.accounts where shop_id = sid and username = p_username;
  end if;
  if a.id is not null then
    good := extensions.crypt(coalesce(p_password, ''), a.password_hash) = a.password_hash;
  else
    perform extensions.crypt(coalesce(p_password, ''), dummy);   -- equalise timing: unknown shop/user looks the same
  end if;
  if not good then
    perform sl.fail(k1); perform sl.fail(k2);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CREDENTIALS');
  end if;
  if not a.active then return jsonb_build_object('ok', false, 'error', 'ACCOUNT_DISABLED'); end if;   -- only said after a correct password
  delete from sl.attempts where key = k1;
  return sl.session_reply(a.id, p_device_id, p_app_version);
end $$;

create or replace function public.sl_logout(p_token text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_token is not null and length(p_token) between 32 and 128 then
    delete from sl.sessions where token_hash = extensions.digest(p_token, 'sha256');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 3.3 Who am I? (role/perms/licence, always fresh from the server)
create or replace function public.sl_me(p_token text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare c sl.ctx;
begin
  c := sl.auth(p_token, false);
  return jsonb_build_object('ok', true, 'me', sl.me_json(c));
end $$;

-- 3.4 Upload records from a phone. Every record is authorised against the caller's server-side role.
create or replace function public.sl_push(p_token text, p_records jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; rec jsonb; why text; lk text; ex sl.records; tb text; rid text; d jsonb; del boolean; ts bigint;
        rej jsonb := '[]'::jsonb; nacc int := 0; cap bigint;
begin
  c := sl.auth(p_token, true);
  select license_key into lk from sl.shops where id = c.shop_id;
  if sl.license_blocked(lk) then raise exception 'LICENSE_BLOCKED' using errcode = 'PT403'; end if;
  if coalesce(jsonb_typeof(p_records), '') <> 'array' then raise exception 'BAD_REQUEST' using errcode = 'PT400'; end if;
  if jsonb_array_length(p_records) > 200 then raise exception 'BATCH_TOO_LARGE' using errcode = 'PT400'; end if;

  -- one writer per shop at a time => sequence order == commit order, so pull cursors never skip rows
  perform pg_advisory_xact_lock(hashtext('sl:' || c.shop_id::text));
  cap := sl.now_ms() + 60000;           -- a phone with a wrong clock can never win forever

  for rec in select * from jsonb_array_elements(p_records) loop
    if coalesce(jsonb_typeof(rec), '') <> 'object' then
      rej := rej || jsonb_build_array(jsonb_build_object('tbl', null, 'id', null, 'reason', 'BAD_RECORD'));
      continue;
    end if;
    tb := rec->>'tbl'; rid := rec->>'id'; d := rec->'data';
    del := coalesce((rec->>'deleted')::boolean, false);
    ts := coalesce(sl.n(rec->>'client_ts')::bigint, cap);
    ex := null;
    select * into ex from sl.records where shop_id = c.shop_id and tbl = tb and id = rid;
    why := sl.check_record(c, coalesce(tb, ''), coalesce(rid, ''), d, del, ex);
    if why is not null then
      rej := rej || jsonb_build_array(jsonb_build_object('tbl', left(coalesce(tb, ''), 40), 'id', left(coalesce(rid, ''), 120), 'reason', why));
      continue;
    end if;
    ts := least(ts, cap);
    if ex.id is not null and ex.client_ts > ts then
      nacc := nacc + 1;                                   -- an older change never overwrites a newer one
    elsif ex.id is not null and ex.deleted = del and ex.data is not distinct from (case when del then null else d end) then
      nacc := nacc + 1;                                   -- nothing new
    else
      insert into sl.records (shop_id, tbl, id, data, deleted, client_ts, device, actor, server_seq)
      values (c.shop_id, tb, rid, case when del then null else d end, del, ts, c.device_id, c.account_id, nextval('sl.seq'))
      on conflict (shop_id, tbl, id) do update
        set data = excluded.data, deleted = excluded.deleted, client_ts = excluded.client_ts,
            device = excluded.device, actor = excluded.actor, server_seq = excluded.server_seq;
      nacc := nacc + 1;
      if tb = 'settings' and rid = 'shop_name' and not del then
        update sl.shops set name = left(trim(d->>'v'), 80) where id = c.shop_id;
        update sl.licenses set shop_name = left(trim(d->>'v'), 80) where license_key = lk;
      end if;
    end if;
  end loop;

  update sl.devices set last_seen = now() where shop_id = c.shop_id and device_id = c.device_id;
  return jsonb_build_object('ok', true, 'accepted', nacc, 'rejected', rej);
end $$;

-- 3.5 Download records newer than a server sequence number (also returns the people list and fresh licence info).
-- A worker is never sent the tables their permissions do not cover (expenses, cash shifts, suppliers).
create or replace function public.sl_pull(p_token text, p_after bigint default 0, p_limit int default 300)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; arr jsonb; more boolean := false; lastseq bigint; mx bigint; v_exp boolean; v_shift boolean; v_sup boolean;
begin
  c := sl.auth(p_token, true);
  p_limit := greatest(1, least(coalesce(p_limit, 300), 500));
  p_after := greatest(0, coalesce(p_after, 0));
  v_exp   := sl.can_any(c, array['expenses', 'reports']);
  v_shift := sl.can_any(c, array['closeCash', 'reports']);
  v_sup   := sl.can_any(c, array['suppliers', 'stockIn', 'reports']);

  with page as (
    select x.* from sl.records x
     where x.shop_id = c.shop_id and x.server_seq > p_after
       and (v_exp   or x.tbl <> 'expenses')
       and (v_shift or x.tbl <> 'shifts')
       and (v_sup   or x.tbl not in ('suppliers', 'supplier_ledger', 'supplier_payments'))
     order by x.server_seq limit p_limit + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object('tbl', p.tbl, 'id', p.id, 'data', p.data, 'deleted', p.deleted,
                                               'client_ts', p.client_ts, 'device', p.device, 'server_seq', p.server_seq)
                            order by p.server_seq), '[]'::jsonb),
         (select coalesce(max(server_seq), 0) from sl.records where shop_id = c.shop_id)
    into arr, mx
    from page p;

  if jsonb_array_length(arr) > p_limit then arr := arr - p_limit; more := true; end if;
  lastseq := case when jsonb_array_length(arr) = 0 then greatest(p_after, mx)
                  else (arr -> (jsonb_array_length(arr) - 1) ->> 'server_seq')::bigint end;

  update sl.devices set last_seen = now() where shop_id = c.shop_id and device_id = c.device_id and last_seen < now() - interval '1 minute';
  return jsonb_build_object('ok', true, 'records', arr, 'lastSeq', lastseq, 'hasMore', more,
                            'vis', (v_exp::int)::text || (v_shift::int)::text || (v_sup::int)::text,
                            'members', sl.members_json(c.shop_id), 'me', sl.me_json(c));
end $$;

-- 3.6 Owner: add a person, or change one (password, permissions, role, switch on/off). Passed as one JSON object.
create or replace function public.sl_upsert_member(p_token text, p_body jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; b jsonb := coalesce(p_body, '{}'::jsonb); lid text := b->>'local_id'; ex sl.accounts; lk text; maxw int; n int; err text;
        uname text; pw text; rl text; dn text; plist text; newperms text;
begin
  c := sl.auth(p_token, false); perform sl.require_owner(c);
  if not c.seat_ok then raise exception 'DEVICE_LIMIT' using errcode = 'PT403'; end if;
  if not sl.idok(lid) then return jsonb_build_object('ok', false, 'error', 'BAD_INPUT'); end if;
  select license_key into lk from sl.shops where id = c.shop_id;
  select max_workers into maxw from sl.limits(lk);

  -- permissions: null/absent = role default
  if b ? 'perms' and jsonb_typeof(b->'perms') = 'array' then
    select string_agg(x, ',' order by x) into plist
      from (select distinct jsonb_array_elements_text(b->'perms') x) q
     where x = any (array['sell','voidSale','viewCost','editProducts','stockIn','adjustStock','customers','creditOverride',
                          'reports','profit','orders','expenses','deleteData','suppliers','closeCash']);
    newperms := coalesce(plist, '');
  else
    newperms := null;
  end if;

  select * into ex from sl.accounts where shop_id = c.shop_id and local_id = lid for update;
  if not found then
    uname := lower(trim(coalesce(b->>'username', ''))); pw := b->>'password'; rl := b->>'role'; dn := trim(coalesce(b->>'display_name', ''));
    if uname !~ '^[a-z0-9._-]{2,32}$' or rl not in ('manager', 'cashier', 'stock') or length(dn) not between 1 and 80 then
      return jsonb_build_object('ok', false, 'error', 'BAD_INPUT');
    end if;
    err := sl.check_password(pw, uname);
    if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
    if exists (select 1 from sl.accounts where shop_id = c.shop_id and username = uname) then
      return jsonb_build_object('ok', false, 'error', 'USERNAME_TAKEN');
    end if;
    select count(*) into n from sl.accounts where shop_id = c.shop_id and role <> 'owner' and active;
    if coalesce((b->>'active')::boolean, true) and n >= maxw then
      return jsonb_build_object('ok', false, 'error', 'WORKER_LIMIT', 'max', maxw);
    end if;
    insert into sl.accounts (shop_id, local_id, username, display_name, password_hash, role, perms, active)
    values (c.shop_id, lid, uname, dn, extensions.crypt(pw, extensions.gen_salt('bf', 10)), rl,
            case when b ? 'perms' then newperms end, coalesce((b->>'active')::boolean, true));
    return jsonb_build_object('ok', true, 'members', sl.members_json(c.shop_id));
  end if;

  -- change an existing person
  if nullif(trim(coalesce(b->>'display_name', '')), '') is not null then
    if length(trim(b->>'display_name')) > 80 then return jsonb_build_object('ok', false, 'error', 'BAD_INPUT'); end if;
    update sl.accounts set display_name = trim(b->>'display_name') where id = ex.id;
  end if;
  if ex.role <> 'owner' then
    if b ? 'perms' then update sl.accounts set perms = newperms where id = ex.id; end if;
    if nullif(b->>'role', '') is not null then
      if (b->>'role') not in ('manager', 'cashier', 'stock') then return jsonb_build_object('ok', false, 'error', 'BAD_INPUT'); end if;
      update sl.accounts set role = b->>'role' where id = ex.id;
    end if;
    if b ? 'active' and jsonb_typeof(b->'active') = 'boolean' then
      if (b->>'active')::boolean and not ex.active then
        select count(*) into n from sl.accounts where shop_id = c.shop_id and role <> 'owner' and active;
        if n >= maxw then return jsonb_build_object('ok', false, 'error', 'WORKER_LIMIT', 'max', maxw); end if;
      end if;
      update sl.accounts set active = (b->>'active')::boolean where id = ex.id;
      if not (b->>'active')::boolean then delete from sl.sessions where account_id = ex.id; end if;
    end if;
  end if;
  if nullif(b->>'password', '') is not null then
    err := sl.check_password(b->>'password', ex.username);
    if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
    update sl.accounts set password_hash = extensions.crypt(b->>'password', extensions.gen_salt('bf', 10)) where id = ex.id;
    if ex.id <> c.account_id then delete from sl.sessions where account_id = ex.id; end if;
  end if;
  return jsonb_build_object('ok', true, 'members', sl.members_json(c.shop_id));
end $$;

-- 3.7 Change my own password (all my other sessions are signed out)
create or replace function public.sl_change_password(p_token text, p_old text, p_new text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; a sl.accounts; err text; k text;
begin
  c := sl.auth(p_token, false);
  k := 'pw:' || c.account_id::text;
  if sl.throttled(k, 6, interval '15 minutes') then return jsonb_build_object('ok', false, 'error', 'TOO_MANY_ATTEMPTS'); end if;
  select * into a from sl.accounts where id = c.account_id;
  if extensions.crypt(coalesce(p_old, ''), a.password_hash) <> a.password_hash then
    perform sl.fail(k);
    return jsonb_build_object('ok', false, 'error', 'INVALID_CREDENTIALS');
  end if;
  err := sl.check_password(p_new, a.username);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  update sl.accounts set password_hash = extensions.crypt(p_new, extensions.gen_salt('bf', 10)) where id = a.id;
  delete from sl.sessions where account_id = a.id and token_hash <> extensions.digest(p_token, 'sha256');
  return jsonb_build_object('ok', true);
end $$;

-- 3.8 Owner: phones (device seats) and licence
create or replace function public.sl_list_devices(p_token text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare c sl.ctx;
begin
  c := sl.auth(p_token, false); perform sl.require_owner(c);
  return jsonb_build_object('ok', true, 'myDevice', c.device_id, 'me', sl.me_json(c), 'devices', coalesce((
    select jsonb_agg(jsonb_build_object('deviceId', device_id, 'activeUser', active_user, 'role', role,
                                        'appVersion', app_version, 'lastSeen', last_seen) order by last_seen desc)
      from sl.devices where shop_id = c.shop_id), '[]'::jsonb));
end $$;

create or replace function public.sl_remove_device(p_token text, p_device_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c sl.ctx; lk text; maxd int; n int;
begin
  c := sl.auth(p_token, false); perform sl.require_owner(c);
  if p_device_id = c.device_id then return jsonb_build_object('ok', false, 'error', 'CANNOT_REMOVE_SELF'); end if;
  delete from sl.sessions where shop_id = c.shop_id and device_id = p_device_id;
  delete from sl.devices  where shop_id = c.shop_id and device_id = p_device_id;
  -- if the owner's own phone was waiting for a seat, give it one now
  if not c.seat_ok then
    select license_key into lk from sl.shops where id = c.shop_id;
    select max_devices into maxd from sl.limits(lk);
    select count(*) into n from sl.devices where shop_id = c.shop_id and last_seen > now() - interval '14 days';
    if n < maxd then
      insert into sl.devices (shop_id, device_id, active_user, role, last_seen)
      values (c.shop_id, c.device_id, c.display_name || ' (@' || c.username || ')', c.role, now())
      on conflict (shop_id, device_id) do update set last_seen = now();
      update sl.sessions set seat_ok = true where account_id = c.account_id and device_id = c.device_id;
    end if;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 3.9 Installer support: the owner forgot the password. Needs the licence key + installer master password.
create or replace function public.sl_recover_owner(
  p_license_key text, p_installer_password text, p_new_password text, p_device_id text, p_app_version text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare lic sl.licenses; err text; acc sl.accounts;
begin
  p_license_key := upper(trim(coalesce(p_license_key, '')));
  if p_device_id !~ '^[A-Za-z0-9_-]{4,64}$' then return jsonb_build_object('ok', false, 'error', 'BAD_DEVICE'); end if;
  err := sl.check_password(p_new_password, 'owner');
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  err := sl.installer_check(p_installer_password, p_license_key);
  if err is not null then return jsonb_build_object('ok', false, 'error', err); end if;
  select * into lic from sl.licenses where license_key = p_license_key for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'INVALID_LICENSE'); end if;
  if lic.shop_id is null then return jsonb_build_object('ok', false, 'error', 'NOT_CLAIMED'); end if;
  select * into acc from sl.accounts where shop_id = lic.shop_id and role = 'owner';
  if not found then return jsonb_build_object('ok', false, 'error', 'NOT_FOUND'); end if;
  update sl.accounts set password_hash = extensions.crypt(p_new_password, extensions.gen_salt('bf', 10)), active = true where id = acc.id;
  delete from sl.sessions where account_id = acc.id;
  delete from sl.attempts where key like 'login:%:' || acc.username or key like 'login:' || (select code from sl.shops where id = lic.shop_id) || ':%';
  return sl.session_reply(acc.id, p_device_id, p_app_version);
end $$;

-- ----------------------------------------------------------------------------
-- 4. PERMISSIONS: the app may call sl_* functions only
-- ----------------------------------------------------------------------------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'sl\_%' loop
    execute format('revoke all on function %s from public', f.sig);
    execute format('grant execute on function %s to anon, authenticated', f.sig);
  end loop;
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'sl' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;

-- ----------------------------------------------------------------------------
-- 5. MIGRATE FROM v0.6 (only runs if the old public tables exist), then LOCK THEM DOWN
--    Shop codes, usernames, PASSWORDS (bcrypt hashes), permissions and every record are carried over.
-- ----------------------------------------------------------------------------
do $$
declare s record; lk text; oldmax bigint;
begin
  if to_regclass('public.shops') is not null and to_regclass('public.members') is not null
     and to_regclass('public.sync_records') is not null
     and exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'sync_records' and column_name = 'server_seq')
     and exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'members' and column_name = 'local_id') then

    -- every old shop gets a ready-made licence (MIG-<shop code>); change plan/limits/expiry later if you wish
    for s in execute 'select id, code, name, created_at from public.shops' loop
      lk := 'MIG-' || upper(s.code);
      insert into sl.licenses (license_key, plan, status, max_workers, max_devices, shop_id, shop_name, claimed_at)
      values (lk, 'PRO_6', 'ACTIVE', 10, 12, s.id, s.name, now()) on conflict do nothing;
      insert into sl.shops (id, code, license_key, name, created_at)
      values (s.id, s.code, lk, s.name, s.created_at) on conflict do nothing;
    end loop;

    begin
      -- the bcrypt password hashes come from Supabase's own user table: people keep their passwords
      execute $q$
        insert into sl.accounts (id, shop_id, local_id, username, display_name, password_hash, role, perms, active, created_at)
        select m.user_id, m.shop_id, m.local_id, m.username, m.display_name, u.encrypted_password, m.role, m.perms, m.active, m.created_at
          from public.members m join auth.users u on u.id = m.user_id
        on conflict do nothing $q$;
    exception when others then
      raise notice 'account migration skipped (%): people must be re-created from the app', sqlerrm;
    end;

    begin
      execute $q$
        insert into sl.records (shop_id, tbl, id, data, deleted, client_ts, device, actor, server_seq)
        select shop_id, tbl, id, data, deleted, client_ts, device, null, server_seq from public.sync_records
        on conflict do nothing $q$;
    exception when others then raise notice 'record migration skipped: %', sqlerrm; end;

    -- phones keep their old sync position: new sequence numbers must continue AFTER the old ones
    select coalesce(max(server_seq), 0) into oldmax from sl.records;
    perform setval('sl.seq', greatest(oldmax, 1, (select last_value from sl.seq)));

    -- the old open tables: lock them completely (data is kept, nobody can reach it through the API)
    begin
      alter table public.shops        enable row level security;
      alter table public.members      enable row level security;
      alter table public.sync_records enable row level security;
      drop policy if exists shops_read   on public.shops;
      drop policy if exists members_read on public.members;
      drop policy if exists members_self on public.members;
      drop policy if exists sync_read    on public.sync_records;
      drop policy if exists sync_insert  on public.sync_records;
      drop policy if exists sync_update  on public.sync_records;
      revoke all on public.shops, public.members, public.sync_records from anon, authenticated;
    exception when others then raise notice 'lock-down of old tables: %', sqlerrm; end;
    begin
      alter publication supabase_realtime drop table public.sync_records;
    exception when others then null; end;
    begin
      if to_regprocedure('public.my_shop()') is not null then
        revoke all on function public.my_shop() from public, anon, authenticated;
      end if;
      if to_regprocedure('public.sync_records_guard()') is not null then
        revoke all on function public.sync_records_guard() from public, anon, authenticated;
      end if;
    exception when others then null; end;
  end if;
end $$;

notify pgrst, 'reload schema';

-- ============================================================================
-- AFTER RUNNING: DO THESE (in the SQL editor)
--
-- 1) SET THE INSTALLER MASTER PASSWORD (long, private; you give it only to people you install for):
--      update sl.config set installer_hash = extensions.crypt('PUT-A-LONG-NEW-PASSWORD-HERE', extensions.gen_salt('bf', 12)) where id = 'MAIN';
--
-- 2) CREATE A LICENCE for each new shop:
--      insert into sl.licenses (license_key, plan) values ('SSL-S01', 'STARTER_3');   -- owner + 2 workers, 3 phones
--      insert into sl.licenses (license_key, plan) values ('SSL-P01', 'PRO_6');       -- owner + 5 workers, 6 phones
--      -- optional: expires_at => now() + interval '1 year', max_workers => 8, max_devices => 10
--
-- 3) SUSPEND / RENEW:
--      update sl.licenses set status = 'SUSPENDED' where license_key = 'SSL-S01';
--      update sl.licenses set status = 'ACTIVE', expires_at = now() + interval '1 year' where license_key = 'SSL-S01';
--
-- 4) EXISTING v0.6 SHOPS: already migrated, with licence key MIG-<SHOP CODE> (for example MIG-K7M2QX).
--    Their people log in with the same shop code, username and password as before.
--
-- 5) Supabase dashboard: delete the Edge Function "team-admin" and the secret ACTIVATION_CODE (no longer used),
--    and under Authentication > Providers > Email switch OFF "Allow new users to sign up".
--    NEVER put the service_role / secret key in the app or in GitHub secrets.
-- ============================================================================
