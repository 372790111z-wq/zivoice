// Copy this script as dbtest/pipe.mjs beside temporary @electric-sql/pglite 0.6.4.
// From the parent containing src/ run node dbtest/pipe.mjs --sql, or run the native test binary.
import { PGlite } from '@electric-sql/pglite'
import fs from 'node:fs'
import assert from 'node:assert/strict'
import {randomUUID as uuid} from 'node:crypto'
let db=new PGlite(), [a,b,c]=[uuid(),uuid(),uuid()], sa=uuid(),sb=uuid(),sc=uuid()
let query=async(q,args=[])=>(await db.query(q,args)).rows[0]?.x
let auth=async(u,s)=>query("select set_config('test.uid',$1,false), set_config('test.sid',$2,false)",[u,s])
let denied=async(p,code)=>{let e;try{await p}catch(x){e=x};if(!e||code&&code!==e.code)throw e||Error('unexpected success '+code)}
let rpc=(op,peer=null,proof=null,out=null,purpose='merge',pair=null)=>query('select public.zv_pair($1,$2,$3,$4,$5,$6) x',[op,purpose,peer,proof,out,pair])
let ia=uuid(),ib=uuid()
let exchange=(op='read',epoch=null,rev=null,patch=null,i=ia)=>query("select public.zv_exchange_v3($1,'Mac',array['words','style'],$2,$3,$4,epoch=>$5) x",[op,i,rev,patch,epoch])
let word=id=>({id,text:'Alpha',deleted:false})
try {
await db.exec(`create role authenticated;create role anon;create schema auth;
 create table auth.users(id uuid primary key,created_at timestamptz default now(),deleted_at timestamptz,banned_until timestamptz);
 create table auth.identities(user_id uuid,provider text);create table auth.sessions(id uuid primary key,user_id uuid,created_at timestamptz default now(),not_after timestamptz);
 create function auth.uid() returns uuid language sql as $$ select current_setting('test.uid')::uuid $$;
 create function auth.jwt() returns jsonb language sql as $$ select jsonb_build_object('session_id',current_setting('test.sid')) $$;
 insert into auth.users(id) values ('${a}'),('${b}'),('${c}');insert into auth.identities values ('${a}','github'),('${b}','google'),('${c}','google');insert into auth.sessions(id,user_id) values ('${sa}','${a}'),('${sb}','${b}'),('${sc}','${c}');`)
const dir='src/supabase/migrations/'
for(let f of fs.readdirSync(dir).filter(x=>x.endsWith('.sql')).sort())await db.exec(fs.readFileSync(dir+f,'utf8'))
if(process.argv.includes('--sql')){
await db.exec('set role anon');await denied(rpc('status'),'42501');await db.exec('set role authenticated')
await auth(a,sa)
await denied(query('select * from zv_private.pair_history'),'42501')
const d={id:uuid()},f={id:uuid()},docA={words:[word(uuid())],edits:[d],habits:[]},docB={words:[word(uuid())],edits:[d,f],habits:[]}
assert.equal((await exchange()).revision,0)
await exchange('write',null,0,docA)
await auth(b,sb);await exchange('write',null,0,docB,ib)
const proof=(await rpc('prove',a)).ticket
await auth(c,sc);await denied(rpc('preview',b,proof),'42501')
await auth(a,sa);await denied(rpc('preview',b,uuid()),'42501')
let pre=await rpc('preview',b,proof);assert.deepEqual(pre.left,docA);assert.deepEqual(pre.right,docB)
await denied(rpc('commit',b,proof,docA),'P0001')
await denied(rpc('commit',b,proof,docB),'P0001')
const combined={...docB,foldedWords:[docA.words[0].id]}
await denied(rpc('commit',b,proof,{...combined,edits:[d]}),'P0001')
let done=await rpc('commit',b,proof,combined)
await denied(rpc('commit',b,proof,docB),'42501')
assert.equal((await rpc('status')).partner,b)
assert.equal((await exchange()).devices.length,2)
await denied(query("select public.zv_exchange_v1('read','Mac',array['style'])"),'PT409')
await auth(b,sb);let shared=await exchange('read',null,null,null,ib)
assert.equal(shared.principal,a);assert.equal(shared.profile.edits.length,2)
await denied(exchange('write',null,shared.revision,docA,ib),'PT409')
let req=await rpc('prove',a,null,null,'split')
await auth(a,sa)
let preview=await rpc('preview',b,req.ticket,null,'split',done.epoch)
assert.deepEqual(preview.left,docA)
await exchange('write',done.epoch,done.revision,{words:[],habits:[],edits:[{id:uuid()}]})
await denied(rpc('commit',b,req.ticket,null,'split',done.epoch),'PT409')
await db.exec('reset role');sb=uuid();await query("insert into auth.sessions(id,user_id)values($1,$2)",[sb,b]);await db.exec('set role authenticated')
await auth(b,sb);req=await rpc('prove',a,null,null,'split')
await auth(a,sa)
const reread=await rpc('preview',b,req.ticket,null,'split',done.epoch)
assert.equal(reread.revision,done.revision+1)
let split=await rpc('commit',b,req.ticket,null,'split',done.epoch)
assert.deepEqual((await exchange()).profile,docA)
await denied(exchange('write',done.epoch,split.revision,docB),'PT409')
await auth(b,sb);assert.deepEqual((await exchange('read',null,null,null,ib)).profile,docB)
await auth(c,sc);assert.equal((await exchange()).revision,0)
await db.exec('reset role')
assert.equal(await query("select jsonb_array_length(combined->'edits') as x from zv_private.pair_history"),3)
// An old primary needs a previously registered installation and a new, independent login.
await db.exec("update auth.sessions set created_at=now()-interval '2 hours' where user_id='"+a+"'")
const bind=(op,device=ia,nonce=null,ticket=null)=>query("select public.zv_bind($1,$2,'google',$3,$4) x",[op,device,nonce,ticket])
await db.exec('set role authenticated');await auth(a,sa)
await denied(bind('start',uuid()),'42501')
let start=await bind('start');assert.equal(start.local,true)
await auth(c,sc);let oldTicket=await rpc('prove',a)
await auth(a,sa);await denied(bind('attach',ia,start.nonce,oldTicket.ticket),'42501')
await denied(rpc('preview',c,oldTicket.ticket),'42501')
await db.exec('reset role')
const newer=uuid()
await query('insert into auth.sessions(id,user_id) values($1,$2)',[newer,b])
await db.exec('set role authenticated');await auth(b,newer)
let ticket=(await rpc('prove',a)).ticket
await auth(a,sa)
await denied(bind('attach',ia,uuid(),ticket),'42501')
assert.equal((await bind('attach',ia,start.nonce,ticket)).newIdentity,false)
await denied(bind('attach',ia,start.nonce,ticket),'42501')
assert.equal((await rpc('preview',b,ticket)).user,a)
await db.exec('reset role')
await query('update zv_private.devices set revoked=true where sid=$1',[sa])
await db.exec('set role authenticated')
await denied(rpc('commit',b,ticket,combined),'42501')
await denied(bind('start'),'42501')
console.log('PASS active registered installation, session age, old issuer refused, wrong request, replay, revocation')
console.log('PASS simulated old/new, dual proof, wrong owner, missing receipts, concurrent write, replay, merged write, rollback, archived delta, unrelated account')
}else{
const readline=await import("node:readline")
const ids=new Map()
let key, same=false, extra=null
for await(const line of readline.createInterface({input:process.stdin})){
 const [path,q,token]=JSON.parse(line)
 try{
 if(line.includes('never-transfer'))throw Error('private text')
 let out={}
 if(path.includes('grant_type=pkce')){
   if(q.auth_code==='same'){
     same=true;await query("insert into auth.identities values($1,'github')",[b])
   }
   if(q.auth_code==='fresh'){
     extra=uuid();await query("insert into auth.users(id)values($1)",[extra]);await query("insert into auth.identities values($1,'google')",[extra])
   }
   let user=q.auth_code==='github'?a:q.auth_code==='fresh'?extra:b,session=uuid()
   await db.query("insert into auth.sessions(id,user_id) values($1,$2)",[session,user])
   ids.set(session,[user,session])
   out={user:{id:user,email:(q.auth_code==='same'?'google':q.auth_code)+'@example.com'},access_token:session,refresh_token:uuid(),expires_at:Date.now()/1000+1200}
 }else if(path==='fixture/age'){
   await query("update auth.sessions set created_at=now()-interval '2 hours' where id=$1",[token])
 }else if(path.endsWith('settings'))out={external:{google:true,github:true}}
 else if(path.endsWith('user')){
   const [u]=ids.get(token),provider=u===a?'github':'google'
   out={id:u,email:provider+'@example.com',identities:[{provider,user_id:u,identity_id:u}]}
   if(same&&u===b)out.identities.push({provider:'github',user_id:b,identity_id:c})
 }else if(path.includes('logout')){await db.query('delete from auth.sessions where id=$1',[token])}
 else{
 const [u,session]=ids.get(token)
 await auth(u,session);await db.exec('set role authenticated')
 const keys=Object.keys(q)
 if(!path.match(/^rest[/]v1[/]rpc[/]zv_(bind|pair|exchange_v3)$/)||!keys.every(k=>/^[a-z_]+$/.test(k)))throw Error('route')
 out=await query('select public.'+path.split('/').pop()+'('+keys.map((k,i)=>k+'=>$'+(i+1)).join(',')+') x',keys.map(k=>q[k]))
 }
 console.log(JSON.stringify(out))
 }catch(e){console.log(JSON.stringify({fault:e.message}))}
 finally{await db.exec('reset role')}
}
}
}catch(e){console.error(e.message,e.code,e.where,e.position,e.stack?.slice(0,210));process.exitCode=1}finally{await db.close()}
