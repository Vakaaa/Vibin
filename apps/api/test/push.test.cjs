const {test}=require('node:test');
const assert=require('node:assert/strict');
const {generateKeyPairSync,verify}=require('node:crypto');
const {mkdtemp,writeFile,rm}=require('node:fs/promises');
const {tmpdir}=require('node:os');
const {join}=require('node:path');
const {parseEnvironment}=require('../../../dist/config/environment');
const {PushProvider,fcmMessage,fcmFailure}=require('../../../dist/notifications/push.provider');
const base={NODE_ENV:'test',DATABASE_URL:'postgres://test:test@localhost/vibin_test'};
test('push configuration is explicit and simulation cannot run in production',()=>{
  assert.equal(parseEnvironment(base).pushProvider,'local');assert.equal(parseEnvironment(base).notificationWorkerEnabled,false);
  for(const extra of [{PUSH_PROVIDER:'unknown'},{PUSH_PROVIDER:'fcm'},{NOTIFICATION_WORKER_ENABLED:'yes'},
    {NODE_ENV:'production',AUTH_SECRET:'a'.repeat(40),PUSH_PROVIDER:'local'}])assert.throws(()=>parseEnvironment({...base,...extra}));
});
test('FCM payload is generic, string data, bounded TTL and stable notification ID',()=>{
  const input={token:'test-token',platform:'ios',ttlSeconds:600,data:{notificationId:'id',type:'message_received',conversationId:'conversation',messageId:'message',expiresAt:'2026-12-02T00:00:00Z'}};
  const {message}=fcmMessage(input);assert.equal(message.notification.body,'Новое сообщение');assert.equal(message.android.ttl,'600s');
  assert.equal(message.android.notification.tag,'id');assert.equal(message.apns.headers['apns-collapse-id'],'id');assert.equal(message.apns.headers['apns-push-type'],'alert');
  assert.equal(message.apns.headers['apns-expiration'],String(Date.parse(input.data.expiresAt)/1000));
  Object.values(message.data).forEach(v=>assert.equal(typeof v,'string'));
});
test('FCM failures honor Retry-After and only retire confirmed unregistered tokens',()=>{
  assert.equal(fcmFailure(429,{},'120').retryAfterSeconds,120);assert.equal(fcmFailure(503,{},null).retryable,true);
  assert.equal(fcmFailure(401,{},null).code,'PROVIDER_AUTH');assert.equal(fcmFailure(400,{},null).invalidToken,false);
  assert.equal(fcmFailure(400,{error:{details:[{'@type':'type.googleapis.com/google.firebase.fcm.v1.FcmError',errorCode:'INVALID_ARGUMENT'}]}},null).invalidToken,false);
  const invalid=fcmFailure(404,{error:{details:[{'@type':'type.googleapis.com/google.firebase.fcm.v1.FcmError',errorCode:'UNREGISTERED'}]}},null);
  assert.equal(invalid.invalidToken,true);assert.equal(invalid.retryable,false);
});
test('real FCM HTTP adapter signs OAuth assertions, caches access and sanitizes provider failures',async()=>{
  const directory=await mkdtemp(join(tmpdir(),'vibin-fcm-test-')),file=join(directory,'account.json'),original=global.fetch;
  const keys=generateKeyPairSync('rsa',{modulusLength:2048});
  try{
    await writeFile(file,JSON.stringify({type:'service_account',project_id:'vibin-test-project',client_email:'test@vibin-test-project.iam.gserviceaccount.com',private_key:keys.privateKey.export({type:'pkcs8',format:'pem'})}));
    const provider=new PushProvider(parseEnvironment({...base,PUSH_PROVIDER:'fcm',FCM_SERVICE_ACCOUNT_FILE:file}));await provider.onModuleInit();
    let authCalls=0,sends=0;
    global.fetch=async(url,options)=>{
      assert.equal(options.redirect,'error');assert.ok(options.signal);
      if(url==='https://oauth2.googleapis.com/token'){
        authCalls++;const jwt=options.body.get('assertion'),[header,payload,signature]=jwt.split('.');
        assert.ok(verify('RSA-SHA256',Buffer.from(header+'.'+payload),keys.publicKey,Buffer.from(signature,'base64url')));
        const claims=JSON.parse(Buffer.from(payload,'base64url'));assert.equal(claims.scope,'https://www.googleapis.com/auth/firebase.messaging');assert.equal(claims.exp-claims.iat,3600);
        return new Response(JSON.stringify({access_token:'test-oauth-token',expires_in:3600}),{status:200});
      }
      assert.equal(url,'https://fcm.googleapis.com/v1/projects/vibin-test-project/messages:send');assert.equal(options.headers.Authorization,'Bearer test-oauth-token');sends++;
      assert.equal(JSON.parse(options.body).message.data.notificationId,'stable-id');
      return new Response(JSON.stringify({name:'projects/vibin-test-project/messages/test'}),{status:200});
    };
    const input={token:'secret-device-token',platform:'android',ttlSeconds:600,data:{notificationId:'stable-id',type:'invitation_received',invitationId:'id',expiresAt:new Date(Date.now()+600000).toISOString()}};
    assert.deepEqual(await provider.send(input),{status:'sent'});await provider.send(input);assert.equal(authCalls,1);assert.equal(sends,2);
    global.fetch=async()=>new Response(JSON.stringify({error:{message:'secret-provider-details'}}),{status:503,headers:{'Retry-After':'180'}});
    await assert.rejects(provider.send(input),e=>e.code==='PROVIDER_UNAVAILABLE'&&e.retryAfterSeconds===180&&!e.message.includes('secret'));
    global.fetch=async()=>{throw new Error('secret socket data');};await assert.rejects(provider.send(input),e=>e.code==='PROVIDER_NETWORK'&&!e.message.includes('secret'));
    assert.deepEqual(await provider.send({...input,data:{...input.data,expiresAt:new Date(Date.now()-1000).toISOString()}}),{status:'cancelled'});
  }finally{global.fetch=original;await rm(directory,{recursive:true,force:true});}
});
