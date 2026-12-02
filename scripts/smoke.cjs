const assert = require('node:assert/strict');
const { randomUUID, randomBytes } = require('node:crypto');
const { Client } = require('pg');
const {io}=require('socket.io-client');
const {docker}=require('./lib/backup.cjs');
require('dotenv').config({ quiet: true });
const base = 'http://127.0.0.1:3000', mailbox = 'http://127.0.0.1:8025';
const accounts = [0,1].map(() => ({ email: `handoff-smoke-${randomUUID()}@example.test`, password: randomBytes(24).toString('base64url') }));
const mailIds = [];
const sockets=[];
async function connect(user){const socket=io(base+'/realtime',{auth:{accessToken:user.access},transports:['websocket'],reconnection:false,forceNew:true,timeout:5000});sockets.push(socket);const events=[];socket.on('message.created',e=>events.push(e));await new Promise((resolve,reject)=>{socket.once('connect',resolve);socket.once('connect_error',reject);});return {socket,events};}
async function call(user,path,method,body,status,headers={}) {
  const response = await fetch(base+'/api/v1'+path,{method,signal:AbortSignal.timeout(10000),headers:{'Content-Type':'application/json',...(user.access?{Authorization:`Bearer ${user.access}`} : {}),...headers},body:body===undefined?undefined:JSON.stringify(body)});
  const result = response.status===204?null:await response.json();
  assert.equal(response.status,status,`${method} ${path}: ${result?.error?.code ?? ''}`);
  return result;
}
async function main() {
  const url=new URL(process.env.DATABASE_URL??'');
  assert.ok(['127.0.0.1','localhost'].includes(url.hostname)&&url.port==='55432'&&url.pathname==='/vibin','Smoke requires the managed local Compose database');
  await docker(['compose','exec','-T','api','node','-e',"if(process.env.PUSH_PROVIDER!=='local'||process.env.NODE_ENV!=='development')process.exit(1)"]);
  const db = new Client({connectionString:url.toString(),connectionTimeoutMillis:5000}); await db.connect();
  try {
    assert.equal((await fetch(base+'/health/ready')).status,200);
    for(const user of accounts) {
      await call(user,'/auth/register','POST',{email:user.email,password:user.password},202);
      let message;
      for(let i=0;i<20;i++) {
        const messages=await(await fetch(mailbox+'/api/v1/search?query='+encodeURIComponent('to:'+user.email))).json();
        message=messages.messages[0]; if(message) break;
        await new Promise(resolve=>setTimeout(resolve,1000));
      }
      assert.ok(message); mailIds.push(message.ID);
      const full=await(await fetch(mailbox+'/api/v1/message/'+message.ID)).json();
      await call(user,'/auth/email/verify','POST',{email:user.email,password:user.password,code:full.Text.match(/\b\d{8}\b/)[0]},204);
      user.access=(await call(user,'/auth/login','POST',{email:user.email,password:user.password},200)).accessToken;
      user.id=(await call(user,'/me','PATCH',{displayName:'Handoff smoke'},200)).id;
      await call(user,'/me/interests','PUT',{interestIds:['10000000-0000-4000-8000-000000000001']},200);
      user.availability=await call(user,'/me/availability','POST',{radiusMeters:100},201,{'Idempotency-Key':randomUUID()});
      const {rows:[clock]}=await db.query('SELECT now() AS time');
      await call(user,'/me/location','PUT',{availabilityId:user.availability.id,latitude:41.2995,longitude:69.2401,accuracyMeters:10,capturedAt:clock.time.toISOString()},200);
    }
    const [a,b]=accounts;
    for(const user of accounts){user.installationId=randomUUID();await call(user,'/me/devices/'+user.installationId,'PUT',{platform:'android',pushToken:'local-smoke-token-'+randomUUID()},200);}
    async function delivered(kind,recipient){
      const end=Date.now()+10000;
      while(Date.now()<end){const {rows}=await db.query("SELECT status FROM vibin.notification_jobs WHERE kind=$1 AND recipient_id=$2 AND channel='push'",[kind,recipient.id]);
        if(rows.some(row=>row.status==='simulated'))return;await new Promise(r=>setTimeout(r,100));}
      throw new Error('Local notification was not processed: '+kind);
    }
    const liveInvitations=[],invitationClient=await connect(b);
    invitationClient.socket.on('invitation.created',e=>liveInvitations.push(e));
    const page=await call(a,'/discovery','GET',undefined,200);
    const match=page.items.find(item=>item.userId===b.id); assert.ok(match);
    assert.equal(match.commonInterestCount,1);
    assert.doesNotMatch(JSON.stringify(page),/latitude|longitude|distance|azimuth/);
    await call(a,'/discovery/users/'+b.id,'GET',undefined,200);
    const key=randomUUID();
    const invitation=await call(a,'/invitations','POST',{recipientUserId:b.id},201,{'Idempotency-Key':key});
    await delivered('invitation_received',b);
    const eventDeadline=Date.now()+3000;while(!liveInvitations.length&&Date.now()<eventDeadline)await new Promise(r=>setTimeout(r,20));
    assert.equal(liveInvitations[0]?.data.invitationId,invitation.id);
    assert.equal((await call(a,'/invitations','POST',{recipientUserId:b.id},201,{'Idempotency-Key':key})).id,invitation.id);
    assert.ok((await call(b,'/invitations?direction=incoming&status=pending','GET',undefined,200)).items.some(i=>i.id===invitation.id));
    assert.equal((await call(b,'/discovery/users/'+a.id,'GET',undefined,200)).invitationState,'incoming_pending');
    const accepted=await call(b,`/invitations/${invitation.id}/accept`,'POST',undefined,200);
    assert.equal(accepted.invitation.status,'accepted');
    await delivered('invitation_accepted',a);
    const connected=await call(a,'/discovery/users/'+b.id,'GET',undefined,200);
    assert.equal(connected.invitationState,'connected');assert.equal(connected.conversationId,accepted.conversationId);
    const client=await connect(b),chatPath=`/conversations/${accepted.conversationId}`;
    const message=await call(a,chatPath+'/messages','POST',{clientMessageId:randomUUID(),text:'Проверка чата'},201);
    await delivered('message_received',b);
    const deadline=Date.now()+3000;while(!client.events.length&&Date.now()<deadline)await new Promise(r=>setTimeout(r,20));
    assert.equal(client.events[0]?.data.message.id,message.id);
    assert.equal((await call(a,chatPath+'/messages','POST',{clientMessageId:message.clientMessageId,text:message.text},200)).id,message.id);
    assert.equal((await call(b,'/conversations','GET',undefined,200)).totalUnreadCount,1);
    assert.equal((await call(b,chatPath+'/read','PUT',{lastReadSequence:message.sequence},200)).unreadCount,0);
    client.socket.disconnect();
    const offline=await call(a,chatPath+'/messages','POST',{clientMessageId:randomUUID(),text:'После отключения'},201);
    await connect(b);
    const recovered=await call(b,chatPath+`/messages?afterSequence=${message.sequence}`,'GET',undefined,200);
    assert.deepEqual(recovered.items.map(m=>m.id),[offline.id]);
    const {rows:members}=await db.query('SELECT user_id FROM vibin.conversation_members WHERE conversation_id=$1 ORDER BY user_id',[accepted.conversationId]);
    assert.deepEqual(members.map(m=>m.user_id),[a.id,b.id].sort());
    await call(b,'/me/availability','DELETE',undefined,204);
    assert.equal((await call(b,`/invitations/${invitation.id}/accept`,'POST',undefined,200)).conversationId,accepted.conversationId);
    await call(a,'/discovery/users/'+b.id,'GET',undefined,404);
    const after=await call(a,'/discovery','GET',undefined,200);
    assert.ok(after.items.every(item=>item.userId!==b.id));
    await call(a,'/me/availability','DELETE',undefined,204);
    await call(b,'/reports','POST',{reportedUserId:a.id,reason:'spam',messageId:message.id,details:'Container smoke report'},201,{'Idempotency-Key':randomUUID()});
    await call(b,chatPath+'/meeting-feedback','PUT',{metInPerson:true},200);
    assert.equal((await call(a,chatPath+'/meeting-feedback','GET',undefined,200)).metInPerson,null);
    await call(b,'/me/blocks/'+a.id,'PUT',{},204);
    assert.equal((await call(b,'/me/blocks','GET',undefined,200)).items[0].userId,a.id);
    await call(a,chatPath+'/messages','POST',{clientMessageId:randomUUID(),text:'Blocked message'},403);
    assert.equal((await call(a,chatPath,'GET',undefined,200)).sendingAllowed,false);
    await call(b,'/me/blocks/'+a.id,'DELETE',undefined,204);
    await call(a,'/me','DELETE',{password:a.password},204);
    await call(a,'/me','GET',undefined,401);
    const tombstone=await call(b,chatPath,'GET',undefined,200);
    assert.equal(tombstone.otherUser.isDeleted,true);assert.equal(tombstone.sendingAllowed,false);
    const erased=await call(b,chatPath+'/messages','GET',undefined,200);
    assert.ok(erased.items.length>0&&erased.items.every(m=>m.text===null&&m.isDeleted));
    assert.equal((await call(b,chatPath+'/meeting-feedback','GET',undefined,200)).metInPerson,true);
    const schema=await(await fetch(base+'/openapi.json')).json(); assert.equal(schema.info.version,require('../package.json').version);
    const operations=Object.values(schema.paths).reduce((n,p)=>n+['get','post','put','patch','delete'].filter(m=>p[m]).length,0);
    const {rows:[stored]}=await db.query('SELECT count(*)::int AS n FROM vibin.user_locations WHERE user_id=ANY($1::uuid[])',[accounts.map(u=>u.id)]);
    assert.equal(stored.n,0);
    assert.equal(operations,44);
    console.log(JSON.stringify({queueWorker:'simulated deliveries verified',invitationSocket:'passed',realFcm:'not configured',safetyAndErasure:'passed',containerSmoke:'passed',liveSocketMessage:'passed',idempotencyAndUnread:'passed',offlineRecovery:'passed',apiVersion:schema.info.version,operations}));
  } finally {
    for(const socket of sockets)socket.disconnect();
    await db.query('DELETE FROM vibin.users WHERE email=ANY($1::text[]) OR id=ANY($2::uuid[])',[accounts.map(u=>u.email),accounts.map(u=>u.id).filter(Boolean)]);
    await db.end();
    if(mailIds.length) await fetch(mailbox+'/api/v1/messages',{method:'DELETE',headers:{'Content-Type':'application/json'},body:JSON.stringify({IDs:mailIds})});
  }
}
void main().catch(error=>{console.error(error.message);process.exitCode=1;});
