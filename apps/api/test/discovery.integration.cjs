const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { Client } = require('pg');
const request = require('supertest');
require('dotenv').config({ quiet: true });
const { createApp } = require('../../../dist/app');
const { parseEnvironment } = require('../../../dist/config/environment');
const { createDataSource } = require('../../../dist/database/data-source');
const { token, digest } = require('../../../dist/accounts/crypto');
const { PresenceService } = require('../../../dist/presence/presence.service');

test('availability and discovery through authenticated HTTP on real PostGIS', { timeout: 120000 }, async (t) => {
  assert.ok(process.env.TEST_DATABASE_URL, 'TEST_DATABASE_URL is required');
  const url = new URL(process.env.TEST_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));
  assert.ok(url.pathname.endsWith('_test'));
  const name = `vibin_it_${randomUUID().replaceAll('-', '')}`;
  assert.match(name, /^vibin_it_[a-f0-9]{32}$/);
  const admin = new Client({ connectionString: url.toString() });
  let source, app, created = false;
  await admin.connect();
  try {
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`); created = true;
    url.pathname = `/${name}`;
    const config = parseEnvironment({ NODE_ENV: 'test', DATABASE_URL: url.toString(), DATABASE_QUERY_TIMEOUT_MS: '15000' });
    source = createDataSource(config); await source.initialize(); await source.runMigrations();
    // Docker Desktop's VM clock can drift after host sleep. Database time is
    // authoritative for TTLs; fixtures model a device with a synchronized clock.
    const [clock] = await source.query('SELECT clock_timestamp() AS time');
    const clockOffset = clock.time.getTime() - Date.now();
    const clockNow = () => Date.now() + clockOffset;
    app = await createApp(config, false); await app.init();
    const api = request(app.getHttpServer());
    const interest = n => `10000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
    const call = (method, path, user) => api[method](`/api/v1${path}`).set('Authorization', `Bearer ${user.access}`);
    async function fixture(ids = [1], display = 'Test user') {
      const user = { id: randomUUID(), access: token() };
      // Authentication itself is covered by accounts.integration. Fixtures still
      // use real bearer sessions and the actual guard on every HTTP operation.
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,now())', [user.id, `${user.id}@example.test`, 'disabled-test-password']);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name,bio) VALUES($1,$2,$3)', [user.id, display, 'Test bio']);
      if (ids.length) await source.query('INSERT INTO vibin.user_interests(user_id,interest_id) SELECT $1,unnest($2::uuid[])', [user.id, ids.map(interest)]);
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,now()+interval '1 hour',now()+interval '1 day')`, [randomUUID(), user.id, digest(user.access), digest(token())]);
      return user;
    }
    const start = (user, radius = 100, key = randomUUID()) => call('post','/me/availability',user).set('Idempotency-Key',key).send({ radiusMeters: radius });
    async function position(distance) {
      const [point] = await source.query(`SELECT ST_X(p::geometry) AS longitude,ST_Y(p::geometry) AS latitude FROM
        (SELECT ST_Project(ST_SetSRID(ST_MakePoint(69.2401,41.2995),4326)::geography,$1::double precision,pi()/2) AS p) s`, [distance]);
      return point;
    }
    async function sample(user, distance = 0, accuracy = 5, time = new Date(clockNow()).toISOString()) {
      return { availabilityId: user.availability.id, ...await position(distance), accuracyMeters: accuracy, capturedAt: time };
    }
    async function active(ids = [1], radius = 100, distance = 0) {
      const user = await fixture(ids);
      user.availability = (await start(user,radius).expect(201)).body;
      user.sample = await sample(user,distance);
      await call('put','/me/location',user).send(user.sample).expect(200);
      return user;
    }
    async function clean() {
      // Only this test's freshly created database; cascading deletes remove fixtures.
      await source.query('DELETE FROM vibin.users');
      await source.query('DELETE FROM vibin.auth_rate_limits');
    }
    async function error(req, status, code) { assert.equal((await req.expect(status)).body.error.code, code); }
    t.beforeEach(clean);

    await t.test('auth, validation, incomplete profiles and initial state', async () => {
      await api.get('/api/v1/discovery').expect(401);
      await api.put('/api/v1/me/location').send({}).expect(401);
      const user = await fixture([], '');
      const initial = (await call('get','/me/availability',user).expect(200)).body;
      assert.deepEqual(initial, { id:null, status:'paused', radiusMeters:100, expiresAt:null, locationStatus:'missing', locationValidUntil:null });
      await error(start(user),409,'PROFILE_INCOMPLETE');
      await error(call('get','/discovery',user),409,'PROFILE_INCOMPLETE');
      await start(user,75).expect(400);
      await call('post','/me/availability',user).send({radiusMeters:100}).expect(400);
      await call('post','/me/availability',user).set('Idempotency-Key',randomUUID()).send({radiusMeters:100,userId:randomUUID()}).expect(400);
      await clean();
    });

    await t.test('start is idempotent, concurrent starts serialize, pause cannot be undone by a retry', async () => {
      const user = await fixture(); const key = randomUUID();
      const results = await Promise.all([start(user,100,key).expect(201),start(user,100,key).expect(201)]);
      assert.deepEqual(results[0].body,results[1].body);
      user.availability = results[0].body;
      assert.ok(Math.abs(Date.parse(user.availability.expiresAt)-clockNow()-1800000)<3000);
      await error(start(user,300,key),409,'IDEMPOTENCY_CONFLICT');
      await error(start(user),409,'AVAILABILITY_ALREADY_ACTIVE');
      const changed = (await call('patch','/me/availability',user).send({radiusMeters:300}).expect(200)).body;
      assert.equal(changed.expiresAt,user.availability.expiresAt);
      await call('delete','/me/availability',user).expect(204);
      assert.deepEqual((await start(user,100,key).expect(201)).body,user.availability);
      assert.equal((await call('get','/me/availability',user)).body.status,'paused');
      const concurrent = await Promise.all([start(user),start(user)]);
      assert.deepEqual(concurrent.map(r=>r.status).sort(),[201,409]);
      await error(call('put','/me/location',user).send(await sample(user)),409,'AVAILABILITY_INACTIVE');
      await clean();
    });

    await t.test('location timestamps, sample ordering, retries and accuracy thresholds', async () => {
      const user = await fixture(); user.availability = (await start(user,50)).body;
      await error(call('get','/discovery',user),409,'LOCATION_MISSING');
      const base = await sample(user,0,25,new Date(clockNow()-1000).toISOString());
      const first = (await call('put','/me/location',user).send(base).expect(200)).body;
      assert.equal(first.locationStatus,'fresh');
      assert.equal(Date.parse(first.validUntil),Date.parse(base.capturedAt)+120000);
      assert.deepEqual((await call('put','/me/location',user).send(base).expect(200)).body,first);
      await error(call('put','/me/location',user).send({...base,latitude:0}),409,'LOCATION_OUTDATED');
      await error(call('put','/me/location',user).send({...base,capturedAt:new Date(clockNow()-2000).toISOString()}),409,'LOCATION_OUTDATED');
      await error(call('put','/me/location',user).send({...base,capturedAt:new Date(clockNow()-121000).toISOString()}),409,'LOCATION_STALE');
      await error(call('put','/me/location',user).send({...base,capturedAt:new Date(clockNow()+16000).toISOString()}),400,'LOCATION_INVALID');
      await call('put','/me/location',user).send({...base,capturedAt:base.capturedAt.slice(0,-1)}).expect(400);
      await call('put','/me/location',user).send({...base,latitude:91}).expect(400);
      await call('put','/me/location',user).send({...base,longitude:'69'}).expect(400);
      await call('put','/me/location',user).send({...base,accuracyMeters:0}).expect(400);
      await call('put','/me/location',user).send({...base,userId:randomUUID()}).expect(400);
      let offset = 0;
      for (const [radius,threshold] of [[50,25],[100,50],[300,100],[1000,100]]) {
        await call('patch','/me/availability',user).send({radiusMeters:radius}).expect(200);
        for (const [accuracy,expected] of [[threshold+1,'inaccurate'],[threshold,'fresh']]) {
          const res = await call('put','/me/location',user).send({...base,accuracyMeters:accuracy,capturedAt:new Date(clockNow()+(++offset)*100).toISOString()}).expect(200);
          assert.equal(res.body.locationStatus,expected);
          if (expected==='inaccurate') await error(call('get','/discovery',user),409,'LOCATION_INACCURATE');
          else await call('get','/discovery',user).expect(200);
          assert.ok(Date.parse(res.body.validUntil)<=Date.parse(res.body.receivedAt)+120000);
        }
      }
      await clean();
    });

    await t.test('real geodesic boundary for every supported radius and mutual radius', async () => {
      for (const radius of [50,100,300,1000]) {
        const viewer = await active([1],radius);
        const inside = await active([1],1000,radius-2);
        await active([1],1000,radius+2);
        const result = (await call('get','/discovery',viewer).expect(200)).body;
        assert.deepEqual(result.items.map(x=>x.userId),[inside.id]);
        assert.equal(result.summary.matchingUsersCount,1);
        assert.equal(result.items[0].proximity,radius===1000?'within_1km':'nearby');
        assert.deepEqual((await call('get',`/discovery/users/${inside.id}`,viewer).expect(200)).body,result.items[0]);
        await clean();
      }
      const viewer = await active([1],1000);
      const narrow = await active([1],50,60);
      assert.equal((await call('get','/discovery',viewer).expect(200)).body.items.length,0);
      await call('patch','/me/availability',narrow).send({radiusMeters:100}).expect(200);
      assert.equal((await call('get','/discovery',viewer).expect(200)).body.items[0].userId,narrow.id);
      await clean();
    });

    await t.test('visibility filters and both block directions also protect individual cards', async () => {
      const viewer = await active(); const visible = await active([1],100,10);
      const hidden = [];
      hidden.push(await active([2],100,10));
      const paused = await active([1],100,10); hidden.push(paused);
      await call('delete','/me/availability',paused).expect(204);
      const expired = await active([1],100,10); hidden.push(expired);
      await source.query("UPDATE vibin.availability_sessions SET expires_at=now()-interval '1 second' WHERE user_id=$1",[expired.id]);
      const stale = await active([1],100,10); hidden.push(stale);
      await source.query("UPDATE vibin.user_locations SET valid_until=now()-interval '1 second' WHERE user_id=$1",[stale.id]);
      const inaccurate = await active([1],100,10); hidden.push(inaccurate);
      await call('put','/me/location',inaccurate).send(await sample(inaccurate,10,51,new Date(clockNow()+100).toISOString())).expect(200);
      const incomplete = await active([1],100,10); hidden.push(incomplete);
      await call('put','/me/interests',incomplete).send({interestIds:[]}).expect(200);
      const outgoing = await active([1],100,10), incoming = await active([1],100,10); hidden.push(outgoing,incoming);
      await source.query('INSERT INTO vibin.blocks(blocker_id,blocked_id) VALUES($1,$2),($3,$1)',[viewer.id,outgoing.id,incoming.id]);
      const result = (await call('get','/discovery',viewer).expect(200)).body;
      assert.deepEqual(result.items.map(x=>x.userId),[visible.id]); assert.equal(result.summary.matchingUsersCount,1);
      for (const user of [...hidden,viewer]) await call('get',`/discovery/users/${user.id}`,viewer).expect(404);
      await call('get',`/discovery/users/${randomUUID()}`,viewer).expect(404);
      await call('get','/discovery/users/not-a-uuid',viewer).expect(400);
      assert.deepEqual(Object.keys(result.items[0]).sort(),['userId','displayName','bio','avatarUrl','commonInterests','commonInterestCount','proximity','invitationState','invitationId','conversationId'].sort());
      assert.doesNotMatch(JSON.stringify(result),/latitude|longitude|distance|azimuth|email|password|point/i);
      await clean();
    });

    await t.test('rank, stable pagination, shared count, signed and context-bound cursors', async () => {
      const viewer = await active([1,2]);
      const first = await active([1,2],100,15), second = await active([1],100,5), third = await active([2],100,10);
      const page = (await call('get','/discovery?limit=1',viewer).expect(200)).body;
      assert.equal(page.items[0].userId,first.id); assert.equal(page.items[0].commonInterestCount,2);
      assert.equal(page.summary.matchingUsersCount,3); assert.ok(page.nextCursor);
      const rest = (await call('get',`/discovery?limit=2&cursor=${page.nextCursor}`,viewer).expect(200)).body;
      assert.deepEqual(rest.items.map(x=>x.userId),[second.id,third.id].sort());
      assert.equal(rest.nextCursor,null); assert.equal(rest.summary.matchingUsersCount,3);
      const payload = JSON.parse(Buffer.from(page.nextCursor.split('.')[0],'base64url').toString());
      assert.doesNotMatch(JSON.stringify(payload),/latitude|longitude|distance|point/i);
      await error(call('get',`/discovery?cursor=${page.nextCursor}x`,viewer),400,'INVALID_CURSOR');
      await error(call('get',`/discovery?cursor=${page.nextCursor}`,second),400,'INVALID_CURSOR');
      await call('get','/discovery?limit=0',viewer).expect(400);
      await call('get','/discovery?limit=51',viewer).expect(400);
      await call('get','/discovery?latitude=0',viewer).expect(400);
      await call('patch','/me/availability',viewer).send({radiusMeters:300}).expect(200);
      await error(call('get',`/discovery?cursor=${page.nextCursor}`,viewer),400,'INVALID_CURSOR');
      const fresh = (await call('get','/discovery?limit=1',viewer)).body;
      await call('put','/me/location',viewer).send(await sample(viewer,0,5,new Date(clockNow()+100).toISOString())).expect(200);
      await error(call('get',`/discovery?cursor=${fresh.nextCursor}`,viewer),400,'INVALID_CURSOR');
      const beforeInterests = (await call('get','/discovery?limit=1',viewer)).body;
      await call('put','/me/interests',viewer).send({interestIds:[interest(1)]}).expect(200);
      await error(call('get',`/discovery?cursor=${beforeInterests.nextCursor}`,viewer),400,'INVALID_CURSOR');
      await clean();
    });

    await t.test('expiry takes effect before cleanup; pause deletes coordinates immediately', async () => {
      const viewer = await active(); const candidate = await active([1],100,10);
      await source.query("UPDATE vibin.availability_sessions SET location_valid_until=now()-interval '1 second' WHERE user_id=$1",[candidate.id]);
      await source.query("UPDATE vibin.user_locations SET valid_until=now()-interval '1 second' WHERE user_id=$1",[candidate.id]);
      assert.equal((await call('get','/me/availability',candidate)).body.locationStatus,'stale');
      await error(call('get','/discovery',candidate),409,'LOCATION_STALE');
      assert.equal((await call('get','/discovery',viewer)).body.summary.matchingUsersCount,0);
      assert.equal((await source.query('SELECT * FROM vibin.user_locations WHERE user_id=$1',[candidate.id])).length,1);
      await app.get(PresenceService).cleanup();
      assert.equal((await source.query('SELECT * FROM vibin.user_locations WHERE user_id=$1',[candidate.id])).length,0);
      assert.equal((await call('get','/me/availability',candidate)).body.locationStatus,'stale');
      await call('put','/me/location',candidate).send(await sample(candidate,10,5,new Date(clockNow()+100).toISOString())).expect(200);
      await call('delete','/me/availability',candidate).expect(204);
      await call('delete','/me/availability',candidate).expect(204);
      assert.equal((await source.query('SELECT * FROM vibin.user_locations WHERE user_id=$1',[candidate.id])).length,0);
      await source.query("UPDATE vibin.availability_sessions SET expires_at=now()-interval '1 second' WHERE user_id=$1",[viewer.id]);
      assert.equal((await call('get','/me/availability',viewer)).body.status,'expired');
      await error(call('get','/discovery',viewer),409,'AVAILABILITY_INACTIVE');
      await app.get(PresenceService).cleanup();
      assert.equal((await source.query('SELECT * FROM vibin.user_locations')).length,0);
      await clean();
    });

    await t.test('rate limit is shared by search and cards; pause remains accessible', async () => {
      const viewer = await active();
      for(let i=0;i<60;i++) await call('get','/discovery',viewer).expect(200);
      const limited = await call('get',`/discovery/users/${randomUUID()}`,viewer).expect(429);
      assert.ok(Number(limited.headers['retry-after'])>0);
      await call('delete','/me/availability',viewer).expect(204);
      const [index] = await source.query("SELECT indexdef FROM pg_indexes WHERE schemaname='vibin' AND indexname='user_locations_point_gist'");
      assert.match(index.indexdef,/USING gist/);
    });
  } finally {
    await app?.close();
    if (source?.isInitialized) await source.destroy();
    if(created) await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);
    await admin.end();
  }
});
