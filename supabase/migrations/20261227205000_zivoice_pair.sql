-- Link two existing profiles without moving or deleting any auth identity.
alter table zv_private.profile add column pair_epoch uuid, add column partner uuid, add column principal uuid,
 add constraint pair_shape check ((partner is null and principal is null) or
 (partner is not null and partner<>owner and principal is not null and principal in (partner,owner) and pair_epoch is not null));
create table zv_private.pair_history(
 id uuid primary key, a uuid not null,b uuid not null, created timestamptz not null default now(),
 original_a jsonb not null,original_b jsonb not null,closed timestamptz, combined jsonb);
create table zv_private.pair_grant(
 ticket uuid primary key default gen_random_uuid(), issuer uuid not null, recipient uuid not null,
 issuer_sid uuid not null unique, recipient_sid uuid, purpose text not null, expires timestamptz not null,
 a_rev bigint,b_rev bigint, a_epoch uuid,b_epoch uuid);
alter table zv_private.pair_grant enable row level security;
alter table zv_private.pair_history enable row level security;
revoke all on zv_private.pair_history,zv_private.pair_grant from public,anon,authenticated;
create index pair_expiry on zv_private.pair_grant(expires);
create function zv_private.pair_doc(p zv_private.profile) returns jsonb
language sql immutable set search_path='' as $$
 select jsonb_build_object('words',p.words,'habits',p.habits,'edits',p.edits)
$$;
revoke all on function zv_private.pair_doc(zv_private.profile) from public,anon,authenticated;

create function zv_private.zv_pair(op text, purpose text default null, peer uuid default null,
 proof uuid default null, result_profile jsonb default null, expected_pair uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid:=auth.uid(); sid0 uuid:=(auth.jwt()->>'session_id')::uuid; t zv_private.pair_grant;
 me zv_private.profile; other zv_private.profile; h zv_private.pair_history;
 v uuid; pa jsonb; pb jsonb; combined_data jsonb; r bigint; fresh boolean; units jsonb;
begin
 if u is null or sid0 is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,false) then raise insufficient_privilege; end if;
 select created_at>=clock_timestamp()-interval '10 minutes' into fresh from auth.sessions
 where id=sid0 and user_id=u and (not_after is null or not_after>clock_timestamp());
 if not found or exists(select 1 from zv_private.devices where owner=u and sid=sid0 and revoked) then raise insufficient_privilege; end if;
 if op='status' then
   select * into me from zv_private.profile where owner=u;
   return jsonb_build_object('user',u,'partner',me.partner,'epoch',me.pair_epoch,'principal',me.principal);
 end if;
 if fresh is not true or peer is null or peer=u or purpose is null or purpose not in ('merge','split') then raise insufficient_privilege; end if;
 if op='prove' then
   delete from zv_private.pair_grant where expires<=clock_timestamp();
   insert into zv_private.pair_grant(issuer,recipient,issuer_sid,purpose,expires)
    values(u,peer,sid0,purpose,clock_timestamp()+interval '8 minutes')
    returning ticket into v;
   return jsonb_build_object('ticket',v);
 end if;
 select * into t from zv_private.pair_grant where ticket=proof and issuer=peer and recipient=u
   and pair_grant.purpose=zv_pair.purpose and (recipient_sid is null or recipient_sid=sid0) for update;
 if not found or t.expires<=clock_timestamp() or not exists(
   select 1 from auth.sessions where user_id=peer and id=t.issuer_sid and created_at>=clock_timestamp()-interval '10 minutes'
   and (not_after is null or not_after>clock_timestamp()))
   or exists(select 1 from zv_private.devices where owner=peer and sid=t.issuer_sid and revoked)
 then raise insufficient_privilege; end if;
 insert into zv_private.profile(owner) select x from unnest(array[u,peer]) as x order by x on conflict do nothing;
 perform 1 from zv_private.profile where owner in (u,peer) order by owner for update;
 select * into strict me from zv_private.profile where owner=u;
 select * into strict other from zv_private.profile where owner=peer;
 if purpose='merge' then
   if me.partner is not null or other.partner is not null then raise exception 'Already linked' using errcode='PT409'; end if;
   pa=zv_private.pair_doc(me);pb=zv_private.pair_doc(other);
 else
   if me.partner is distinct from peer or other.partner is distinct from u or me.pair_epoch is distinct from expected_pair
     or me.pair_epoch is distinct from other.pair_epoch then raise insufficient_privilege; end if;
   select * into strict h from zv_private.pair_history where id=me.pair_epoch and closed is null
     and ((a=u and b=peer) or (b=u and a=peer)) for update;
   pa=case when h.a=u then h.original_a else h.original_b end;
   pb=case when h.a=u then h.original_b else h.original_a end;
   combined_data=case when h.a=u then zv_private.pair_doc(me) else zv_private.pair_doc(other) end;
 end if;
 if op='preview' and t.recipient_sid is null then
   update zv_private.pair_grant set a_rev=me.rev,b_rev=other.rev,a_epoch=me.pair_epoch,b_epoch=other.pair_epoch,recipient_sid=sid0 where ticket=t.ticket;
   select jsonb_build_array(count(distinct unit) filter(where owner=u),count(distinct unit) filter(where owner=peer),count(distinct unit))
    into units from (select d.owner,coalesce(d.unit_id,d.id) unit from zv_private.devices d
     join auth.sessions live on live.id=d.sid and live.user_id=d.owner where d.owner in (u,peer) and not d.revoked) q;
   return jsonb_build_object('user',u,'peer',peer,'left',pa,'right',pb,'units',units,
    'created',extract(epoch from h.created),'current',combined_data,'revision',case when me.principal=peer then other.rev else me.rev end);
 end if;
 if op is distinct from 'commit' or t.recipient_sid is distinct from sid0 or t.a_rev is distinct from me.rev or t.b_rev is distinct from other.rev
    or t.a_epoch is distinct from me.pair_epoch or t.b_epoch is distinct from other.pair_epoch then
    raise exception 'Preview changed' using errcode='PT409'; end if;
 v=gen_random_uuid();r=greatest(me.rev,other.rev)+1;
 if purpose='merge' then
   if result_profile is null or jsonb_typeof(result_profile)<>'object' or
    not(result_profile ?& array['words','habits','edits']) or (result_profile-array['words','habits','edits','foldedWords','foldedHabits'])<>'{}'::jsonb
    or exists(select 1 from jsonb_each(result_profile) where jsonb_typeof(value)<>'array')
    then raise exception 'Invalid profile';end if;
   -- Require an exact partition of source identities. No new, repeated or unaccounted IDs.
   if jsonb_array_length(result_profile->'words')>5000 or jsonb_array_length(result_profile->'habits')>64
      or jsonb_array_length(result_profile->'edits')>20000 then raise exception 'Profile limits'; end if;
   if exists(
     with inputs as (
       select distinct k, (e->>'id')::uuid id from unnest(array['words','habits']) f(k)
       cross join lateral jsonb_array_elements((pa->k)||(pb->k)) j(e)
     ), outputs as (
       select k,(e->>'id')::uuid id from unnest(array['words','habits']) f(k)
       cross join lateral jsonb_array_elements(result_profile->k) j(e)
       union all select 'words', e::uuid from jsonb_array_elements_text(result_profile->'foldedWords') j(e)
       union all select 'habits', e::uuid from jsonb_array_elements_text(result_profile->'foldedHabits') j(e)
     )
     select 1 from inputs i full join outputs o using(k,id)
     group by k,id having count(i.id)<>1 or count(o.id)<>1
   ) then raise exception 'Unaccounted identity'; end if;
   -- Reject missing or divergent learning receipts. Store the original JSON, including precision.
   if exists(select 1 from jsonb_array_elements(me.edits||other.edits) as x(e) group by (e->>'id')::uuid
       having (e->>'id')::uuid is null or count(distinct e)>1)
   then raise exception 'Invalid receipts';end if;
   if (select count(distinct (e->>'id')::uuid) from jsonb_array_elements(me.edits||other.edits) x(e))
       <>jsonb_array_length(result_profile->'edits')
      or exists((select (e->>'id')::uuid from jsonb_array_elements(me.edits||other.edits) x(e))
       except (select (e->>'id')::uuid from jsonb_array_elements(result_profile->'edits') x(e)))
   then raise exception 'Incomplete receipts';end if;
   insert into zv_private.pair_history(id,a,b,original_a,original_b) values(v,u,peer,pa,pb);
   update zv_private.profile set rev=r,principal=u,pair_epoch=v,partner=peer,words=result_profile->'words',
     habits=result_profile->'habits',edits=(select coalesce(jsonb_agg(distinct e),'[]'::jsonb)
        from jsonb_array_elements(me.edits||other.edits) x(e)) where owner=u;
   update zv_private.profile set rev=r,principal=u,pair_epoch=v,partner=u where owner=peer;
 else
   update zv_private.pair_history set closed=now(),combined=combined_data where id=h.id;
   update zv_private.profile set rev=r,principal=null,pair_epoch=v,partner=null,words=pa->'words',habits=pa->'habits',edits=pa->'edits' where owner=u;
   update zv_private.profile set rev=r,principal=null,pair_epoch=v,partner=null,words=pb->'words',habits=pb->'habits',edits=pb->'edits' where owner=peer;
 end if;
 delete from zv_private.pair_grant where ticket=t.ticket;
 return jsonb_build_object('user',u,'epoch',v,'revision',r);
end $$;
revoke all on function zv_private.zv_pair(text,text,uuid,uuid,jsonb,uuid) from public,anon;
grant execute on function zv_private.zv_pair(text,text,uuid,uuid,jsonb,uuid) to authenticated;
create function public.zv_pair(op text, purpose text default null, peer uuid default null,proof uuid default null,
 result_profile jsonb default null, expected_pair uuid default null)
returns jsonb language sql security invoker set search_path='' as $$
 select zv_private.zv_pair(op,purpose,peer,proof,result_profile,expected_pair)
$$;
revoke all on function public.zv_pair(text,text,uuid,uuid,jsonb,uuid) from public,anon;
grant execute on function public.zv_pair(text,text,uuid,uuid,jsonb,uuid) to authenticated;

create or replace function zv_private.zv_exchange_v1(op text, device text, scopes text[], expected bigint default null,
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
 if p.pair_epoch is not null then raise exception 'Update ZiVoice before syncing this account' using errcode='PT409'; end if;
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


create function zv_private.zv_exchange_v3(op text, device text, scopes text[], installation_id uuid,
 expected bigint default null, patch jsonb default null, target uuid default null,
 new_name text default null, report jsonb default null, epoch uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid := auth.uid(); s uuid := (auth.jwt()->>'session_id')::uuid;
 response jsonb; p zv_private.profile; own zv_private.profile; grp uuid[]; d0 zv_private.devices; mine zv_private.devices; previous zv_private.devices; peers jsonb;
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
 if u is null or s is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,false)
   or not exists(select 1 from auth.sessions where id=s and user_id=u and (not_after is null or not_after>clock_timestamp()))
   then raise exception 'Login required' using errcode='42501'; end if;
 if op is null or op not in ('read','write','remove','rename') or device is null or device !~ '^Mac( M[0-9]{1,2})?$'
   or scopes is null or not scopes <@ array['words','style']::text[]
   then raise exception 'Invalid parameters'; end if;
 insert into zv_private.profile(owner) values(u) on conflict do nothing;
 -- Use the same owner order as commit, including a secondary device syncing during split.
 select * into strict own from zv_private.profile where owner=u;
 perform 1 from zv_private.profile where owner in (u,own.partner) order by owner for update;
 select * into strict own from zv_private.profile where owner=u;
 if own.pair_epoch is null and epoch is null then
   return zv_private.zv_exchange_v2(op,device,scopes,installation_id,expected,patch,target,new_name,report);
 end if;
 if epoch is distinct from own.pair_epoch and op<>'read' then raise exception 'Account changed' using errcode='PT409'; end if;
 grp=array_remove(array[u,own.partner],null);
 select * into strict p from zv_private.profile where owner=coalesce(own.principal,u) for update;
 if p.pair_epoch is distinct from own.pair_epoch then raise insufficient_privilege;end if;
 if own.pair_epoch is distinct from epoch then expected=null; end if;
 insert into zv_private.devices(owner,sid,label) values(u,s,device) on conflict do nothing;
 select * into strict d0 from zv_private.devices where owner=u and sid=s;
 if d0.revoked then raise exception 'Device removed' using errcode='42501'; end if;
 if d0.seen<now()-interval '5 minutes' then
   update zv_private.devices set seen=now() where owner=u and sid=s;
 end if;
 if op='write' then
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
    where owner=p.owner returning * into p;
 end if;
 response := jsonb_build_object('user',u,'epoch',own.pair_epoch,'partner',own.partner,'principal',own.principal,'revision',p.rev,
    'unchanged',op='read' and expected is not distinct from p.rev,
    'profile',case when op<>'read' or expected is not distinct from p.rev then null
      else jsonb_build_object('words',case when 'words'=any(scopes) then p.words else '[]'::jsonb end,
        'habits',case when 'style'=any(scopes) then p.habits else '[]'::jsonb end,
        'edits',case when 'style'=any(scopes) then p.edits else '[]'::jsonb end) end);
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
   if exists(select 1 from zv_private.devices where owner=any(grp) and not revoked and coalesce(unit_id,id)<>target
       and lower(coalesce(nickname,label))=lower(btrim(new_name)))
   then raise exception 'Duplicate name' using errcode='PT422'; end if;
   update zv_private.devices set nickname=btrim(new_name)
     where owner=any(grp) and coalesce(unit_id,id)=target and not revoked;
   if not found then raise exception 'Missing device'; end if;
 elsif op='remove' then
   update zv_private.devices set revoked=true where owner=any(grp) and coalesce(unit_id,id)=target
     and target<>mine.unit_id and not revoked;
   if not found then raise exception 'Missing device'; end if;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',q.unit,'current',q.unit=mine.unit_id,
   'name',coalesce(q.nickname,q.label),'model',q.label,'seen',extract(epoch from q.seen),
   'report',q.reported) order by q.seen desc),'[]'::jsonb) into peers
 from (select distinct on (coalesce(d.unit_id,d.id)) coalesce(d.unit_id,d.id) as unit,d.*
    from zv_private.devices d where d.owner=any(grp) and not d.revoked and
    exists(select 1 from auth.sessions live where live.id=d.sid and live.user_id=d.owner)
    order by coalesce(d.unit_id,d.id),(d.sid=s) desc,d.seen desc) q;
 return response || jsonb_build_object('devices',peers);
end $$;
revoke all on function zv_private.zv_exchange_v3(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb,uuid) from public,anon;
grant execute on function zv_private.zv_exchange_v3(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb,uuid) to authenticated;
create function public.zv_exchange_v3(op text, device text, scopes text[], installation_id uuid,
 expected bigint default null, patch jsonb default null, target uuid default null,
 new_name text default null, report jsonb default null, epoch uuid default null)
returns jsonb language sql security invoker set search_path='' as $$
 select zv_private.zv_exchange_v3(op,device,scopes,installation_id,expected,patch,target,new_name,report,epoch)
$$;
revoke all on function public.zv_exchange_v3(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb,uuid) from public,anon;
grant execute on function public.zv_exchange_v3(text,text,text[],uuid,bigint,jsonb,uuid,text,jsonb,uuid) to authenticated;
