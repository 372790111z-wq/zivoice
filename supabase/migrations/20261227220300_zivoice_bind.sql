-- Application-level association. No auth account, identity or session is moved.
create table zv_private.bind_request(
 nonce uuid primary key default gen_random_uuid(), actor uuid not null, sid uuid not null,
 installation uuid not null, provider text not null, started timestamptz not null default clock_timestamp(),
 expires timestamptz not null default clock_timestamp()+interval '10 minutes', proof_id uuid unique,
 unique(actor,sid));
alter table zv_private.bind_request enable row level security;
revoke all on zv_private.bind_request from public,anon,authenticated;
create index bind_expiry on zv_private.bind_request(expires);

create function zv_private.zv_bind(op text, installation_id uuid, method text default null,
 request_id uuid default null, proof uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 u uuid:=auth.uid(); sid0 uuid:=(auth.jwt()->>'session_id')::uuid;
 birth timestamptz; r zv_private.bind_request; t zv_private.pair_grant; p zv_private.profile;
begin
 if u is null or sid0 is null or installation_id is null or coalesce((auth.jwt()->>'is_anonymous')::boolean,false)
 then raise insufficient_privilege; end if;
 select s.created_at into strict birth from auth.sessions s join auth.users a on a.id=s.user_id
 where s.id=sid0 and s.user_id=u and (s.not_after is null or s.not_after>clock_timestamp())
 and a.deleted_at is null and (a.banned_until is null or a.banned_until<clock_timestamp());
 if birth is null or not exists(select 1 from zv_private.devices d where d.owner=u and d.sid=sid0
  and d.installation=installation_id and not d.revoked) then raise insufficient_privilege; end if;
 select * into strict p from zv_private.profile where owner=u;
 if op='methods' then
   return jsonb_build_object('user',u,'partner',p.partner,'providers',coalesce(
     (select jsonb_agg(distinct provider) from auth.identities where user_id=p.partner and provider in ('google','github','email')),'[]'::jsonb));
 end if;
 if op='start' then
   if method is null or method not in ('google','github','email') or (method='email' and p.partner is null)
   then raise insufficient_privilege;end if;
   delete from zv_private.bind_request where expires<=clock_timestamp() or (actor=u and sid=sid0);
   insert into zv_private.bind_request(actor,sid,installation,provider) values(u,sid0,installation_id,method) returning * into r;
   return jsonb_build_object('user',u,'nonce',r.nonce,'local',birth<clock_timestamp()-interval '10 minutes');
 end if;
 select * into r from zv_private.bind_request where nonce=request_id and actor=u and sid=sid0 and installation=installation_id
 and expires>clock_timestamp() and proof_id is null for update;
 if not found or op is distinct from 'attach' or proof is null then raise insufficient_privilege;end if;
 select * into t from zv_private.pair_grant g where g.ticket=proof and g.recipient=u and g.recipient_sid is null
   and g.expires>clock_timestamp() and g.issuer<>u for update;
 if not found or (t.purpose='merge' and p.partner is not null) or (t.purpose='split' and p.partner is distinct from t.issuer)
   or not exists(select 1 from auth.sessions s join auth.users a on a.id=s.user_id where s.id=t.issuer_sid
     and s.user_id=t.issuer and s.created_at>=r.started and (s.not_after is null or s.not_after>clock_timestamp())
     and a.deleted_at is null and (a.banned_until is null or a.banned_until<clock_timestamp()))
   or not exists(select 1 from auth.identities where user_id=t.issuer and provider=r.provider)
 then raise insufficient_privilege;end if;
 update zv_private.bind_request set proof_id=t.ticket where nonce=r.nonce;
 return jsonb_build_object('user',u,'peer',t.issuer,'newIdentity',
    t.purpose='merge' and exists(select 1 from auth.users where id=t.issuer and created_at>=r.started)
    and (select count(*) from auth.identities where user_id=t.issuer)=1
    and not exists(select 1 from zv_private.profile where owner=t.issuer)
    and not exists(select 1 from zv_private.devices where owner=t.issuer));
end $$;
revoke all on function zv_private.zv_bind(text,uuid,text,uuid,uuid) from public,anon;
grant execute on function zv_private.zv_bind(text,uuid,text,uuid,uuid) to authenticated;
create function public.zv_bind(op text, installation_id uuid, method text default null,
 request_id uuid default null, proof uuid default null)
returns jsonb language sql security invoker set search_path='' as $$
 select zv_private.zv_bind(op,installation_id,method,request_id,proof)
$$;
revoke all on function public.zv_bind(text,uuid,text,uuid,uuid) from public,anon;
grant execute on function public.zv_bind(text,uuid,text,uuid,uuid) to authenticated;

create or replace function zv_private.zv_pair(op text, purpose text default null, peer uuid default null,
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
 if op in ('preview','commit') and proof is not null then
   if exists(select 1 from zv_private.bind_request where proof_id=proof) then
     select exists(select 1 from zv_private.bind_request r join zv_private.devices d
       on d.owner=r.actor and d.sid=r.sid and d.installation=r.installation and not d.revoked
       join auth.users a on a.id=r.actor and a.deleted_at is null
       where r.actor=u and r.sid=sid0 and r.proof_id=proof and r.expires>clock_timestamp()
        and (a.banned_until is null or a.banned_until<clock_timestamp())) into fresh;
   end if;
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
