-- Existing clients keep using v1. No historical rows are rewritten.
alter table zv_private.devices
 add column installation uuid,
 add column unit_id uuid,
 add column nickname text,
 add column reported jsonb;
create function zv_private.zv_exchange_v2(op text, device text, scopes text[], installation_id uuid,
 expected bigint default null, patch jsonb default null, target uuid default null,
 new_name text default null, report jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid := auth.uid(); s uuid := (auth.jwt()->>'session_id')::uuid;
 response jsonb; mine zv_private.devices; previous zv_private.devices; peers jsonb;
begin
 if u is null or s is null or installation_id is null or op is null or op not in ('read','write','remove','rename')
 then raise exception 'Login required' using errcode='42501'; end if;
 if report is not null and (jsonb_typeof(report)<>'object' or octet_length(report::text)>256 or
    (report - array['words','style','paused','items','changes','issues']) <> '{}'::jsonb)
 then raise exception 'Invalid report'; end if;
 if report is not null and (not (report ?& array['words','style','paused']) or exists (
    select 1 from jsonb_each(report) as f(k,v)
    where case when k in ('items','changes','issues') then jsonb_typeof(v)<>'number' or v::text !~ '^[0-9]{1,9}$'
               else jsonb_typeof(v)<>'boolean' end))
 then raise exception 'Invalid report fields'; end if;
 -- v1 verifies the live non-anonymous session, revocation, scopes and optimistic revision,
 -- and holds the owner's profile lock until the surrounding transaction commits.
 response := zv_private.zv_exchange_v1(case when op in ('remove','rename') then 'read' else op end,
    device,scopes,expected,patch,null);
 select * into strict mine from zv_private.devices where owner=u and sid=s and not revoked;
 if mine.installation is null then
   select * into previous from zv_private.devices where owner=u and installation=installation_id
     order by seen desc limit 1;
   update zv_private.devices set installation=installation_id,unit_id=coalesce(previous.unit_id,mine.id),
     nickname=coalesce(mine.nickname,previous.nickname)
     where owner=u and sid=s returning * into mine;
 end if;
 if report is not null and mine.reported is distinct from report then
   update zv_private.devices set reported=report where owner=u and sid=s;
 end if;
 if op='rename' then
   if new_name is null or char_length(btrim(new_name)) not between 1 and 30 or new_name ~ '[[:cntrl:]]'
   then raise exception 'Invalid name'; end if;
   if exists(select 1 from zv_private.devices where owner=u and not revoked and coalesce(unit_id,id)<>target
       and lower(coalesce(nickname,label))=lower(btrim(new_name)))
   then raise exception 'Duplicate name' using errcode='PT422'; end if;
   update zv_private.devices set nickname=btrim(new_name)
     where owner=u and coalesce(unit_id,id)=target and not revoked;
   if not found then raise exception 'Missing device'; end if;
 elsif op='remove' then
   update zv_private.devices set revoked=true where owner=u and coalesce(unit_id,id)=target
     and target<>mine.unit_id and not revoked;
   if not found then raise exception 'Missing device'; end if;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',q.unit,'current',q.unit=mine.unit_id,
   'name',coalesce(q.nickname,q.label),'model',q.label,'seen',extract(epoch from q.seen),
   'report',q.reported) order by q.seen desc),'[]'::jsonb) into peers
 from (select distinct on (coalesce(d.unit_id,d.id)) coalesce(d.unit_id,d.id) as unit,d.*
    from zv_private.devices d where d.owner=u and not d.revoked and
    exists(select 1 from auth.sessions live where live.id=d.sid and live.user_id=u)
    order by coalesce(d.unit_id,d.id),(d.sid=s) desc,d.seen desc) q;
 return response || jsonb_build_object('devices',peers);
end $$;
revoke all on function zv_private.zv_exchange_v2(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb) from public,anon;
grant execute on function zv_private.zv_exchange_v2(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb) to authenticated;
create function public.zv_exchange_v2(op text, device text, scopes text[], installation_id uuid,
 expected bigint default null, patch jsonb default null, target uuid default null,
 new_name text default null, report jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$
 select zv_private.zv_exchange_v2(op,device,scopes,installation_id,expected,patch,target,new_name,report)
$$;
revoke all on function public.zv_exchange_v2(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb) from public,anon;
grant execute on function public.zv_exchange_v2(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb) to authenticated;
