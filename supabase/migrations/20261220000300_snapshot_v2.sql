-- Keep v1 clients isolated. Never reinterpret their partial task dictionaries as full Swift records.
alter table parcel_private.accounts
  add column revision_v2 bigint not null default 0,
  add column snapshot_v2 jsonb not null default
    '{"version":2,"tasks":[],"nodes":[],"events":[],"records":[],"planItems":[],"deletions":[]}';

create function public.parcel_sync_v2(include_life boolean default false, expected bigint default null,
                                      payload jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  who uuid := auth.uid();
  rev bigint;
  stored jsonb;
  visible jsonb;
  hidden jsonb;
  private_keys text[] := array['mealLogs','mealPlans','nights','wakes'];
  groups text[] := array['tasks','nodes','events','records','planItems'];
  k text;
  row_data jsonb;
  ids uuid[] := '{}';
  stamps jsonb := '{}';
  rid uuid;
  stamp timestamptz;
begin
  if who is null or include_life is null then raise insufficient_privilege; end if;
  select revision_v2, snapshot_v2 into rev, stored from parcel_private.accounts where uid=who for update;
  if not found then raise insufficient_privilege; end if;
  if stored->'version' is distinct from '2'::jsonb then
    raise sqlstate 'PT426' using message='update required';
  end if;
  if include_life then groups := groups || private_keys; end if;
  select coalesce(jsonb_agg(e),'[]') into hidden from jsonb_array_elements(stored->'deletions') e
    where not include_life and e->>'group'=any(private_keys);
  visible := stored;
  if not include_life then
    visible := (stored - private_keys) || jsonb_build_object('deletions',
      (select coalesce(jsonb_agg(e),'[]') from jsonb_array_elements(stored->'deletions') e
       where e->>'group'=any(groups)));
  end if;
  if payload is null and expected is null then
    return jsonb_build_object('revision',rev,'payload',visible);
  end if;
  if expected is null or payload is null or jsonb_typeof(payload) <> 'object'
    or payload->'version' is distinct from '2'::jsonb
    or payload - groups - 'version' - 'deletions' <> '{}'::jsonb
    or octet_length(payload::text)>2097152 then raise invalid_parameter_value; end if;
  if rev <> expected then raise sqlstate 'PT409' using message='revision conflict'; end if;
  foreach k in array array_append(groups,'deletions') loop
    if jsonb_typeof(payload->k) is distinct from 'array' then raise invalid_parameter_value; end if;
    for row_data in select value from jsonb_array_elements(payload->k) loop
      rid := (row_data->>'id')::uuid;
      if rid is null or rid=any(ids) or coalesce(row_data->>'source','') not in ('user','ai','import','system')
        or coalesce(row_data->>'updatedAt','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}(\.[0-9]{1,9})?Z$'
        or coalesce(row_data->>'createdAt','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}(\.[0-9]{1,9})?Z$'
        or row_data ? 'archived' then raise invalid_parameter_value; end if;
      stamp := (row_data->>'updatedAt')::timestamptz;
      if (row_data->>'createdAt')::timestamptz > stamp then raise invalid_parameter_value; end if;
      if k='deletions' then
        if not (coalesce(row_data->>'group','')=any(groups))
          or row_data->>'deletedAt' is distinct from row_data->>'updatedAt'
          or row_data - array['group','id','createdAt','updatedAt','deletedAt','source'] <> '{}'::jsonb
          then raise invalid_parameter_value; end if;
      elsif row_data->>'deletedAt' is not null
        or (k in ('tasks','nodes') and btrim(coalesce(row_data->>'title',''))='')
        then raise invalid_parameter_value;
      end if;
      ids := array_append(ids,rid);
      stamps := stamps || jsonb_build_object(rid::text,jsonb_build_array(row_data->>'updatedAt',k,
        case when k='deletions' then row_data->>'group' else k end));
    end loop;
  end loop;
  -- Require a complete, already merged projection. Missing IDs cannot silently erase rows.
  foreach k in array array_append(groups,'deletions') loop
    for row_data in select value from jsonb_array_elements(visible->k) loop
      rid := (row_data->>'id')::uuid;
      stamp := (stamps->rid::text->>0)::timestamptz;
      if stamp is null or stamp < (row_data->>'updatedAt')::timestamptz
        or stamps->rid::text->>2 is distinct from (case when k='deletions' then row_data->>'group' else k end)
        or (k='deletions' and stamps->rid::text->>1 <> 'deletions' and stamp <= (row_data->>'updatedAt')::timestamptz)
        then raise sqlstate 'PT409' using message='incomplete merge'; end if;
    end loop;
  end loop;
  stored := stored || payload || jsonb_build_object('deletions',(payload->'deletions') || hidden);
  if octet_length(stored::text)>2097152 then raise invalid_parameter_value; end if;
  update parcel_private.accounts set snapshot_v2=stored,revision_v2=rev+1 where uid=who;
  return jsonb_build_object('revision',rev+1,'payload',payload);
end $$;
revoke all on function public.parcel_sync_v2(boolean,bigint,jsonb) from public, anon;
grant execute on function public.parcel_sync_v2(boolean,bigint,jsonb) to authenticated;
