const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {Client}=require('pg');
const request=require('supertest');
const {io}=require('socket.io-client');
require('dotenv').config({quiet:true});
const {createApp}=require('../../../dist/app');
const {parseEnvironment}=require('../../../dist/config/environment');
const {createDataSource}=require('../../../dist/database/data-source');
const {token,digest,hashPassword}=require('../../../dist/accounts/crypto');
const {NotificationService}=require('../../../dist/notifications/notification.service');
const {PushProvider,PushFailure}=require('../../../dist/notifications/push.provider');

test('transactional notification queue, device ownership, recovery and real sockets',{timeout:120000},async t=>{
  const url=new URL(process.env.TEST_DATABASE_URL);assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));assert.ok(url.pathname.endsWith('_test'));
  const name=`vibin_it_${randomUUID().replaceAll('-','')}`;assert.match(name,/^vibin_it_[a-f0-9]{32}$/);
  const admin=new Client({connectionString:url.toString()});await admin.connect();
  let source,app,api,base,worker,provider,created=false;const sockets=[],sent=[];
  const password='Notification-test-password-123',passwordHash=await hashPassword(password);
  try{
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`);created=true;url.pathname=`/${name}`;
    const config=parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),DATABASE_QUERY_TIMEOUT_MS:'15000'});
    source=createDataSource(config);await source.initialize();await source.runMigrations();
    const mock=async input=>{sent.push(input);return {status:'simulated'};};
    async function boot(){app=await createApp(config,false);await app.listen(0,'127.0.0.1');api=request(app.getHttpServer());base=`http://127.0.0.1:${app.getHttpServer().address().port}`;
      worker=app.get(NotificationService);provider=app.get(PushProvider);provider.send=mock;}
    await boot();
    const call=(u,m,path)=>api[m]('/api/v1'+path).set('Authorization',`Bearer ${u.access}`);
    const register=(u,id=randomUUID(),pushToken='test-token-'+randomUUID(),platform='android')=>call(u,'put',`/me/devices/${id}`).send({pushToken,platform});
    const send=(u,id,text='private text never in push',clientMessageId=randomUUID())=>call(u,'post',`/conversations/${id}/messages`).send({text,clientMessageId});
    const jobs=()=>source.query('SELECT * FROM vibin.notification_jobs ORDER BY created_at,id');
    async function user(){const u={id:randomUUID(),sessionId:randomUUID(),access:token(),refresh:token()};
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,clock_timestamp())',[u.id,`${u.id}@example.test`,passwordHash]);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name) VALUES($1,$2)',[u.id,'Notifications test']);
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,clock_timestamp()+interval '1 hour',clock_timestamp()+interval '1 day')`,[u.sessionId,u.id,digest(u.access),digest(u.refresh)]);return u;
    }
    async function pair(){const a=await user(),b=await user(),id=randomUUID();
      await source.query('INSERT INTO vibin.conversations(id,user_a,user_b) VALUES($1,LEAST($2::uuid,$3::uuid),GREATEST($2::uuid,$3::uuid))',[id,a.id,b.id]);
      await source.query('INSERT INTO vibin.conversation_members(conversation_id,user_id) VALUES($1,$2),($1,$3)',[id,a.id,b.id]);return {a,b,id};}
    async function present(u){
      await call(u,'put','/me/interests').send({interestIds:['10000000-0000-4000-8000-000000000001']}).expect(200);
      const availability=(await call(u,'post','/me/availability').set('Idempotency-Key',randomUUID()).send({radiusMeters:100}).expect(201)).body;
      const [clock]=await source.query('SELECT clock_timestamp() AS time');
      await call(u,'put','/me/location').send({availabilityId:availability.id,latitude:41.2995,longitude:69.2401,accuracyMeters:5,capturedAt:clock.time.toISOString()}).expect(200);
    }
    async function invite(a,b){await present(a);await present(b);return (await call(a,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:b.id}).expect(201)).body;}
    async function connect(u){const socket=io(base+'/realtime',{forceNew:true,autoConnect:false,transports:['websocket'],reconnection:false,auth:{accessToken:u.access}}),events=[];
      sockets.push(socket);socket.onAny((event,data)=>events.push({event,data}));await new Promise((resolve,reject)=>{socket.once('connect',resolve);socket.once('connect_error',reject);socket.connect();});return {socket,events};}
    async function waitFor(fn){const end=Date.now()+3000;while(!fn()){assert.ok(Date.now()<end);await new Promise(r=>setTimeout(r,10));}}
    t.beforeEach(async()=>{for(const s of sockets)s.disconnect();sockets.length=0;sent.length=0;provider.send=mock;await source.query('DELETE FROM vibin.users');await source.query('DELETE FROM vibin.auth_rate_limits');});

    await t.test('registration validates, encrypts tokens, repeats safely and prevents foreign ID/token takeover',async()=>{
      const a=await user(),b=await user(),id=randomUUID(),pushToken='secret-token-'+randomUUID();
      await api.put('/api/v1/me/devices/'+id).send({platform:'android',pushToken}).expect(401);
      await register(a,'bad',pushToken).expect(400);await register(a,id,'short').expect(400);await register(a,id,pushToken,'web').expect(400);
      const first=(await register(a,id,pushToken).expect(200)).body;assert.deepEqual(Object.keys(first).sort(),['installationId','platform','updatedAt'].sort());
      assert.deepEqual((await register(a,id,pushToken).expect(200)).body,first);
      const [stored]=await source.query('SELECT * FROM vibin.devices WHERE installation_id=$1',[id]);assert.notEqual(stored.token_cipher,pushToken);assert.ok(!JSON.stringify(stored).includes(pushToken));
      await register(b,id,'another-token-'+randomUUID()).expect(409);await register(b,randomUUID(),pushToken).expect(409);
      await call(b,'delete','/me/devices/'+id).expect(204);assert.equal((await source.query('SELECT * FROM vibin.devices WHERE installation_id=$1',[id])).length,1);
      await call(a,'delete','/me/devices/'+id).expect(204);await call(a,'delete','/me/devices/'+id).expect(204);await register(b,id,pushToken).expect(200);
    });
    await t.test('concurrent registration cannot steal an initially absent installation; device count is bounded',async()=>{
      const a=await user(),b=await user(),id=randomUUID();
      const results=await Promise.all([register(a,id),register(b,id)]);assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
      const owner=results[0].status===200?a:b;assert.equal((await source.query('SELECT user_id FROM vibin.devices WHERE installation_id=$1',[id]))[0].user_id,owner.id);
      for(let i=0;i<4;i++)await register(owner).expect(200);await register(owner).expect(409);
    });
    await t.test('message transaction creates one job per recipient device, no self push or duplicates',async()=>{
      const {a,b,id}=await pair();await register(a).expect(200);await register(b).expect(200);await register(b).expect(200);
      const key=randomUUID();await send(a,id,'secret-text',key).expect(201);await send(a,id,'secret-text',key).expect(200);
      const queued=await jobs();assert.equal(queued.length,2);assert.ok(queued.every(j=>j.recipient_id===b.id));assert.equal(queued[0].event_id,queued[1].event_id);
      assert.ok(!JSON.stringify(queued).includes('secret-text'));await worker.flush();assert.equal(sent.length,2);
      assert.equal(sent[0].data.notificationId,sent[1].data.notificationId);assert.equal(sent[0].data.type,'message_received');
      assert.deepEqual(Object.keys(sent[0].data).sort(),['notificationId','type','expiresAt','conversationId','messageId'].sort());
      assert.ok((await jobs()).every(j=>j.status==='simulated'));await worker.flush();assert.equal(sent.length,2);
    });
    await t.test('outbox storage failure rolls back message and invitation, including sequence and request key',async()=>{
      const {a,b,id}=await pair();await register(b).expect(200);
      await source.query('ALTER TABLE vibin.notification_jobs ADD CONSTRAINT test_outbox_failure CHECK(false) NOT VALID');
      try{
        await send(a,id).expect(500);assert.equal((await source.query('SELECT last_sequence FROM vibin.conversations WHERE id=$1',[id]))[0].last_sequence,0);
        assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.messages'))[0].n,0);
        const c=await user(),d=await user();await present(c);await present(d);
        await call(c,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:d.id}).expect(500);
        assert.equal((await source.query('SELECT count(*)::int AS n FROM vibin.invitations'))[0].n,0);assert.equal((await jobs()).length,0);
      }finally{await source.query('ALTER TABLE vibin.notification_jobs DROP CONSTRAINT test_outbox_failure');}
      await send(a,id).expect(201);
    });
    await t.test('invitation created/accepted events reach only participants; repeat accept adds no jobs',async()=>{
      const a=await user(),b=await user(),ca=await connect(a),cb=await connect(b),outsider=await connect(await user());
      await register(a).expect(200);await register(b).expect(200);const invitation=await invite(a,b);await worker.flush();
      await waitFor(()=>ca.events.some(e=>e.event==='invitation.created')&&cb.events.some(e=>e.event==='invitation.created'));
      assert.equal(outsider.events.length,0);assert.equal(sent.length,1);assert.equal(sent[0].data.type,'invitation_received');
      const accepted=(await call(b,'post',`/invitations/${invitation.id}/accept`).expect(200)).body;
      const count=(await jobs()).length;await call(b,'post',`/invitations/${invitation.id}/accept`).expect(200);assert.equal((await jobs()).length,count);
      await worker.flush();await waitFor(()=>ca.events.some(e=>e.event==='invitation.updated'));
      assert.deepEqual(ca.events.find(e=>e.event==='invitation.updated').data.data,{invitationId:invitation.id,status:'accepted',conversationId:accepted.conversationId});
      assert.equal(sent[1].data.type,'invitation_accepted');assert.equal(sent[1].data.conversationId,accepted.conversationId);
    });
    await t.test('cancelled and expired invitations are never delivered as new',async()=>{
      const a=await user(),b=await user();await register(b).expect(200);let invitation=await invite(a,b);
      await call(a,'post',`/invitations/${invitation.id}/cancel`).expect(200);await worker.flush();assert.equal(sent.length,0);
      assert.ok((await jobs()).filter(j=>j.kind==='invitation_received').every(j=>j.status==='cancelled'));
      const c=await user(),d=await user();await register(d).expect(200);invitation=await invite(c,d);
      await source.query("UPDATE vibin.invitations SET created_at=clock_timestamp()-interval '11 minutes',expires_at=clock_timestamp()-interval '1 second' WHERE id=$1",[invitation.id]);
      await worker.flush();assert.equal(sent.length,0);
    });
    await t.test('read receipts, blocks, token rotation and session expiry suppress queued push',async()=>{
      const {a,b,id}=await pair(),installation=randomUUID();await register(b,installation).expect(200);
      const message=(await send(a,id).expect(201)).body;await call(b,'put',`/conversations/${id}/read`).send({lastReadSequence:message.sequence}).expect(200);await worker.flush();assert.equal(sent.length,0);
      await send(a,id).expect(201);await register(b,installation,'rotated-token-'+randomUUID()).expect(200);await worker.flush();assert.equal(sent.length,0);
      await send(a,id).expect(201);await call(b,'put',`/me/blocks/${a.id}`).send({}).expect(204);await call(b,'delete',`/me/blocks/${a.id}`).expect(204);await worker.flush();assert.equal(sent.length,0);
      await send(a,id).expect(201);await source.query("UPDATE vibin.auth_sessions SET refresh_expires_at=clock_timestamp()-interval '1 second' WHERE id=$1",[b.sessionId]);
      await worker.flush();assert.equal(sent.length,0);assert.equal((await source.query('SELECT * FROM vibin.devices')).length,0);
    });
    await t.test('logout and session revocation automatically remove devices; refresh rotation preserves binding',async()=>{
      const {a,b,id}=await pair();await register(b).expect(200);await send(a,id).expect(201);
      const refresh=(await api.post('/api/v1/auth/refresh').send({refreshToken:b.refresh}).expect(200)).body;
      await worker.flush();assert.equal(sent.length,1);b.access=refresh.accessToken;
      await send(a,id).expect(201);await call(b,'post','/auth/logout').expect(204);assert.equal((await source.query('SELECT * FROM vibin.devices')).length,0);
      await worker.flush();assert.equal(sent.length,1);
      await register(a).expect(200);await source.query('UPDATE vibin.auth_sessions SET revoked_at=clock_timestamp() WHERE id=$1',[a.sessionId]);
      assert.equal((await source.query('SELECT * FROM vibin.devices')).length,0);
    });
    await t.test('concurrent workers claim distinct jobs and stale leases cannot send or finish reclaimed work',async()=>{
      const {a,b,id}=await pair();await register(b).expect(200);for(let i=0;i<4;i++)await send(a,id).expect(201);
      const claims=(await Promise.all(Array.from({length:8},()=>worker.claim()))).filter(Boolean);assert.equal(claims.length,4);assert.equal(new Set(claims.map(j=>j.id)).size,4);
      const old=claims[0];await source.query("UPDATE vibin.notification_jobs SET lease_until=clock_timestamp()-interval '1 second' WHERE id=$1",[old.id]);
      const recovered=await worker.claim();assert.equal(recovered.id,old.id);assert.notEqual(recovered.lease_id,old.lease_id);
      await worker.deliver(old);assert.equal(sent.length,0);await worker.deliver(recovered);assert.equal(sent.length,1);
      await worker.deliver(old);assert.equal((await source.query('SELECT status FROM vibin.notification_jobs WHERE id=$1',[old.id]))[0].status,'simulated');
      for(const job of claims.slice(1))await worker.deliver(job);assert.equal(sent.length,4);
    });
    await t.test('provider failures back off with Retry-After; retry uses stable ID and stops at attempt limit',async()=>{
      const {a,b,id}=await pair();await register(b).expect(200);await send(a,id).expect(201);
      const seen=[];provider.send=async input=>{seen.push(input.data.notificationId);throw new PushFailure('PROVIDER_QUOTA',true,false,300);};
      await worker.flush();let [job]=await jobs();assert.equal(job.status,'pending');assert.equal(job.attempts,1);assert.equal(job.last_error,'PROVIDER_QUOTA');
      const [clock]=await source.query('SELECT clock_timestamp() AS time');assert.ok(job.next_attempt_at-clock.time>290000);
      await source.query("UPDATE vibin.notification_jobs SET next_attempt_at=clock_timestamp()-interval '1 second'");
      provider.send=async input=>{seen.push(input.data.notificationId);return {status:'simulated'};};await worker.flush();assert.equal(seen[0],seen[1]);
      await send(a,id).expect(201);await source.query("UPDATE vibin.notification_jobs SET attempts=7 WHERE status='pending'");
      provider.send=async()=>{throw new PushFailure('PROVIDER_UNAVAILABLE',true);};await worker.flush();assert.ok((await jobs()).some(j=>j.status==='failed'&&j.attempts===8));
    });
    await t.test('confirmed invalid token is removed, but an in-flight old token cannot delete its replacement',async()=>{
      const {a,b,id}=await pair(),installation=randomUUID();await register(b,installation).expect(200);await send(a,id).expect(201);
      provider.send=async()=>{await register(b,installation,'replacement-token-'+randomUUID()).expect(200);throw new PushFailure('TOKEN_UNREGISTERED',false,true);};
      await worker.flush();assert.equal((await source.query('SELECT * FROM vibin.devices')).length,1);
      await send(a,id).expect(201);provider.send=async()=>{throw new PushFailure('TOKEN_UNREGISTERED',false,true);};await worker.flush();
      assert.equal((await source.query('SELECT * FROM vibin.devices')).length,0);
    });
    await t.test('restart recovers expired lease without changing notification ID; expired work is never sent',async()=>{
      const {a,b,id}=await pair();await register(b).expect(200);await send(a,id).expect(201);const job=await worker.claim();
      await app.close();app=undefined;await source.query("UPDATE vibin.notification_jobs SET lease_until=clock_timestamp()-interval '1 second' WHERE id=$1",[job.id]);
      await boot();await worker.flush();assert.equal(sent[0].data.notificationId,job.event_id);
      await send(a,id).expect(201);await source.query("UPDATE vibin.notification_jobs SET expires_at=clock_timestamp()-interval '1 second' WHERE status='pending'");
      await worker.flush();assert.equal(sent.length,1);assert.ok((await jobs()).some(j=>j.status==='expired'));
    });
    await t.test('account erasure purges device secrets and actor/recipient jobs; completed jobs have bounded retention',async()=>{
      const {a,b,id}=await pair();await register(a).expect(200);await register(b).expect(200);await send(a,id).expect(201);await send(b,id).expect(201);
      await call(a,'delete','/me').send({password}).expect(204);assert.equal((await jobs()).length,0);
      assert.equal((await source.query('SELECT * FROM vibin.devices WHERE user_id=$1',[a.id])).length,0);await worker.flush();assert.equal(sent.length,0);
      const p=await pair();await register(p.b).expect(200);await send(p.a,p.id).expect(201);await worker.flush();
      await source.query("UPDATE vibin.notification_jobs SET expires_at=clock_timestamp()-interval '8 days'");await worker.cleanup();assert.equal((await jobs()).length,0);
    });
  }finally{for(const s of sockets)s.disconnect();await app?.close();if(source?.isInitialized)await source.destroy();if(created)await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);await admin.end();}
});
