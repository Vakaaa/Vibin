import { Inject, Injectable, OnModuleInit } from '@nestjs/common';
import { createPrivateKey, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { APP_CONFIG, AppConfig } from '../config/environment';

export type PushResult={status:'sent'|'simulated'|'cancelled'};
export class PushFailure extends Error {
  constructor(readonly code:string,readonly retryable:boolean,readonly invalidToken=false,readonly retryAfterSeconds=0){super(code);}
}
interface Credentials {project_id:string;client_email:string;private_key:string;}
export interface PushEnvelope {token:string;platform:'ios'|'android';data:Record<string,string>;ttlSeconds:number;}

// Kept separate so the exact HTTP contract can be tested without credentials or external network.
export function fcmMessage(input:PushEnvelope):object {
  const body=input.data.type==='invitation_received'?'Новое приглашение':input.data.type==='invitation_accepted'?'Приглашение принято':'Новое сообщение';
  return {message:{token:input.token,data:input.data,notification:{title:'Vibin',body},
    android:{priority:'high',ttl:`${input.ttlSeconds}s`,notification:{tag:input.data.notificationId}},
    apns:{headers:{'apns-expiration':String(Math.floor(Date.parse(input.data.expiresAt!)/1000)),'apns-priority':'10','apns-push-type':'alert','apns-collapse-id':input.data.notificationId}}}};
}
export function fcmFailure(status:number,body:unknown,retryAfter:string|null):PushFailure {
  const details=(body as {error?:{details?:Array<{'@type'?:string;errorCode?:string}>}})?.error?.details;
  const code=Array.isArray(details)?details.find(d=>d['@type']==='type.googleapis.com/google.firebase.fcm.v1.FcmError')?.errorCode:undefined;
  if(code==='UNREGISTERED')return new PushFailure('TOKEN_UNREGISTERED',false,true);
  // INVALID_ARGUMENT can describe a payload error: never delete a token solely on HTTP 400.
  const wait=retryAfter?( /^\d+$/.test(retryAfter)?Number(retryAfter):Math.ceil((Date.parse(retryAfter)-Date.now())/1000)):0;
  const retry=Number.isFinite(wait)?Math.max(0,Math.min(wait,86400)):0;
  if(status===429 || status>=500)return new PushFailure(status===429?'PROVIDER_QUOTA':'PROVIDER_UNAVAILABLE',true,false,retry);
  if(status===401 || status===403)return new PushFailure('PROVIDER_AUTH',true,false,Math.max(60,retry));
  return new PushFailure('PROVIDER_REJECTED',false);
}

@Injectable()
export class PushProvider implements OnModuleInit {
  private credentials?:Credentials;
  private access?:{value:string;expires:number};
  private acquiring?:Promise<string>;
  constructor(@Inject(APP_CONFIG) private readonly config:AppConfig){}
  async onModuleInit():Promise<void>{
    if(this.config.pushProvider!=='fcm')return;
    try{
      const c=JSON.parse(await readFile(this.config.fcmServiceAccountFile!,'utf8'));
      if(c.type!=='service_account' || typeof c.project_id!=='string' || !/^[a-z][a-z0-9-]{4,61}[a-z0-9]$/.test(c.project_id) ||
        typeof c.client_email!=='string' || !/^[^\s@]+@[^\s@]+\.gserviceaccount\.com$/.test(c.client_email) || typeof c.private_key!=='string')throw new Error();
      if(createPrivateKey(c.private_key).asymmetricKeyType!=='rsa')throw new Error();
      this.credentials={project_id:c.project_id,client_email:c.client_email,private_key:c.private_key};
    }catch{throw new Error('FCM service-account file is missing or invalid');}
  }
  private async authorization():Promise<string>{
    if(this.access && this.access.expires>Date.now()+60000)return this.access.value;
    if(this.acquiring)return this.acquiring;
    this.acquiring=(async()=>{
      if(!this.credentials)throw new PushFailure('PROVIDER_CONFIG',false);
      const now=Math.floor(Date.now()/1000),encode=(v:object)=>Buffer.from(JSON.stringify(v)).toString('base64url');
      const unsigned=encode({alg:'RS256',typ:'JWT'})+'.'+encode({iss:this.credentials.client_email,
        scope:'https://www.googleapis.com/auth/firebase.messaging',aud:'https://oauth2.googleapis.com/token',iat:now,exp:now+3600});
      const assertion=unsigned+'.'+sign('RSA-SHA256',Buffer.from(unsigned),this.credentials.private_key).toString('base64url');
      const response=await fetch('https://oauth2.googleapis.com/token',{method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),
        headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion})});
      if(!response.ok)throw new PushFailure('PROVIDER_AUTH',true,false,60);
      const data=await response.json() as {access_token?:unknown;expires_in?:unknown};
      if(typeof data.access_token!=='string' || typeof data.expires_in!=='number' || !Number.isFinite(data.expires_in) || data.expires_in<=60)throw new PushFailure('PROVIDER_RESPONSE',true);
      this.access={value:data.access_token,expires:Date.now()+Math.min(data.expires_in,3600)*1000};return this.access.value;
    })().finally(()=>{this.acquiring=undefined;});return this.acquiring;
  }
  async send(input:PushEnvelope):Promise<PushResult>{
    if(this.config.pushProvider==='disabled')return {status:'cancelled'};
    if(this.config.pushProvider==='local')return {status:'simulated'};
    try {
      const access=await this.authorization();
      // Recompute TTL after OAuth; never extend the original job deadline.
      const ttl=Math.min(input.ttlSeconds,Math.floor((Date.parse(input.data.expiresAt!)-Date.now())/1000));
      if(ttl<=0)return {status:'cancelled'};
      const response=await fetch(`https://fcm.googleapis.com/v1/projects/${this.credentials!.project_id}/messages:send`,{
        method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),headers:{Authorization:`Bearer ${access}`,'Content-Type':'application/json'},
        body:JSON.stringify(fcmMessage({...input,ttlSeconds:ttl}))});
      const body:unknown=await response.json().catch(()=>null);
      if(!response.ok){if(response.status===401)this.access=undefined;throw fcmFailure(response.status,body,response.headers.get('retry-after'));}
      if(typeof (body as {name?:unknown})?.name!=='string')throw new PushFailure('PROVIDER_RESPONSE',true);
      return {status:'sent'};
    }catch(error){if(error instanceof PushFailure)throw error;throw new PushFailure('PROVIDER_NETWORK',true);}
  }
}
