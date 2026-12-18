-- Actual events only. Neither the task snapshot nor model requests read this schema.
create table parcel_private.life_events (
  uid uuid not null references parcel_private.accounts(uid) on delete cascade,
  id uuid not null,
  category text not null check (category ~ '^[a-z][a-z0-9_]{0,39}$'),
  occurred_at timestamptz not null check (isfinite(occurred_at)),
  ended_at timestamptz check (isfinite(ended_at) and ended_at >= occurred_at),
  note text check (char_length(note) <= 2000),
  attributes jsonb not null default '{}' check (
    jsonb_typeof(attributes) = 'object' and octet_length(attributes::text) <= 8192
  ),
  source text not null check (source in ('manual','ai_confirmed','device')),
  primary key (uid,id)
);
create index life_events_timeline on parcel_private.life_events (uid, occurred_at desc, id desc);

-- Consent is per user and category. No row means no access for scheduling.
create table parcel_private.life_schedule_consent (
  uid uuid not null references parcel_private.accounts(uid) on delete cascade,
  category text not null check (category ~ '^[a-z][a-z0-9_]{0,39}$'),
  primary key (uid,category)
);
alter table parcel_private.life_events enable row level security;
alter table parcel_private.life_schedule_consent enable row level security;
revoke all on parcel_private.life_events, parcel_private.life_schedule_consent
  from public, anon, authenticated, service_role;

-- The caller supplies a stable client UUID, never an owner. Retries cannot overwrite.
create function public.parcel_life_add_v1(
  event_id uuid, kind text, happened timestamptz, finished timestamptz default null,
  memo text default null, extra jsonb default '{}', origin text default 'manual'
) returns uuid language plpgsql security definer set search_path = '' as $$
declare who uuid := auth.uid();
begin
  if who is null or not exists(select 1 from parcel_private.accounts where uid=who)
    then raise insufficient_privilege; end if;
  if happened > statement_timestamp() or finished > statement_timestamp()
    then raise invalid_parameter_value; end if;
  insert into parcel_private.life_events(uid,id,category,occurred_at,ended_at,note,attributes,source)
    values(who,event_id,kind,happened,finished,memo,extra,origin);
  return event_id;
end $$;

-- Half-open interval, including sleep spanning the left boundary. Keyset pagination.
create function public.parcel_life_list_v1(
  since_at timestamptz, until_at timestamptz,
  before_time timestamptz default null, before_id uuid default null
) returns table(id uuid,category text,occurred_at timestamptz,ended_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select e.id,e.category,e.occurred_at,e.ended_at
    from parcel_private.life_events e
    where e.uid=auth.uid() and since_at < until_at and e.occurred_at < until_at
      and (e.occurred_at >= since_at or e.ended_at > since_at)
      and ((before_time is null and before_id is null)
           or (before_time is not null and before_id is not null
               and (e.occurred_at,e.id)<(before_time,before_id)))
    order by e.occurred_at desc,e.id desc limit 200
$$;

-- Read sensitive fields only after opening a single event.
create function public.parcel_life_detail_v1(event_id uuid)
returns table(id uuid,category text,occurred_at timestamptz,ended_at timestamptz,
              note text,attributes jsonb,source text)
language sql stable security definer set search_path = '' as $$
  select e.id,e.category,e.occurred_at,e.ended_at,e.note,e.attributes,e.source
    from parcel_private.life_events e where e.uid=auth.uid() and e.id=event_id
$$;

create function public.parcel_life_delete_v1(event_id uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from parcel_private.life_events where uid=auth.uid() and id=event_id;
  return found;
end $$;

-- Never treat a missing ID as an instruction to erase all data.
create function public.parcel_life_erase_v1(confirm_all boolean) returns bigint
language plpgsql security definer set search_path = '' as $$
declare who uuid := auth.uid(); removed bigint;
begin
  if who is null or confirm_all is not true then raise invalid_parameter_value; end if;
  delete from parcel_private.life_schedule_consent where uid=who;
  delete from parcel_private.life_events where uid=who;
  get diagnostics removed = row_count;
  return removed;
end $$;

create function public.parcel_life_consent_v1(kind text, allowed boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if allowed is true then
    insert into parcel_private.life_schedule_consent(uid,category)
      values(auth.uid(),kind) on conflict do nothing;
  else
    delete from parcel_private.life_schedule_consent where uid=auth.uid() and category=kind;
  end if;
end $$;

-- For a future deterministic scheduler only. Never include memo, attributes or identifiers.
create function public.parcel_life_schedule_v1(since_at timestamptz,until_at timestamptz)
returns table(category text,occurred_at timestamptz,ended_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select e.category,e.occurred_at,e.ended_at from parcel_private.life_events e
    join parcel_private.life_schedule_consent c using(uid,category)
    where e.uid=auth.uid() and since_at < until_at and e.occurred_at < until_at
      and (e.occurred_at >= since_at or e.ended_at > since_at)
    order by e.occurred_at desc,e.id desc limit 500
$$;

-- Restrict only these exact RPC signatures, including on hosts with default role grants.
do $$
declare signature text;
begin
  foreach signature in array array[
    'public.parcel_life_add_v1(uuid,text,timestamptz,timestamptz,text,jsonb,text)',
    'public.parcel_life_list_v1(timestamptz,timestamptz,timestamptz,uuid)',
    'public.parcel_life_detail_v1(uuid)',
    'public.parcel_life_delete_v1(uuid)','public.parcel_life_erase_v1(boolean)',
    'public.parcel_life_consent_v1(text,boolean)',
    'public.parcel_life_schedule_v1(timestamptz,timestamptz)'
  ] loop
    execute 'revoke all on function '||signature||' from public,anon,service_role';
    execute 'grant execute on function '||signature||' to authenticated';
  end loop;
end $$;
