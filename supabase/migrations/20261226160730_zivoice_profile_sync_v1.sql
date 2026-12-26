begin;
create schema if not exists zv_private;
revoke all on schema zv_private from public, anon, authenticated;
create table zv_private.profile (
 owner uuid primary key references auth.users(id) on delete cascade,
 rev bigint not null default 0, words jsonb not null default '[]',
 habits jsonb not null default '[]', edits jsonb not null default '[]',
 constraint bounded_profile check (jsonb_array_length(words)<=5000 and
 jsonb_array_length(habits)<=64 and jsonb_array_length(edits)<=20000 and
 octet_length(words::text)+octet_length(habits::text)+octet_length(edits::text)<=6291456)
);
create table zv_private.devices (
 owner uuid not null references auth.users(id) on delete cascade,
 sid uuid not null, id uuid not null default gen_random_uuid(), label text not null,
 seen timestamptz not null default now(), revoked boolean not null default false,
 primary key(owner,sid), unique(owner,id)
);
alter table zv_private.profile enable row level security;
alter table zv_private.devices enable row level security;
revoke all on zv_private.profile,zv_private.devices from public,anon,authenticated;

-- All operations serialize on one authenticated user's row. No caller-supplied owner.
create function public.zv_exchange_v1(op text, device text, scopes text[], expected bigint default null,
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
 into peers from zv_private.devices where owner=u and not revoked;
 return jsonb_build_object('user',u,'revision',p.rev,'devices',peers,
    'unchanged',op='read' and expected is not distinct from p.rev,
    'profile',case when op<>'read' or expected is not distinct from p.rev then null
      else jsonb_build_object('words',case when 'words'=any(scopes) then p.words else '[]'::jsonb end,
        'habits',case when 'style'=any(scopes) then p.habits else '[]'::jsonb end,
        'edits',case when 'style'=any(scopes) then p.edits else '[]'::jsonb end) end);
end $$;
revoke all on function public.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) from public,anon;
grant execute on function public.zv_exchange_v1(text,text,text[],bigint,jsonb,uuid) to authenticated;
commit;
