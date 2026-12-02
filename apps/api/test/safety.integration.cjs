const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {mkdtemp,rm,access}=require('node:fs/promises');
const {tmpdir}=require('node:os');
const {join}=require('node:path');
const {Client}=require('pg');
const request=require('supertest');
const sharp=require('sharp');
const {io}=require('socket.io-client');
require('dotenv').config({quiet:true});
const {createApp}=require('../../../dist/app');
const {parseEnvironment}=require('../../../dist/config/environment');
const {createDataSource}=require('../../../dist/database/data-source');
const {token,digest,hashPassword}=require('../../../dist/accounts/crypto');
const {SafetyService}=require('../../../dist/safety/safety.service');
const {AvatarService}=require('../../../dist/profiles/avatar.service');
const {RealtimeService}=require('../../../dist/chat/realtime.service');
const {ProfilesService}=require('../../../dist/profiles/profiles.service');

test('safety, private feedback and irreversible account erasure',{timeout:120000},async t=>{
  const url=new URL(process.env.TEST_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));assert.ok(url.pathname.endsWith('_test'));
  const name=`vibin_it_${randomUUID().replaceAll('-','')}`;assert.match(name,/^vibin_it_[a-f0-9]{32}$/);
  const admin=new Client({connectionString:url.toString()});await admin.connect();
  const directory=await mkdtemp(join(tmpdir(),'vibin-safety-'));
  const password='Safety-test-password-123',hash=await hashPassword(password),sockets=[];
  let source,app,created=false;
  try {
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`);created=true;url.pathname=`/${name}`;
    const config=parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),DATABASE_QUERY_TIMEOUT_MS:'15000',AVATAR_DIRECTORY:directory});
    source=createDataSource(config);await source.initialize();await source.runMigrations();
    app=await createApp(config,false);await app.listen(0,'127.0.0.1');const api=request(app.getHttpServer());
    const base=`http://127.0.0.1:${app.getHttpServer().address().port}`;
    const call=(u,m,path)=>api[m]('/api/v1'+path).set('Authorization',`Bearer ${u.access}`);
    const block=(a,b)=>call(a,'put',`/me/blocks/${b.id}`).send({});
    const unblock=(a,b)=>call(a,'delete',`/me/blocks/${b.id}`);
    const send=(u,id,text='hello')=>call(u,'post',`/conversations/${id}/messages`).send({text,clientMessageId:randomUUID()});
    const feedback=(u,id,value)=>value===undefined?call(u,'get',`/conversations/${id}/meeting-feedback`):call(u,'put',`/conversations/${id}/meeting-feedback`).send({metInPerson:value});
    const report=(a,b,extra={},key=randomUUID())=>call(a,'post','/reports').set('Idempotency-Key',key).send({reportedUserId:b.id,reason:'spam',...extra});
    const erase=u=>call(u,'delete','/me').send({password});
    async function user(){const id=randomUUID(),u={id,email:`${id}@example.test`,access:token(),refresh:token()};
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,clock_timestamp())',[id,u.email,hash]);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name,bio) VALUES($1,$2,$3)',[id,'Safety user','personal bio']);
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,clock_timestamp()+interval '1 hour',clock_timestamp()+interval '1 day')`,[randomUUID(),id,digest(u.access),digest(u.refresh)]);return u;
    }
    async function pair(){const a=await user(),b=await user(),id=randomUUID();
      await source.query('INSERT INTO vibin.conversations(id,user_a,user_b) VALUES($1,LEAST($2::uuid,$3::uuid),GREATEST($2::uuid,$3::uuid))',[id,a.id,b.id]);
      await source.query('INSERT INTO vibin.conversation_members(conversation_id,user_id) VALUES($1,$2),($1,$3)',[id,a.id,b.id]);return {a,b,id};
    }
    async function present(u){
      await call(u,'put','/me/interests').send({interestIds:['10000000-0000-4000-8000-000000000001']}).expect(200);
      const availability=(await call(u,'post','/me/availability').set('Idempotency-Key',randomUUID()).send({radiusMeters:100}).expect(201)).body;
      const [clock]=await source.query('SELECT clock_timestamp() AS time');
      await call(u,'put','/me/location').send({availabilityId:availability.id,latitude:41.2995,longitude:69.2401,accuracyMeters:5,capturedAt:clock.time.toISOString()}).expect(200);
      return availability;
    }
    async function connect(u){const socket=io(base+'/realtime',{forceNew:true,autoConnect:false,transports:['websocket'],reconnection:false,auth:{accessToken:u.access}}),events=[];
      sockets.push(socket);socket.onAny((event,data)=>events.push({event,data}));await new Promise((resolve,reject)=>{socket.once('connect',resolve);socket.once('connect_error',reject);socket.connect();});return {socket,events};}
    async function waitFor(predicate){const until=Date.now()+3000;while(!predicate()){assert.ok(Date.now()<until,'socket state arrived');await new Promise(r=>setTimeout(r,10));}}
    t.beforeEach(async()=>{for(const s of sockets)s.disconnect();sockets.length=0;await source.query('DELETE FROM vibin.users');await source.query('DELETE FROM vibin.auth_rate_limits');});

    await t.test('blocks validate targets, list only own edges and bind pagination to actor',async()=>{
      const a=await user(),b=await user(),c=await user();
      await api.get('/api/v1/me/blocks').expect(401);await block(a,a).expect(400);await block(a,{id:'bad'}).expect(400);await block(a,{id:randomUUID()}).expect(404);
      await call(a,'put',`/me/blocks/${b.id}`).send({unexpected:true}).expect(400);
      await block(a,b).expect(204);const original=(await call(a,'get','/me/blocks')).body.items[0];
      await block(a,b).expect(204);assert.deepEqual((await call(a,'get','/me/blocks')).body.items[0],original);
      await block(a,c).expect(204);const page=(await call(a,'get','/me/blocks?limit=1')).body;
      assert.equal(page.items.length,1);assert.ok(page.nextCursor);
      const next=(await call(a,'get',`/me/blocks?cursor=${page.nextCursor}`)).body;assert.equal(next.items.length,1);assert.notEqual(page.items[0].userId,next.items[0].userId);
      await call(b,'get',`/me/blocks?cursor=${page.nextCursor}`).expect(400);await call(a,'get',`/me/blocks?cursor=${page.nextCursor}x`).expect(400);
      assert.equal((await call(b,'get','/me/blocks')).body.items.length,0);
      await unblock(a,b).expect(204);await unblock(a,b).expect(204);assert.equal((await call(a,'get','/me/blocks')).body.items.length,1);
    });
    await t.test('blocking hides discovery and cancels pending invitations permanently',async()=>{
      const a=await user(),b=await user();await present(a);await present(b);
      await call(a,'get',`/discovery/users/${b.id}`).expect(200);
      const invitation=(await call(a,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:b.id}).expect(201)).body;
      await block(b,a).expect(204);
      await call(a,'get',`/discovery/users/${b.id}`).expect(404);await call(b,'get',`/discovery/users/${a.id}`).expect(404);
      await call(a,'get',`/invitations/${invitation.id}`).expect(404);
      assert.equal((await source.query('SELECT status FROM vibin.invitations WHERE id=$1',[invitation.id]))[0].status,'cancelled');
      await unblock(b,a).expect(204);assert.equal((await call(a,'get',`/invitations/${invitation.id}`).expect(200)).body.status,'cancelled');
      await call(b,'post',`/invitations/${invitation.id}/accept`).expect(409);
    });
    await t.test('bilateral block stops sending and private events, preserves history and invalidates both clients',async()=>{
      const {a,b,id}=await pair(),ca=await connect(a),cb=await connect(b),co=await connect(await user());
      const message=(await send(a,id).expect(201)).body;await waitFor(()=>cb.events.some(e=>e.event==='message.created'));
      ca.events.length=cb.events.length=0;await block(a,b).expect(204);
      await waitFor(()=>ca.events.some(e=>e.event==='conversation.updated')&&cb.events.some(e=>e.event==='conversation.updated'));
      for(const c of [ca,cb])assert.deepEqual(c.events.find(e=>e.event==='conversation.updated').data.data,{conversationId:id});
      assert.equal(co.events.length,0);assert.equal((await call(b,'get',`/conversations/${id}`)).body.sendingAllowed,false);
      await send(a,id).expect(403);await send(b,id).expect(403);
      await app.get(RealtimeService).publish(id,'message.created',{message});assert.equal(cb.events.filter(e=>e.event==='message.created').length,0);
      assert.equal((await call(b,'get',`/conversations/${id}/messages`).expect(200)).body.items.length,1);
      await block(b,a).expect(204);await unblock(a,b).expect(204);await send(a,id).expect(403);
      await unblock(b,a).expect(204);await send(a,id).expect(201);
    });
    await t.test('reports are private receipts, idempotent under concurrency and do not block automatically',async()=>{
      const {a,b,id}=await pair(),message=(await send(b,id).expect(201)).body,key=randomUUID();
      const responses=await Promise.all([report(a,b,{messageId:message.id,details:'Spam details'},key),report(a,b,{messageId:message.id,details:'Spam details'},key)]);
      responses.forEach(r=>assert.equal(r.status,201));assert.deepEqual(responses[0].body,responses[1].body);
      assert.deepEqual(Object.keys(responses[0].body).sort(),['id','status','createdAt'].sort());
      await report(a,b,{reason:'other'},key).expect(409);assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.reports'))[0].n,1);
      await call(b,'get','/reports').expect(404);await call(b,'get',`/reports/${responses[0].body.id}`).expect(404);await send(a,id).expect(201);
      await block(a,b).expect(204);await report(a,b,{messageId:message.id}).expect(201);
    });
    await t.test('reports reject self, unrelated profiles and messages not authored by reported participant',async()=>{
      const {a,b,id}=await pair(),c=await user(),own=(await send(a,id)).body;
      await report(a,a).expect(400);await report(a,c).expect(404);await report(a,b,{messageId:own.id}).expect(404);
      await report(c,b,{messageId:own.id}).expect(404);await report(b,a,{messageId:randomUUID()}).expect(404);
      await report(b,a,{reason:'unsupported'}).expect(400);await report(b,a,{details:'x'.repeat(1001)}).expect(400);
      await call(b,'post','/reports').send({reportedUserId:a.id,reason:'spam'}).expect(400);
    });
    await t.test('report rate limit and expiry cleanup are bounded',async()=>{
      const {a,b}=await pair();for(let i=0;i<5;i++)await report(a,b).expect(201);
      const limited=await report(a,b).expect(429);assert.ok(limited.headers['retry-after']);
      await source.query("UPDATE vibin.reports SET expires_at=clock_timestamp()-interval '1 second'");
      await source.query("UPDATE vibin.report_requests SET expires_at=clock_timestamp()-interval '1 second'");
      await app.get(SafetyService).cleanup();assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.reports'))[0].n,0);
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.report_requests'))[0].n,0);
    });
    await t.test('meeting feedback is editable, independent, private and idempotent even while blocked',async()=>{
      const {a,b,id}=await pair(),c=await user(),cb=await connect(b);
      assert.deepEqual((await feedback(a,id).expect(200)).body,{metInPerson:null,updatedAt:null});
      const first=(await feedback(a,id,false).expect(200)).body;assert.equal(first.metInPerson,false);
      assert.deepEqual((await feedback(a,id,false).expect(200)).body,first);
      await feedback(a,id,true).expect(200);assert.equal((await feedback(b,id)).body.metInPerson,null);
      await feedback(c,id,true).expect(404);await feedback(a,id,'true').expect(400);
      await call(a,'put',`/conversations/${id}/meeting-feedback`).send({metInPerson:true,userId:b.id}).expect(400);
      assert.equal(cb.events.length,0);await block(a,b).expect(204);await feedback(b,id,false).expect(200);
      assert.equal((await feedback(a,id)).body.metInPerson,true);
    });
    await t.test('deletion requires current password and rejects unexpected fields',async()=>{
      const {a}=await pair();await call(a,'delete','/me').send({password:'wrong-password'}).expect(401);
      await call(a,'delete','/me').send({password,userId:randomUUID()}).expect(400);await call(a,'get','/me').expect(200);
      assert.equal((await source.query('SELECT deleted_at FROM vibin.users WHERE id=$1',[a.id]))[0].deleted_at,null);
    });
    await t.test('account erasure removes private data, keeps ordered tombstones and invalidates sessions and clients',async()=>{
      const {a,b,id}=await pair(),ca=await connect(a),cb=await connect(b);await present(a);
      const original=(await send(a,id,'private original').expect(201)).body;await send(b,id,'peer keeps own text').expect(201);
      await report(b,a,{messageId:original.id,details:'Private report text'}).expect(201);await report(a,b).expect(201);
      await feedback(a,id,true).expect(200);await feedback(b,id,false).expect(200);await block(a,b).expect(204);
      await source.query("INSERT INTO vibin.email_challenges(user_id,purpose,code_hash,expires_at) VALUES($1,'reset','test',clock_timestamp()+interval '1 hour')",[a.id]);
      await source.query("INSERT INTO vibin.mail_jobs(id,user_id,purpose,payload,expires_at) VALUES($1,$2,'reset','encrypted-test',clock_timestamp()+interval '1 hour')",[randomUUID(),a.id]);
      cb.events.length=0;await erase(a).expect(204);await waitFor(()=>!ca.socket.connected&&cb.events.some(e=>e.event==='conversation.updated'));
      await call(a,'get','/me').expect(401);await erase(a).expect(401);
      await api.post('/api/v1/auth/refresh').send({refreshToken:a.refresh}).expect(401);
      await api.post('/api/v1/auth/login').send({email:a.email,password}).expect(401);
      const [deleted]=await source.query('SELECT * FROM vibin.users WHERE id=$1',[a.id]);assert.equal(deleted.email,null);assert.equal(deleted.password_hash,null);assert.ok(deleted.deleted_at);
      const [profile]=await source.query('SELECT * FROM vibin.profiles WHERE user_id=$1',[a.id]);assert.equal(profile.display_name,'Удалённый аккаунт');assert.equal(profile.bio,'');assert.equal(profile.avatar_key,null);
      for(const table of ['auth_sessions','email_challenges','mail_jobs','user_interests','availability_sessions','user_locations','availability_requests','report_requests','meeting_feedback'])
        assert.equal((await source.query(`SELECT count(*)::int AS n FROM vibin.${table} WHERE user_id=$1`,[a.id]))[0].n,0,table);
      const reports=await source.query('SELECT * FROM vibin.reports');assert.equal(reports.length,1);assert.equal(reports[0].details,null);
      const state=(await call(b,'get',`/conversations/${id}`).expect(200)).body;assert.equal(state.otherUser.isDeleted,true);assert.equal(state.sendingAllowed,false);assert.equal(state.unreadCount,0);
      const messages=(await call(b,'get',`/conversations/${id}/messages`).expect(200)).body.items;
      assert.deepEqual(messages.map(m=>[m.sequence,m.text,m.isDeleted]),[[1,null,true],[2,'peer keeps own text',false]]);
      await send(b,id).expect(403);await call(b,'put',`/conversations/${id}/read`).send({lastReadSequence:2}).expect(200);
      const count=cb.events.filter(e=>e.event==='message.created').length;await app.get(RealtimeService).publish(id,'message.created',{message:original});assert.equal(cb.events.filter(e=>e.event==='message.created').length,count);
      assert.equal((await feedback(b,id)).body.metInPerson,false);
      await source.undoLastMigration({transaction:'all'}); // Notifications is independently reversible.
      await assert.rejects(source.undoLastMigration({transaction:'all'}),/Cannot revert Safety/);
      await source.runMigrations({transaction:'all'});
      await api.post('/api/v1/auth/register').send({email:a.email,password}).expect(202);
      const [replacement]=await source.query('SELECT id FROM vibin.users WHERE email=$1',[a.email]);assert.notEqual(replacement.id,a.id);
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.conversation_members WHERE user_id=$1',[replacement.id]))[0].n,0);
    });
    await t.test('avatar deletion retries from durable queue while old URL immediately stops working',async()=>{
      const a=await user(),png=await sharp({create:{width:8,height:8,channels:3,background:'#aa66ff'}}).png().toBuffer();
      const upload=(await call(a,'post','/me/avatar').attach('file',png,{filename:'avatar.png',contentType:'image/png'}).expect(200)).body;
      const [profile]=await source.query('SELECT avatar_key FROM vibin.profiles WHERE user_id=$1',[a.id]),path=join(directory,profile.avatar_key);
      await access(path);const avatars=app.get(AvatarService),original=avatars.eraseFile.bind(avatars);
      avatars.eraseFile=async()=>{throw new Error('simulated busy file');};
      try{await erase(a).expect(204);}finally{avatars.eraseFile=original;}
      await api.get(new URL(upload.avatarUrl).pathname).expect(404);await access(path);
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.file_deletions'))[0].n,1);
      await app.get(SafetyService).cleanup();await assert.rejects(access(path),{code:'ENOENT'});
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.file_deletions'))[0].n,0);
    });
    await t.test('deletion purges invitation response caches belonging to either participant',async()=>{
      const a=await user(),b=await user();await present(a);await present(b);
      await call(b,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:a.id}).expect(201);
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.invitation_requests'))[0].n,1);
      await erase(a).expect(204);assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.invitation_requests'))[0].n,0);
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.invitations'))[0].n,0);
    });
    await t.test('concurrent mutations cannot resurrect an erased profile or message',async()=>{
      const {a,b,id}=await pair();
      const results=await Promise.all([erase(a),call(a,'patch','/me').send({displayName:'Concurrent name'}),send(a,id,'concurrent text'),feedback(a,id,true)]);
      assert.equal(results[0].status,204);results.slice(1).forEach(r=>assert.ok([200,201,401,404].includes(r.status),JSON.stringify(r.body)));
      const [profile]=await source.query('SELECT display_name FROM vibin.profiles WHERE user_id=$1',[a.id]);assert.equal(profile.display_name,'Удалённый аккаунт');
      assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.messages WHERE sender_user_id=$1 AND text IS NOT NULL',[a.id]))[0].n,0);
      await assert.rejects(app.get(ProfilesService).update(a.id,{displayName:'Resurrection'}));
      await assert.rejects(app.get(SafetyService).feedback(a.id,id,true));
      await send(b,id).expect(403);
    });
  } finally {
    for(const socket of sockets)socket.disconnect();await app?.close();if(source?.isInitialized)await source.destroy();
    if(created)await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);await admin.end();
    // This unique test-owned temporary directory is the only filesystem target.
    await rm(directory,{recursive:true,force:true});
  }
});
