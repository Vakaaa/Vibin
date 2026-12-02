const {test}=require('node:test');
const assert=require('node:assert/strict');
const {randomUUID}=require('node:crypto');
const {mkdtemp,mkdir,readFile,writeFile,rm,unlink}=require('node:fs/promises');
const {join,relative,resolve,isAbsolute}=require('node:path');
const {tmpdir}=require('node:os');
const {Client}=require('pg');
const request=require('supertest');
const sharp=require('sharp');
require('dotenv').config({quiet:true});
const {createApp}=require('../../../dist/app');
const {parseEnvironment}=require('../../../dist/config/environment');
const {createDataSource}=require('../../../dist/database/data-source');
const {token,digest,hashPassword,encryptMail,decryptMail}=require('../../../dist/accounts/crypto');
const {DeviceService}=require('../../../dist/notifications/device.service');
const {dumpDatabase,restoreDatabase,manifest,verifyBundle,copyAvatars}=require('../../../scripts/lib/backup.cjs');

test('custom pg_dump restores schema, private data, encrypted jobs and avatar bytes into an isolated database',{timeout:120000},async()=>{
  const url=new URL(process.env.TEST_DATABASE_URL);assert.ok(['localhost','127.0.0.1'].includes(url.hostname));assert.equal(url.port,'55433');assert.equal(url.pathname,'/vibin_test');
  const sourceName='vibin_it_'+randomUUID().replaceAll('-',''),targetName='vibin_restore_'+randomUUID().replaceAll('-','');
  const temporary=await mkdtemp(join(tmpdir(),'vibin-recovery-test-')),avatars=join(temporary,'original'),bundle=join(temporary,'bundle'),restoredAvatars=join(temporary,'restored');
  const admin=new Client({connectionString:url.toString()});await admin.connect();
  let source,restored,app,sourceCreated=false,targetCreated=false;
  const password='Recovery-test-password-2026',pushToken='recovery-fcm-token-'+randomUUID();
  try{
    await admin.query(`CREATE DATABASE "${sourceName}" TEMPLATE template0`);sourceCreated=true;url.pathname='/'+sourceName;
    const config=parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),DATABASE_QUERY_TIMEOUT_MS:'15000',AVATAR_DIRECTORY:avatars});
    source=createDataSource(config);await source.initialize();await source.runMigrations();
    app=await createApp(config,false);await app.init();let api=request(app.getHttpServer());
    const users=[{id:randomUUID(),access:token()},{id:randomUUID(),access:token()}],hash=await hashPassword(password),[a,b]=users;
    for(const u of users){
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,clock_timestamp())',[u.id,u.id+'@example.test',hash]);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name,bio) VALUES($1,$2,$3)',[u.id,'Before snapshot','Original bio']);
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,clock_timestamp()+interval '1 hour',clock_timestamp()+interval '1 day')`,[randomUUID(),u.id,digest(u.access),digest(token())]);
    }
    const call=(u,m,path)=>api[m]('/api/v1'+path).set('Authorization',`Bearer ${u.access}`);
    await call(b,'put','/me/devices/'+randomUUID()).send({platform:'ios',pushToken}).expect(200);
    await call(a,'put','/me/interests').send({interestIds:['10000000-0000-4000-8000-000000000001']}).expect(200);
    const availability=(await call(a,'post','/me/availability').set('Idempotency-Key',randomUUID()).send({radiusMeters:100}).expect(201)).body;
    // Recovery verifies persisted geography, not GPS timestamp validation (covered
    // by discovery.integration). Seed both spatial rows with one database clock
    // snapshot so Docker clock corrections cannot break backup fixture setup.
    await source.query(`WITH point AS (INSERT INTO vibin.user_locations(user_id,availability_id,point,sample_hash,received_at,valid_until)
      VALUES($1,$2,ST_SetSRID(ST_MakePoint(69.2401,41.2995),4326)::geography,'recovery-fixture',
        statement_timestamp(),statement_timestamp()+interval '120 seconds') RETURNING user_id)
      UPDATE vibin.availability_sessions SET location_captured_at=statement_timestamp(),location_accuracy_meters=5,
        location_valid_until=statement_timestamp()+interval '120 seconds' WHERE user_id IN (SELECT user_id FROM point)`,[a.id,availability.id]);
    const png=await sharp({create:{width:12,height:12,channels:3,background:'#8855dd'}}).png().toBuffer();
    const avatar=(await call(a,'post','/me/avatar').attach('file',png,{filename:'avatar.png',contentType:'image/png'}).expect(200)).body;
    const avatarPath=new URL(avatar.avatarUrl).pathname,avatarKey=avatarPath.split('/').at(-1);
    const originalBytes=await readFile(join(avatars,avatarKey));
    const conversation=randomUUID();await source.query('INSERT INTO vibin.conversations(id,user_a,user_b) VALUES($1,LEAST($2::uuid,$3::uuid),GREATEST($2::uuid,$3::uuid))',[conversation,a.id,b.id]);
    await source.query('INSERT INTO vibin.conversation_members(conversation_id,user_id) VALUES($1,$2),($1,$3)',[conversation,a.id,b.id]);
    const message=(await call(a,'post',`/conversations/${conversation}/messages`).send({text:'Recovered private text',clientMessageId:randomUUID()}).expect(201)).body;
    await call(b,'put',`/conversations/${conversation}/meeting-feedback`).send({metInPerson:true}).expect(200);
    await call(b,'post','/reports').set('Idempotency-Key',randomUUID()).send({reportedUserId:a.id,messageId:message.id,reason:'other',details:'Recovery fixture'}).expect(201);
    const mail={to:a.id+'@example.test',purpose:'verify',code:'12345678'};
    await source.query("INSERT INTO vibin.mail_jobs(id,user_id,purpose,payload,expires_at) VALUES($1,$2,'verify',$3,clock_timestamp()+interval '10 minutes')",[randomUUID(),a.id,encryptMail(config.authSecret,mail)]);
    await app.close();app=undefined; // Quiesce every API writer before copying database + files.
    await mkdir(bundle);await dumpDatabase('db-test',sourceName,join(bundle,'database.dump'));await copyAvatars(avatars,join(bundle,'avatars'));
    const snapshot=await manifest(bundle);assert.equal(snapshot.avatars.length,1);await verifyBundle(bundle);
    const saved=await readFile(join(bundle,'avatars',avatarKey));await writeFile(join(bundle,'avatars',avatarKey),'corrupted');
    await assert.rejects(verifyBundle(bundle),/checksum mismatch/);await writeFile(join(bundle,'avatars',avatarKey),saved);await verifyBundle(bundle);
    await assert.rejects(restoreDatabase('db-test','vibin_test',join(bundle,'database.dump')),/disposable database/);
    await source.query('UPDATE vibin.profiles SET display_name=$2 WHERE user_id=$1',[a.id,'Changed after backup']);await unlink(join(avatars,avatarKey));
    await admin.query(`CREATE DATABASE "${targetName}" TEMPLATE template0`);targetCreated=true;
    await restoreDatabase('db-test',targetName,join(bundle,'database.dump'));await copyAvatars(join(bundle,'avatars'),restoredAvatars);
    url.pathname='/'+targetName;const restoredConfig={...config,databaseUrl:url.toString(),avatarDirectory:restoredAvatars,pushProvider:'disabled'};
    restored=createDataSource(restoredConfig);await restored.initialize();assert.deepEqual(await restored.runMigrations(),[]);
    app=await createApp(restoredConfig,false);await app.init();api=request(app.getHttpServer());
    await api.get('/health/ready').expect(200);const profile=(await call(a,'get','/me').expect(200)).body;
    assert.equal(profile.displayName,'Before snapshot');assert.equal(profile.interests.length,1);
    assert.deepEqual((await api.get(avatarPath).expect(200)).body,originalBytes);
    await api.post('/api/v1/auth/login').send({email:a.id+'@example.test',password}).expect(200);
    const messages=(await call(b,'get',`/conversations/${conversation}/messages`).expect(200)).body.items;assert.deepEqual(messages,[message]);
    assert.equal((await call(b,'get',`/conversations/${conversation}`).expect(200)).body.unreadCount,1);
    assert.equal((await call(b,'get',`/conversations/${conversation}/meeting-feedback`).expect(200)).body.metInPerson,true);
    const [position]=await restored.query('SELECT ST_X(point::geometry) AS longitude,ST_Y(point::geometry) AS latitude FROM vibin.user_locations WHERE user_id=$1',[a.id]);
    assert.deepEqual(position,{longitude:69.2401,latitude:41.2995});
    const [device]=await restored.query('SELECT token_cipher FROM vibin.devices WHERE user_id=$1',[b.id]);assert.equal(app.get(DeviceService).unseal(device.token_cipher),pushToken);
    const [mailJob]=await restored.query('SELECT payload,status FROM vibin.mail_jobs WHERE user_id=$1',[a.id]);assert.equal(mailJob.status,'pending');assert.deepEqual(decryptMail(config.authSecret,mailJob.payload),mail);
    const [pushJob]=await restored.query('SELECT status,attempts FROM vibin.notification_jobs');assert.deepEqual(pushJob,{status:'pending',attempts:0});
    assert.equal((await restored.query('SELECT count(*)::int AS n FROM vibin.reports'))[0].n,1);
    assert.equal((await source.query('SELECT display_name FROM vibin.profiles WHERE user_id=$1',[a.id]))[0].display_name,'Changed after backup');
    // Restored trigger still revokes devices and their queue when a session is revoked.
    await call(b,'post','/auth/logout').expect(204);assert.equal((await restored.query('SELECT * FROM vibin.devices')).length,0);
  }finally{
    await app?.close();if(restored?.isInitialized)await restored.destroy();if(source?.isInitialized)await source.destroy();
    if(targetCreated)await admin.query(`DROP DATABASE "${targetName}" WITH (FORCE)`);if(sourceCreated)await admin.query(`DROP DATABASE "${sourceName}" WITH (FORCE)`);await admin.end();
    const rel=relative(resolve(tmpdir()),resolve(temporary));if(!rel.startsWith('..')&&!isAbsolute(rel)&&rel.startsWith('vibin-recovery-test-'))await rm(temporary,{recursive:true,force:true});
  }
});
