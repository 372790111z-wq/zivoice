-- Explicit account isolation: only a narrowly scoped, authenticated invoker
-- is exposed to PostgREST. The two private relations remain inaccessible.
create function zv_private.zv_exchange_v1(op text, device text, scopes text[], expected bigint default null,
                                   patch jsonb default null, target uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid := auth.uid(); s uuid := (auth.jwt()->>'session_id')::uuid;
 p zv_private.profile; d zv_private.devices; peers jsonb;
begin
 if u is null or s is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,false)
   or not exists(select 1 from auth.sessions where id=s and user_id=u)
   then raise exception 'Login required' using errcode='42501'; end if;
 if op is null or op not in ('read','write','remove') or device is null or device !~ '^Mac( M[0-9]{1,2})?$'
   or scopes is null or not scopes <@ array['words','style']::text[]
   then raise exception 'Invalid parameters'; end if;
 insert into zv_private.profile(owner) values(u) on conflict do nothing;
 select * into strict p from zv_private.profile where owner=u for update;
 insert into zv_private.devices(owner,sid,label) values(u,s,device) on conflict do nothing;
 select * into strict d from zv_private.devices where owner=u and sid=s;
 if d.revoked then raise exception 'Device removed' using errcode='42501'; end if;
 if d.seen<now()-interval '5 minutes' then
   update zv_private.devices set seen=now() where owner=u and sid=s;
 end if;
 if op='remove' then
   update zv_private.devices set revoked=true where owner=u and id=target and sid<>s;
   if not found then raise exception 'Device not found'; end if;
 elsif op='write' then
   if expected is distinct from p.rev then raise exception 'Revision changed' using errcode='PT409'; end if;
   if patch is null or jsonb_typeof(patch)<>'object' or cardinality(scopes)=0
      or (patch - array['words','habits','edits']) <> '{}'::jsonb
      or (('words'=any(scopes)) is distinct from (patch?'words'))
      or (('style'=any(scopes)) is distinct from (patch?'habits'))
      or (('style'=any(scopes)) is distinct from (patch?'edits'))
      or exists(select 1 from jsonb_each(patch) where jsonb_typeof(value)<>'array')
   then raise exception 'Invalid sync document'; end if;
   if patch?'edits' and exists (
       select 1 from jsonb_array_elements(p.edits || (patch->'edits')) as r(value)
       group by (value->>'id')::uuid having count(*)>1 or (value->>'id')::uuid is null
   ) then raise exception 'Duplicate or missing edit identity'; end if;
   update zv_private.profile set rev=rev+1,words=coalesce(patch->'words',words),
    habits=coalesce(patch->'habits',habits),edits=edits || coalesce(patch->'edits','[]'::jsonb)
    where owner=u returning * into p;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',label,'current',sid=s,
    'seen',extract(epoch from seen)) order by seen desc),'[]'::jsonb)
 into peers from zv_private.devices as seen_device where owner=u and not revoked
  and exists(select 1 from auth.sessions live where live.id=seen_device.sid and live.user_id=u);
 return jsonb_build_object('user',u,'revision',p.rev,'devices',peers,
    'unchanged',op='read' and expected is not distinct from p.rev,
    'profile',case when op<>'read' or expected is not distinct from p.rev then null
      else jsonb_build_object('words',case when 'words'=any(scopes) then p.words else '[]'::jsonb end,
        'habits',case when 'style'=any(scopes) then p.habits else '[]'::jsonb end,
        'edits',case when 'style'=any(scopes) then p.edits else '[]'::jsonb end) end);
end $$;

revoke all on function zv_private.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) from public,anon;
grant usage on schema zv_private to authenticated;
grant execute on function zv_private.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) to authenticated;
create or replace function public.zv_exchange_v1(op text, device text, scopes text[], expected bigint default null,
        patch jsonb default null, target uuid default null)
returns jsonb language sql security invoker set search_path='' as $$
 select zv_private.zv_exchange_v1(op,device,scopes,expected,patch,target)
$$;
revoke all on function public.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) from public,anon;
grant execute on function public.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) to authenticated;
