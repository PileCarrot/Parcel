-- A token given to an assistant (ChatGPT, Claude) through the OAuth server is an ordinary signed-in token with a
-- client_id. Without this it could skip the MCP server and read meals and sleep, or use up the owner's AI quota.
-- The functions keep their names and behaviour for the app; the originals move out of reach.
alter function public.parcel_sync_v1(bigint,jsonb) set schema parcel_private;
alter function public.parcel_reserve_v1() set schema parcel_private;
alter function public.parcel_sync_v2(boolean,bigint,jsonb) set schema parcel_private;
revoke all on function parcel_private.parcel_sync_v1(bigint,jsonb), parcel_private.parcel_reserve_v1(),
  parcel_private.parcel_sync_v2(boolean,bigint,jsonb) from public, anon, authenticated;

create function parcel_private.from_assistant() returns boolean language sql stable set search_path = '' as $$
  select coalesce(auth.jwt()->>'client_id','') <> ''
$$;
revoke all on function parcel_private.from_assistant() from public, anon, authenticated;

create function public.parcel_sync_v1(expected bigint default null, payload jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if parcel_private.from_assistant() then raise insufficient_privilege; end if;
  return parcel_private.parcel_sync_v1(expected, payload);
end $$;

create function public.parcel_reserve_v1() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if parcel_private.from_assistant() then raise insufficient_privilege; end if;
  return parcel_private.parcel_reserve_v1();
end $$;

create function public.parcel_sync_v2(include_life boolean default false, expected bigint default null,
                                      payload jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if include_life and parcel_private.from_assistant() then raise insufficient_privilege; end if;
  return parcel_private.parcel_sync_v2(include_life, expected, payload);
end $$;

revoke all on function public.parcel_sync_v1(bigint,jsonb), public.parcel_reserve_v1(),
  public.parcel_sync_v2(boolean,bigint,jsonb) from public, anon;
grant execute on function public.parcel_sync_v1(bigint,jsonb), public.parcel_reserve_v1(),
  public.parcel_sync_v2(boolean,bigint,jsonb) to authenticated;
