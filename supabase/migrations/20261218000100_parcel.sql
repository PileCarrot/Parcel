-- Only admin-provisioned staging identities. No client table grants.
create schema parcel_private;
revoke all on schema parcel_private from public, anon, authenticated;
create table parcel_private.accounts (
  uid uuid primary key references auth.users(id) on delete cascade,
  daily_limit int not null default 0 check (daily_limit between 0 and 100),
  usage_day date, calls int not null default 0,
  revision bigint not null default 0,
  snapshot jsonb not null default '{"tasks":[],"nodes":[]}'
);
alter table parcel_private.accounts enable row level security;
revoke all on parcel_private.accounts from public, anon, authenticated;

-- A task and its Branch project references must change together.
create function public.parcel_sync_v1(expected bigint default null, payload jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  who uuid := auth.uid();
  result jsonb;
begin
  if who is null then raise insufficient_privilege; end if;
  if payload is null and expected is null then
    select jsonb_build_object('revision',revision,'payload',snapshot) into result
      from parcel_private.accounts where uid=who;
    if not found then raise insufficient_privilege; end if;
    return result;
  end if;
  if expected is null or expected < 0 or payload is null
    or jsonb_typeof(payload) <> 'object'
    or jsonb_typeof(payload->'tasks') is distinct from 'array'
    or jsonb_typeof(payload->'nodes') is distinct from 'array'
    or payload - 'tasks' - 'nodes' <> '{}'::jsonb
    or octet_length(payload::text) > 524288 then
    raise invalid_parameter_value;
  end if;
  if exists (
    select 1 from jsonb_array_elements((payload->'tasks') || (payload->'nodes')) as e
    where (e->>'id')::uuid is null or jsonb_typeof(e->'title') is distinct from 'string'
      or btrim(e->>'title') = ''
  ) or exists (
    select (e->>'id')::uuid from jsonb_array_elements((payload->'tasks') || (payload->'nodes')) as e
    group by 1 having count(*) > 1
  ) then raise invalid_parameter_value; end if;
  update parcel_private.accounts set snapshot=payload, revision=revision+1
    where uid=who and revision=expected
    returning jsonb_build_object('revision',revision,'payload',snapshot) into result;
  if not found then raise sqlstate 'PT409' using message='revision conflict'; end if;
  return result;
end $$;

-- Count attempts before upstream I/O, including failures. No transcript storage.
create function public.parcel_reserve_v1() returns boolean
language plpgsql security definer set search_path = '' as $$
declare today date := (now() at time zone 'UTC')::date;
begin
  update parcel_private.accounts
    set calls=case when usage_day=today then calls+1 else 1 end, usage_day=today
    where uid=auth.uid() and daily_limit>0 and (usage_day is distinct from today or calls<daily_limit);
  return found;
end $$;
revoke all on function public.parcel_sync_v1(bigint,jsonb), public.parcel_reserve_v1() from public, anon;
grant execute on function public.parcel_sync_v1(bigint,jsonb), public.parcel_reserve_v1() to authenticated;
