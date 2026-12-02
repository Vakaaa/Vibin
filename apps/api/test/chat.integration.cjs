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
const {token,digest}=require('../../../dist/accounts/crypto');
const {RealtimeService}=require('../../../dist/chat/realtime.service');

test('private chat HTTP, durable state and real Socket.IO clients',{timeout:120000},async t=>{
  assert.ok(process.env.TEST_DATABASE_URL);
  const url=new URL(process.env.TEST_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));assert.ok(url.pathname.endsWith('_test'));
  const name=`vibin_it_${randomUUID().replaceAll('-','')}`;assert.match(name,/^vibin_it_[a-f0-9]{32}$/);
  const admin=new Client({connectionString:url.toString()});await admin.connect();
  let app,source,created=false,api,base;
  const sockets=new Set();
  try {
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`);created=true;url.pathname=`/${name}`;
    const config=parseEnvironment({NODE_ENV:'test',DATABASE_URL:url.toString(),DATABASE_QUERY_TIMEOUT_MS:'15000',CORS_ORIGINS:'https://client.example'});
    source=createDataSource(config);await source.initialize();await source.runMigrations();
    async function boot(){app=await createApp(config,false);await app.listen(0,'127.0.0.1');api=request(app.getHttpServer());base=`http://127.0.0.1:${app.getHttpServer().address().port}`;}
    await boot();
    const call=(u,m,path)=>api[m]('/api/v1'+path).set('Authorization',`Bearer ${u.access}`);
    const send=(u,id,text='Привет',clientMessageId=randomUUID())=>call(u,'post',`/conversations/${id}/messages`).send({text,clientMessageId});
    const history=(u,id,q='')=>call(u,'get',`/conversations/${id}/messages${q?'?'+q:''}`);
    const read=(u,id,n)=>call(u,'put',`/conversations/${id}/read`).send({lastReadSequence:n});
    const get=(u,id)=>call(u,'get',`/conversations/${id}`);
    const list=(u,q='')=>call(u,'get','/conversations'+(q?'?'+q:''));
    const error=async(req,status,code)=>assert.equal((await req.expect(status)).body.error.code,code);
    async function session(id){
      const u={id,access:token(),refresh:token(),sessionId:randomUUID()};
      await source.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,clock_timestamp()+interval '1 hour',clock_timestamp()+interval '1 day')`,[u.sessionId,id,digest(u.access),digest(u.refresh)]);return u;
    }
    async function user(){const id=randomUUID();
      await source.query('INSERT INTO vibin.users(id,email,password_hash,email_verified_at) VALUES($1,$2,$3,clock_timestamp())',[id,`${id}@example.test`,'disabled-test-password']);
      await source.query('INSERT INTO vibin.profiles(user_id,display_name) VALUES($1,$2)',[id,'Chat test']);return session(id);
    }
    async function conversation(a,b){
      const id=randomUUID();await source.query('INSERT INTO vibin.conversations(id,user_a,user_b) VALUES($1,LEAST($2::uuid,$3::uuid),GREATEST($2::uuid,$3::uuid))',[id,a.id,b.id]);
      await source.query('INSERT INTO vibin.conversation_members(conversation_id,user_id) VALUES($1,$2),($1,$3)',[id,a.id,b.id]);return id;
    }
    async function pair(){const a=await user(),b=await user();return {a,b,id:await conversation(a,b)};}
    async function waitFor(predicate,description){const until=Date.now()+3000;while(!predicate()){if(Date.now()>until)assert.fail(description);await new Promise(r=>setTimeout(r,10));}}
    async function connect(u,options={}){
      const socket=io(base+'/realtime',{forceNew:true,autoConnect:false,transports:['websocket'],reconnection:false,timeout:2000,auth:{accessToken:u.access},...options});
      sockets.add(socket);const events=[];socket.onAny((event,data)=>events.push({event,data}));
      await new Promise((resolve,reject)=>{socket.once('connect',resolve);socket.once('connect_error',reject);socket.connect();});
      return {socket,events};
    }
    const received=(client,event)=>client.events.filter(e=>e.event===event).map(e=>e.data);
    async function clean(){for(const s of sockets)s.disconnect();sockets.clear();await source.query('DELETE FROM vibin.users');await source.query('DELETE FROM vibin.auth_rate_limits');}
    t.beforeEach(clean);

    await t.test('accepted invitation unlocks chat, without requiring ongoing presence',async()=>{
      const a=await user(),b=await user();
      for(const u of [a,b]){
        await call(u,'put','/me/interests').send({interestIds:['10000000-0000-4000-8000-000000000001']}).expect(200);
        const availability=(await call(u,'post','/me/availability').set('Idempotency-Key',randomUUID()).send({radiusMeters:100}).expect(201)).body;
        const [clock]=await source.query('SELECT clock_timestamp() AS time');
        await call(u,'put','/me/location').send({availabilityId:availability.id,latitude:41.2995,longitude:69.2401,accuracyMeters:5,capturedAt:clock.time.toISOString()}).expect(200);
      }
      const invitation=(await call(a,'post','/invitations').set('Idempotency-Key',randomUUID()).send({recipientUserId:b.id}).expect(201)).body;
      assert.equal((await list(a)).body.items.length,0);
      const id=(await call(b,'post',`/invitations/${invitation.id}/accept`).expect(200)).body.conversationId;
      await call(a,'delete','/me/availability').expect(204);await call(b,'delete','/me/availability').expect(204);
      assert.equal((await get(a,id)).body.lastMessage,null);
      await send(a,id).expect(201);assert.equal((await history(b,id)).body.items.length,1);
    });
    await t.test('membership and validation apply to every chat route',async()=>{
      const {a,b,id}=await pair(),outsider=await user();await api.get('/api/v1/conversations').expect(401);
      assert.equal((await list(outsider)).body.items.length,0);
      await get(outsider,id).expect(404);await history(outsider,id).expect(404);await send(outsider,id).expect(404);await read(outsider,id,0).expect(404);
      await get(a,randomUUID()).expect(404);await get(a,'bad-id').expect(400);
      for(const text of ['', ' \n\t', '\u00a0','a'.repeat(2001),'bad\u0000text'])await send(a,id,text).expect(400);
      await call(a,'post',`/conversations/${id}/messages`).send({text:'hello',clientMessageId:randomUUID(),senderUserId:b.id}).expect(400);
      await send(a,id,'hello','invalid').expect(400);await read(a,id,-1).expect(400);await read(a,id,'1').expect(400);
      await history(a,id,'limit=51').expect(400);await history(a,id,'afterSequence=1.5').expect(400);
      const msg=(await send(a,id,'  <b>plain text</b> 😀  ').expect(201)).body;
      assert.equal(msg.text,'  <b>plain text</b> 😀  ');assert.equal(msg.senderUserId,a.id);
      assert.deepEqual(Object.keys(msg).sort(),['id','conversationId','senderUserId','clientMessageId','sequence','text','isDeleted','createdAt'].sort());
      assert.doesNotMatch(JSON.stringify((await get(b,id)).body),/email|password|latitude|longitude|accessToken/);
    });
    await t.test('concurrent retries deduplicate, conflicting text fails, independent sends have contiguous sequence',async()=>{
      const {a,b,id}=await pair(),key=randomUUID();
      const responses=await Promise.all(Array.from({length:5},()=>send(a,id,'one',key)));
      assert.equal(responses.filter(r=>r.status===201).length,1);assert.equal(responses.filter(r=>r.status===200).length,4);
      responses.forEach(r=>assert.deepEqual(r.body,responses[0].body));
      await error(send(a,id,'different',key),409,'IDEMPOTENCY_CONFLICT');
      await Promise.all(Array.from({length:6},(_,i)=>send(i%2?a:b,id,`parallel ${i}`).expect(201)));
      const ownKey=(await send(b,id,'same client key, other author',key).expect(201)).body;assert.equal(ownKey.sequence,8);
      assert.deepEqual((await history(a,id)).body.items.map(m=>m.sequence),[1,2,3,4,5,6,7,8]);
      assert.equal((await get(a,id)).body.lastMessage.id,ownKey.id);
    });
    await t.test('history and recovery pagination are ordered, bounded and cursor-bound',async()=>{
      const {a,b,id}=await pair();for(let i=1;i<=7;i++)await send(a,id,String(i)).expect(201);
      const page=(await history(b,id,'limit=2')).body;assert.deepEqual(page.items.map(m=>m.sequence),[6,7]);assert.equal(page.nextAfterSequence,null);assert.equal(page.hasMore,true);
      const older=(await history(b,id,`limit=2&cursor=${page.nextCursor}`)).body;assert.deepEqual(older.items.map(m=>m.sequence),[4,5]);
      const oldest=(await history(b,id,`limit=50&cursor=${older.nextCursor}`)).body;assert.deepEqual(oldest.items.map(m=>m.sequence),[1,2,3]);assert.equal(oldest.nextCursor,null);
      const next=(await history(b,id,'limit=2&afterSequence=3')).body;assert.deepEqual(next.items.map(m=>m.sequence),[4,5]);assert.equal(next.nextAfterSequence,5);assert.equal(next.hasMore,true);assert.equal(next.nextCursor,null);
      const empty=(await history(b,id,'afterSequence=7')).body;assert.deepEqual(empty,{items:[],nextCursor:null,nextAfterSequence:7,hasMore:false});
      await error(history(b,id,'afterSequence=8'),400,'INVALID_SEQUENCE');
      await history(b,id,`cursor=${page.nextCursor}&afterSequence=0`).expect(400);
      await error(history(b,id,`cursor=${page.nextCursor}x`),400,'INVALID_CURSOR');
      await error(history(a,id,`cursor=${page.nextCursor}`),400,'INVALID_CURSOR');
      const other=await conversation(b,await user());await error(history(b,other,`cursor=${page.nextCursor}`),400,'INVALID_CURSOR');
    });
    await t.test('unread counts exclude own messages, span all conversations and read pointer never regresses',async()=>{
      const {a,b,id}=await pair(),c=await user(),other=await conversation(b,c);
      await send(a,id,'a1');await send(a,id,'a2');await send(b,id,'b3');await send(c,other,'c1');
      assert.equal((await list(b)).body.totalUnreadCount,3);assert.equal((await get(b,id)).body.unreadCount,2);
      assert.equal((await get(a,id)).body.unreadCount,1);await history(b,id);assert.equal((await get(b,id)).body.unreadCount,2);
      assert.deepEqual((await read(b,id,2).expect(200)).body,{lastReadSequence:2,unreadCount:0,totalUnreadCount:1});
      const raced=await Promise.all([read(b,id,1).expect(200),read(b,id,3).expect(200)]);assert.ok(raced.every(r=>r.body.lastReadSequence>=2));
      assert.equal((await read(b,id,0)).body.lastReadSequence,3);
      await error(read(b,id,4),400,'INVALID_SEQUENCE');assert.equal((await get(b,id)).body.lastReadSequence,3);
      assert.equal((await read(b,other,1)).body.totalUnreadCount,0);
    });
    await t.test('conversation list orders by activity and paginates without exposing another user list',async()=>{
      const {a,b,id}=await pair(),other=await conversation(a,await user());
      assert.deepEqual((await list(a)).body.items.map(c=>c.id),[other,id]);
      await send(b,id,'new activity');
      const page=(await list(a,'limit=1')).body;assert.equal(page.items[0].id,id);assert.equal(page.totalUnreadCount,1);
      assert.equal((await list(a,`cursor=${page.nextCursor}`)).body.items[0].id,other);
      await error(list(b,`cursor=${page.nextCursor}`),400,'INVALID_CURSOR');
      await error(list(a,`cursor=${page.nextCursor}x`),400,'INVALID_CURSOR');
    });
    await t.test('real Socket.IO delivers committed messages to both users and devices, never outsiders',async()=>{
      const {a,b,id}=await pair(),b2=await session(b.id),outsider=await user();
      const ca=await connect(a),cb=await connect(b),cb2=await connect(b2),co=await connect(outsider);
      const message=(await send(a,id,'live message').expect(201)).body;
      for(const client of [ca,cb,cb2]){
        await waitFor(()=>received(client,'message.created').length===1,'message event delivered');
        assert.deepEqual(received(client,'message.created')[0].data.message,message);
        assert.equal(received(client,'message.created')[0].eventId,message.id);assert.equal(received(client,'message.created')[0].version,1);
        assert.equal(received(client,'conversation.updated')[0].data.conversationId,id);
      }
      assert.equal(co.events.length,0);
      assert.equal((await history(b,id)).body.items[0].id,message.id);
      await send(a,id,message.text,message.clientMessageId).expect(200);assert.equal(received(cb,'message.created').length,1);
      co.socket.emit('join',{conversationId:id});await waitFor(()=>!co.socket.connected,'unsupported subscriptions disconnected');
    });
    await t.test('read synchronization reaches only the reader devices',async()=>{
      const {a,b,id}=await pair(),ca=await connect(a),cb=await connect(b),cb2=await connect(await session(b.id));
      await send(a,id);await send(a,id);
      const result=(await read(b,id,2).expect(200)).body;
      for(const client of [cb,cb2]){
        await waitFor(()=>received(client,'conversation.read').length===1,'read update delivered');
        assert.deepEqual(received(client,'conversation.read')[0].data,{conversationId:id,...result});
      }
      assert.equal(received(ca,'conversation.read').length,0);
    });
    await t.test('offline recovery fetches missed messages; reconnect does not replay private packets',async()=>{
      const {a,b,id}=await pair();let cb=await connect(b);
      await send(a,id,'first');await waitFor(()=>received(cb,'message.created').length===1,'initial live message');
      cb.socket.disconnect();await send(a,id,'offline 2');await send(a,id,'offline 3');
      cb=await connect(b);assert.equal(received(cb,'message.created').length,0);
      assert.deepEqual((await history(b,id,'afterSequence=1')).body.items.map(m=>m.sequence),[2,3]);
      await send(a,id,'live 4');await waitFor(()=>received(cb,'message.created').length===1,'message after reconnect');
      assert.equal(received(cb,'message.created')[0].data.message.sequence,4);
    });
    await t.test('handshake rejects invalid auth and browser origin, accepts allowlisted origin and polling',async()=>{
      const a=await user();
      await assert.rejects(connect({access:'bad'}),e=>e.data?.code==='UNAUTHORIZED');
      await assert.rejects(connect(a,{auth:{}}),e=>e.data?.code==='UNAUTHORIZED');
      await assert.rejects(connect(a,{extraHeaders:{Origin:'https://untrusted.example'}}));
      const good=await connect(a,{extraHeaders:{Origin:'https://client.example'},transports:['polling']});assert.equal(good.socket.connected,true);
    });
    await t.test('logout, refresh rotation and expiry revoke socket access before another private event',async()=>{
      const {a,b,id}=await pair(),cb=await connect(b),b2=await session(b.id),otherDevice=await connect(b2);
      await call(b,'post','/auth/logout').expect(204);await send(a,id,'after logout');
      await waitFor(()=>!cb.socket.connected,'logged out connection closed');assert.equal(received(cb,'message.created').length,0);
      await waitFor(()=>received(otherDevice,'message.created').length===1,'other session remains authorized');
      const refreshed=(await api.post('/api/v1/auth/refresh').send({refreshToken:b2.refresh}).expect(200)).body;
      await app.get(RealtimeService).revalidate();await waitFor(()=>!otherDevice.socket.connected,'old access hash closed after rotation');
      const renewed=await connect({access:refreshed.accessToken});assert.equal(renewed.socket.connected,true);
      await source.query("UPDATE vibin.auth_sessions SET access_expires_at=clock_timestamp()-interval '1 second' WHERE id=$1",[b2.sessionId]);
      await app.get(RealtimeService).revalidate();await waitFor(()=>!renewed.socket.connected,'expired idle session closed');
      await assert.rejects(connect({access:refreshed.accessToken}));
    });
    await t.test('blocks keep previous history but prohibit sends, retries and queued private events both ways',async()=>{
      for(const reverse of [false,true]){
        const {a,b,id}=await pair(),cb=await connect(b),msg=(await send(a,id,'before block')).body;
        await waitFor(()=>received(cb,'message.created').length===1,'pre-block event');
        await source.query('INSERT INTO vibin.blocks(blocker_id,blocked_id) VALUES($1,$2)',reverse?[b.id,a.id]:[a.id,b.id]);
        assert.equal((await get(a,id)).body.sendingAllowed,false);assert.equal((await get(b,id)).body.sendingAllowed,false);
        assert.equal((await history(b,id)).body.items[0].id,msg.id);
        await error(send(a,id,'blocked'),403,'ACTION_NOT_ALLOWED');await send(b,id,'blocked').expect(403);await send(a,id,msg.text,msg.clientMessageId).expect(403);
        await app.get(RealtimeService).publish(id,'message.created',{message:msg});assert.equal(received(cb,'message.created').length,1);
        await read(b,id,1).expect(200);assert.equal((await get(b,id)).body.unreadCount,0);
      }
    });
    await t.test('failed transaction stores no message, advances no counter and emits no event',async()=>{
      const {a,b,id}=await pair(),cb=await connect(b);
      await source.query('ALTER TABLE vibin.conversations ADD CONSTRAINT test_fail CHECK(last_sequence=0)');
      try{await send(a,id,'rollback').expect(500);}finally{await source.query('ALTER TABLE vibin.conversations DROP CONSTRAINT test_fail');}
      assert.equal((await history(b,id)).body.items.length,0);assert.equal(cb.events.length,0);
      assert.equal((await send(a,id,'after rollback').expect(201)).body.sequence,1);
    });
    await t.test('send limits persist in PostgreSQL while history and read actions remain available',async()=>{
      const {a,b,id}=await pair(),key=randomUUID();await send(a,id,'limited',key).expect(201);
      for(let i=1;i<60;i++)await send(a,id,'limited',key).expect(200);
      const limited=await send(a,id,'limited',key).expect(429);assert.ok(Number(limited.headers['retry-after'])>0);
      await history(a,id).expect(200);await read(b,id,1).expect(200);
    });
    await t.test('API restart preserves messages, idempotency, unread counts and read cursor',async()=>{
      const {a,b,id}=await pair(),msg=(await send(a,id,'durable')).body;await read(b,id,1).expect(200);await send(a,id,'unread');
      const cb=await connect(b);await app.close();await boot();await waitFor(()=>!cb.socket.connected,'old process connection closed');
      const state=(await get(b,id).expect(200)).body;assert.equal(state.unreadCount,1);assert.equal(state.lastReadSequence,1);
      assert.deepEqual((await send(a,id,msg.text,msg.clientMessageId).expect(200)).body,msg);
      assert.deepEqual((await history(b,id,'afterSequence=1')).body.items.map(m=>m.sequence),[2]);
    });
  } finally {
    for(const socket of sockets)socket.disconnect();await app?.close();if(source?.isInitialized)await source.destroy();
    if(created)await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);await admin.end();
  }
});
