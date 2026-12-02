const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { Client } = require('pg');
const request = require('supertest');
require('dotenv').config({quiet:true});
const { createApp } = require('../../../dist/app');
const { parseEnvironment } = require('../../../dist/config/environment');
const { createDataSource } = require('../../../dist/database/data-source');
const { token,digest } = require('../../../dist/accounts/crypto');
const { InvitationsService } = require('../../../dist/invitations/invitations.service');

test('invitation lifecycle, permissions and concurrency on PostgreSQL/PostGIS', {timeout:120000}, async t=>{
  assert.ok(process.env.TEST_DATABASE_URL);
  const url=new URL(process.env.TEST_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));
  assert.ok(url.pathname.endsWith('_test'));
  const name=`vibin_it_${randomUUID().replaceAll('-','')}`;
  assert.match(name,/^vibin_it_[a-f0-9]{32}$/);
  const admin=new Client({connectionString:url.toString()}); await admin.connect();
  let source,app,created=false;
  try {
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`); created=true; url.pathname=`/${name}`;
    const config=parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),DATABASE_QUERY_TIMEOUT_MS:'15000'});
    source=createDataSource(config); await source.initialize(); await source.runMigrations();
    app=await createApp(config,false); await app.init();
    const api=request(app.getHttpServer());
    const interest='10000000-0000-4000-8000-000000000001';
    const call=(u,m,path)=>api[m]('/api/v1'+path).set('Authorization',`Bearer ${u.access}`);
    const send=(a,b,key=randomUUID())=>call(a,'post','/invitations').set('Idempotency-Key',key).send({recipientUserId:b.id});
    const action=(u,id,verb)=>call(u,'post',`/invitations/${id}/${verb}`);
    const get=(u,id)=>call(u,'get',`/invitations/${id}`);
    const list=(u,q='direction=incoming')=>call(u,'get','/invitations?'+q);
    const card=(a,b)=>call(a,'get','/discovery/users/'+b.id);
    const expectError=async(req,status,code)=>assert.equal((await req.expect(status)).body.error.code,code);
    async function fixture() {
      const u={id:randomUUID(),access:token()};
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,now())',[u.id,`${u.id}@example.test`,'disabled-test-password']);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name) VALUES($1,$2)',[u.id,'Invitation test']);
      await source.query('INSERT INTO vibin.user_interests(user_id,interest_id) VALUES($1,$2)',[u.id,interest]);
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,now()+interval '1 hour',now()+interval '1 day')`,[randomUUID(),u.id,digest(u.access),digest(token())]);
      const started=await call(u,'post','/me/availability').set('Idempotency-Key',randomUUID()).send({radiusMeters:100}).expect(201);
      u.availabilityId=started.body.id;
      const [clock]=await source.query('SELECT clock_timestamp() AS time');
      await call(u,'put','/me/location').send({availabilityId:u.availabilityId,latitude:41.2995,longitude:69.2401,accuracyMeters:5,capturedAt:clock.time.toISOString()}).expect(200);
      return u;
    }
    async function clean() { await source.query('DELETE FROM vibin.users'); await source.query('DELETE FROM vibin.auth_rate_limits'); }
    t.beforeEach(clean);
    async function expire(id) {
      await source.query(`UPDATE vibin.invitations SET created_at=clock_timestamp()-interval '11 minutes',
        expires_at=clock_timestamp()-interval '1 minute',retry_after=clock_timestamp()+interval '4 minutes' WHERE id=$1`,[id]);
    }

    await t.test('authentication, input validation, direction and participant-only access',async()=>{
      const a=await fixture(),b=await fixture(),outsider=await fixture();
      await api.get('/api/v1/invitations?direction=incoming').expect(401);
      await list(a,'').expect(400); await list(a,'direction=all').expect(400); await list(a,'direction=incoming&status=bad').expect(400);
      await call(a,'post','/invitations').send({recipientUserId:b.id}).expect(400);
      await call(a,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:b.id,senderId:outsider.id}).expect(400);
      await expectError(send(a,a),400,'VALIDATION_ERROR');
      const inv=(await send(a,b).expect(201)).body;
      await get(a,inv.id).expect(200); await get(b,inv.id).expect(200);
      await get(outsider,inv.id).expect(404); await action(outsider,inv.id,'accept').expect(404);
      assert.equal((await list(outsider).expect(200)).body.items.length,0);
      await action(a,inv.id,'accept').expect(403); await action(a,inv.id,'decline').expect(403); await action(b,inv.id,'cancel').expect(403);
      await action(b,inv.id,'accept').send({conversationId:randomUUID()}).expect(400);
      assert.equal((await get(a,inv.id)).body.status,'pending');
      assert.doesNotMatch(JSON.stringify(inv),/email|password|latitude|longitude|distance|accessToken/);
      assert.deepEqual(Object.keys(inv.sender).sort(),['avatarUrl','displayName','userId']);
      assert.ok(Math.abs(Date.parse(inv.expiresAt)-Date.parse(inv.createdAt)-600000)<20);
    });

    await t.test('same-key concurrency, conflicts and replay after cancellation never recreates pending',async()=>{
      const a=await fixture(),b=await fixture(),c=await fixture(),key=randomUUID();
      const [first,repeat]=await Promise.all([send(a,b,key).expect(201),send(a,b,key).expect(201)]);
      assert.deepEqual(first.body,repeat.body);
      await expectError(send(a,c,key),409,'IDEMPOTENCY_CONFLICT');
      await expectError(send(a,b),409,'INVITATION_ALREADY_EXISTS');
      await action(a,first.body.id,'cancel').expect(200);
      assert.deepEqual((await send(a,b,key).expect(201)).body,first.body);
      assert.equal((await get(a,first.body.id)).body.status,'cancelled');
      assert.equal((await source.query('SELECT * FROM vibin.invitations')).length,1);
    });

    await t.test('crossed invitations require explicit acceptance; repeated accepts create one conversation',async()=>{
      const a=await fixture(),b=await fixture();
      const responses=await Promise.all([send(a,b),send(b,a)]);
      assert.deepEqual(responses.map(r=>r.status).sort(),[201,409]);
      const inv=responses.find(r=>r.status===201).body;
      const sender=inv.sender.userId===a.id?a:b, recipient=sender===a?b:a;
      const outgoing=(await card(sender,recipient)).body,incoming=(await card(recipient,sender)).body;
      assert.equal(outgoing.invitationState,'outgoing_pending'); assert.equal(incoming.invitationState,'incoming_pending');
      assert.equal(incoming.invitationId,inv.id);
      assert.equal((await source.query('SELECT * FROM vibin.conversations')).length,0);
      const accepted=await Promise.all([action(recipient,inv.id,'accept').expect(200),action(recipient,inv.id,'accept').expect(200)]);
      assert.deepEqual(accepted[0].body,accepted[1].body);
      assert.equal(accepted[0].body.invitation.status,'accepted');
      const conversation=accepted[0].body.conversationId;
      assert.equal((await source.query('SELECT * FROM vibin.conversations')).length,1);
      const members=await source.query('SELECT user_id FROM vibin.conversation_members WHERE conversation_id=$1 ORDER BY user_id',[conversation]);
      assert.deepEqual(members.map(m=>m.user_id),[a.id,b.id].sort());
      const connected=(await card(a,b)).body;
      assert.equal(connected.invitationState,'connected'); assert.equal(connected.conversationId,conversation);
      await expectError(send(a,b),409,'CONVERSATION_ALREADY_EXISTS');
      await call(sender,'delete','/me/availability').expect(204);
      assert.equal((await action(recipient,inv.id,'accept').expect(200)).body.conversationId,conversation);
      await expectError(action(recipient,inv.id,'decline'),409,'INVITATION_NOT_PENDING');
      await expectError(action(sender,inv.id,'cancel'),409,'INVITATION_NOT_PENDING');
      await call(recipient,'get','/conversations').expect(200);
    });

    await t.test('accept versus cancel or decline has one terminal outcome',async()=>{
      for(const competing of ['cancel','decline']) {
        const a=await fixture(),b=await fixture(); const inv=(await send(a,b)).body;
        const results=await Promise.all([action(b,inv.id,'accept'),action(competing==='cancel'?a:b,inv.id,competing)]);
        assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
        const final=(await get(a,inv.id)).body;
        assert.ok(['accepted',competing==='cancel'?'cancelled':'declined'].includes(final.status));
        const conversations=await source.query('SELECT * FROM vibin.conversations WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)',[a.id,b.id]);
        assert.equal(conversations.length,final.status==='accepted'?1:0);
      }
    });

    await t.test('expired state and filters apply immediately without a worker, and enforce cooldown',async()=>{
      const a=await fixture(),b=await fixture();const inv=(await send(a,b)).body; await expire(inv.id);
      const expired=(await get(a,inv.id).expect(200)).body;
      assert.equal(expired.status,'expired'); assert.equal(expired.respondedAt,expired.expiresAt);
      assert.equal((await list(b,'direction=incoming&status=pending')).body.items.length,0);
      assert.equal((await list(b,'direction=incoming&status=expired')).body.items[0].id,inv.id);
      await expectError(action(b,inv.id,'accept'),410,'INVITATION_EXPIRED');
      await expectError(action(a,inv.id,'cancel'),410,'INVITATION_EXPIRED');
      assert.equal((await card(a,b)).body.invitationState,'cooldown');
      await expectError(send(a,b),429,'INVITATION_COOLDOWN');
      await source.query("UPDATE vibin.invitations SET retry_after=clock_timestamp()-interval '1 second' WHERE id=$1",[inv.id]);
      const next=(await send(b,a).expect(201)).body; assert.notEqual(next.id,inv.id);
      assert.equal((await source.query('SELECT status FROM vibin.invitations WHERE id=$1',[inv.id]))[0].status,'expired');
    });

    await t.test('expiry is rechecked after waiting for a concurrent transaction lock',async()=>{
      const a=await fixture(),b=await fixture(),inv=(await send(a,b)).body;
      const runner=source.createQueryRunner();await runner.connect();await runner.startTransaction();
      try {
        await runner.query('SELECT id FROM vibin.users WHERE id=ANY($1::uuid[]) ORDER BY id FOR UPDATE',[[a.id,b.id]]);
        await runner.query("UPDATE vibin.invitations SET expires_at=clock_timestamp()+interval '150 milliseconds' WHERE id=$1",[inv.id]);
        const response=action(b,inv.id,'accept').then(r=>r);
        await runner.query('SELECT pg_sleep(0.3)');await runner.commitTransaction();
        const result=await response;assert.equal(result.status,410);assert.equal(result.body.error.code,'INVITATION_EXPIRED');
        assert.equal((await source.query('SELECT * FROM vibin.conversations')).length,0);
      } finally {if(runner.isTransactionActive) await runner.rollbackTransaction();await runner.release();}
    });

    await t.test('decline imposes 24h both ways; cancel imposes 5min and cannot be repeated as a transition',async()=>{
      for(const verb of ['decline','cancel']) {
        const a=await fixture(),b=await fixture(),inv=(await send(a,b)).body;
        await action(verb==='decline'?b:a,inv.id,verb).expect(200);
        await expectError(action(verb==='decline'?b:a,inv.id,verb),409,'INVITATION_NOT_PENDING');
        for(const [sender,recipient] of [[a,b],[b,a]]) {
          const res=await send(sender,recipient).expect(429);
          assert.equal(res.body.error.code,'INVITATION_COOLDOWN');
          const seconds=Number(res.headers['retry-after']);
          const expected=verb==='decline'?86400:300; assert.ok(seconds<=expected && seconds>expected-5);
        }
        assert.equal((await card(a,b)).body.invitationState,'cooldown');
      }
    });

    const mutations={
      pause:async u=>{await call(u,'delete','/me/availability').expect(204);},
      stale:async u=>{await source.query("UPDATE vibin.user_locations SET valid_until=clock_timestamp()-interval '1 second' WHERE user_id=$1",[u.id]);},
      inaccurate:async u=>{await source.query('UPDATE vibin.availability_sessions SET location_accuracy_meters=500 WHERE user_id=$1',[u.id]);},
      interests:async u=>{await call(u,'put','/me/interests').send({interestIds:[]}).expect(200);},
      distance:async u=>{await source.query('UPDATE vibin.user_locations SET point=ST_SetSRID(ST_MakePoint(0,0),4326)::geography WHERE user_id=$1',[u.id]);},
    };
    await t.test('send rechecks actual match, including both participants and unknown recipients',async()=>{
      for(const change of Object.values(mutations)) {
        for(const side of ['sender','recipient']) {
          const a=await fixture(),b=await fixture();await change(side==='sender'?a:b);
          await expectError(send(a,b),409,'MATCH_UNAVAILABLE');
        }
      }
      const a=await fixture();await expectError(send(a,{id:randomUUID()}),409,'MATCH_UNAVAILABLE');
      assert.equal((await source.query('SELECT * FROM vibin.invitations')).length,0);
    });

    await t.test('accept rechecks match; failed acceptance leaves pending and no conversation',async()=>{
      for(const change of Object.values(mutations)) {
        for(const side of ['sender','recipient']) {
          const a=await fixture(),b=await fixture(),inv=(await send(a,b)).body;
          await change(side==='sender'?a:b);
          await expectError(action(b,inv.id,'accept'),409,'MATCH_UNAVAILABLE');
          assert.equal((await get(a,inv.id)).body.status,'pending');
        }
      }
      assert.equal((await source.query('SELECT * FROM vibin.conversations')).length,0);
    });

    await t.test('blocks in either direction hide invitations and prevent creation, replay and acceptance',async()=>{
      for(const direction of ['outgoing','incoming']) {
        const a=await fixture(),b=await fixture(),key=randomUUID(),inv=(await send(a,b,key)).body;
        await source.query('INSERT INTO vibin.blocks(blocker_id,blocked_id) VALUES($1,$2)',direction==='outgoing'?[a.id,b.id]:[b.id,a.id]);
        await get(a,inv.id).expect(404);await get(b,inv.id).expect(404);
        await action(b,inv.id,'accept').expect(404);
        assert.equal((await list(b)).body.items.length,0);
        await expectError(send(a,b),409,'MATCH_UNAVAILABLE');
        await expectError(send(a,b,key),409,'MATCH_UNAVAILABLE');
      }
    });

    await t.test('incoming/outgoing pagination has no duplicates; cursor is bound to actor and filters',async()=>{
      const a=await fixture(),b=await fixture(),c=await fixture(),d=await fixture();
      const invitations=[];for(const other of [b,c,d]) invitations.push((await send(a,other).expect(201)).body);
      const first=(await list(a,'direction=outgoing&limit=1').expect(200)).body;
      assert.equal(first.items[0].id,invitations[2].id);assert.ok(first.nextCursor);
      const rest=(await list(a,`direction=outgoing&limit=2&cursor=${first.nextCursor}`).expect(200)).body;
      assert.deepEqual(rest.items.map(i=>i.id),[invitations[1].id,invitations[0].id]);assert.equal(rest.nextCursor,null);
      await expectError(list(b,`direction=outgoing&cursor=${first.nextCursor}`),400,'INVALID_CURSOR');
      await expectError(list(a,`direction=incoming&cursor=${first.nextCursor}`),400,'INVALID_CURSOR');
      await expectError(list(a,`direction=outgoing&status=pending&cursor=${first.nextCursor}`),400,'INVALID_CURSOR');
      await expectError(list(a,`direction=outgoing&cursor=${first.nextCursor}x`),400,'INVALID_CURSOR');
      await list(a,'direction=outgoing&limit=51').expect(400);
      assert.equal((await list(b)).body.items[0].id,invitations[0].id);
      await action(b,invitations[0].id,'decline').expect(200);
      assert.equal((await list(a,'direction=outgoing&status=declined')).body.items[0].id,invitations[0].id);
    });

    await t.test('conversation creation and invitation acceptance roll back together on storage failure',async()=>{
      const a=await fixture(),b=await fixture(),inv=(await send(a,b)).body;
      await source.query('ALTER TABLE vibin.conversation_members ADD CONSTRAINT test_fail CHECK(false)');
      try { await action(b,inv.id,'accept').expect(500); }
      finally {await source.query('ALTER TABLE vibin.conversation_members DROP CONSTRAINT test_fail');}
      assert.equal((await get(a,inv.id)).body.status,'pending');
      assert.equal((await source.query('SELECT * FROM vibin.conversations')).length,0);
      await action(b,inv.id,'accept').expect(200);
    });

    await t.test('24h request key cleanup and create rate limits, with cancellation still available',async()=>{
      const a=await fixture(),b=await fixture(),key=randomUUID(),inv=(await send(a,b,key)).body;
      const [stored]=await source.query('SELECT expires_at,clock_timestamp() AS time FROM vibin.invitation_requests WHERE user_id=$1',[a.id]);
      assert.ok(Math.abs(stored.expires_at-stored.time-86400000)<3000);
      for(let i=1;i<10;i++) await send(a,b,key).expect(201);
      await expectError(send(a,b,key),429,'RATE_LIMITED');
      await action(a,inv.id,'cancel').expect(200);
      await source.query("UPDATE vibin.invitation_requests SET expires_at=clock_timestamp()-interval '1 second' WHERE user_id=$1",[a.id]);
      await app.get(InvitationsService).cleanup();
      assert.equal((await source.query('SELECT * FROM vibin.invitation_requests')).length,0);
    });
  } finally {
    await app?.close();if(source?.isInitialized) await source.destroy();
    if(created) await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`); await admin.end();
  }
});
