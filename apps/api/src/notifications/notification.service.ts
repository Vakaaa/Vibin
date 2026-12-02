import { BeforeApplicationShutdown, Inject, Injectable, Logger, OnModuleInit } from '@nestjs/common';
import { randomUUID } from 'node:crypto';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { RealtimeService } from '../chat/realtime.service';
import { DeviceService } from './device.service';
import { PushFailure, PushProvider } from './push.provider';

interface Job {
  id:string;event_id:string;recipient_id:string;actor_id:string;channel:'push'|'socket';kind:string;
  invitation_id:string|null;conversation_id:string|null;message_id:string|null;invitation_status:string|null;
  installation_id:string|null;device_generation:string|null;lease_id:string;attempts:number;expires_at:Date;created_at:Date;
  token_cipher:string;platform:'ios'|'android';ttl:number;
}
@Injectable()
export class NotificationService implements OnModuleInit,BeforeApplicationShutdown {
  private readonly logger=new Logger(NotificationService.name);
  private timer?:NodeJS.Timeout;
  private running?:Promise<void>;
  private stopping=false;
  constructor(private readonly db:DatabaseService,private readonly devices:DeviceService,private readonly provider:PushProvider,
    private readonly realtime:RealtimeService,@Inject(APP_CONFIG) private readonly config:AppConfig){}
  onModuleInit():void {
    if(this.config.notificationWorkerEnabled){this.timer=setInterval(()=>{void this.flush().catch(()=>this.logger.warn('Notification worker failed; lease recovery will retry'));},1000);this.timer.unref();}
  }
  async claim():Promise<Job|undefined>{
    const [row]=await (await this.db.connection()).query(`WITH candidate AS (
      SELECT id FROM vibin.notification_jobs WHERE expires_at>clock_timestamp() AND attempts<8 AND
        ((status='pending' AND next_attempt_at<=clock_timestamp()) OR (status='processing' AND lease_until<=clock_timestamp()))
      ORDER BY next_attempt_at,id FOR UPDATE SKIP LOCKED LIMIT 1
    ), claimed AS (UPDATE vibin.notification_jobs j SET status='processing',attempts=attempts+1,lease_id=$1,
      lease_until=clock_timestamp()+interval '30 seconds' FROM candidate c WHERE j.id=c.id RETURNING j.*) SELECT * FROM claimed`,[randomUUID()]);
    return row;
  }
  private async eligible(job:Job):Promise<Job|undefined>{
    const [row]=await (await this.db.connection()).query(`SELECT j.*,d.token_cipher,d.platform,
      floor(extract(epoch FROM j.expires_at-clock_timestamp()))::int AS ttl
      FROM vibin.notification_jobs j
      JOIN vibin.users recipient ON recipient.id=j.recipient_id AND recipient.deleted_at IS NULL
      JOIN vibin.users actor ON actor.id=j.actor_id AND actor.deleted_at IS NULL
      LEFT JOIN vibin.devices d ON d.installation_id=j.installation_id
      LEFT JOIN vibin.auth_sessions s ON s.id=d.session_id
      WHERE j.id=$1 AND j.lease_id=$2 AND j.status='processing' AND j.lease_until>clock_timestamp() AND j.expires_at>clock_timestamp()
      AND NOT EXISTS(SELECT 1 FROM vibin.blocks b WHERE (b.blocker_id=j.actor_id AND b.blocked_id=j.recipient_id) OR
        (b.blocker_id=j.recipient_id AND b.blocked_id=j.actor_id))
      AND (j.channel='socket' OR (d.user_id=j.recipient_id AND d.generation=j.device_generation AND s.user_id=d.user_id
        AND s.revoked_at IS NULL AND s.refresh_expires_at>clock_timestamp()))
      AND (j.invitation_id IS NULL OR EXISTS(SELECT 1 FROM vibin.invitations i WHERE i.id=j.invitation_id
        AND j.recipient_id IN (i.sender_id,i.recipient_id) AND j.actor_id IN (i.sender_id,i.recipient_id)
        AND i.status=j.invitation_status AND (i.status<>'pending' OR i.expires_at>clock_timestamp())))
      AND (j.message_id IS NULL OR EXISTS(SELECT 1 FROM vibin.messages m JOIN vibin.conversation_members cm ON cm.conversation_id=m.conversation_id
        WHERE m.id=j.message_id AND m.conversation_id=j.conversation_id AND m.sender_user_id=j.actor_id AND m.deleted_at IS NULL
          AND cm.user_id=j.recipient_id AND cm.last_read_sequence<m.sequence))`,[job.id,job.lease_id]);return row;
  }
  private async finish(job:Job,status:string,error:string|null=null,retrySeconds=0):Promise<boolean>{
    const rows=await (await this.db.connection()).query(`WITH changed AS (UPDATE vibin.notification_jobs SET status=$3,last_error=$4,
      lease_id=NULL,lease_until=NULL,next_attempt_at=clock_timestamp()+$5*interval '1 second'
      WHERE id=$1 AND lease_id=$2 AND status='processing' AND lease_until>clock_timestamp() RETURNING id) SELECT id FROM changed`,[job.id,job.lease_id,status,error,retrySeconds]);
    return rows.length>0;
  }
  async deliver(claimed:Job):Promise<void>{
    try{
      const job=await this.eligible(claimed);
      if(!job || job.ttl<1){await this.finish(claimed,'cancelled');return;}
      if(job.channel==='socket'){
        await this.realtime.publishInvitation(job.recipient_id,job.invitation_id!,job.invitation_status!,job.event_id,job.created_at.toISOString());
        await this.finish(job,'sent');return;
      }
      const data:Record<string,string>={notificationId:job.event_id,type:job.kind,expiresAt:job.expires_at.toISOString()};
      if(job.invitation_id)data.invitationId=job.invitation_id;
      if(job.conversation_id)data.conversationId=job.conversation_id;
      if(job.message_id)data.messageId=job.message_id;
      const result=await this.provider.send({token:this.devices.unseal(job.token_cipher),platform:job.platform,data,ttlSeconds:job.ttl});
      await this.finish(job,result.status);
    }catch(error){
      const failure=error instanceof PushFailure?error:new PushFailure('WORKER_FAILURE',true);
      const delay=Math.max(failure.retryAfterSeconds,Math.min(3600,60*2**(claimed.attempts-1))+Math.floor(Math.random()*30));
      const changed=await this.finish(claimed,failure.retryable&&claimed.attempts<8?'pending':'failed',failure.code,delay);
      if(changed && failure.invalidToken)await (await this.db.connection()).query('DELETE FROM vibin.devices WHERE installation_id=$1 AND generation=$2',[claimed.installation_id,claimed.device_generation]);
    }
  }
  async cleanup():Promise<void>{
    const source=await this.db.connection();
    await source.query(`WITH stale AS (SELECT id FROM vibin.notification_jobs WHERE status IN ('pending','processing')
      AND (status='pending' OR lease_until<=clock_timestamp()) AND (expires_at<=clock_timestamp() OR attempts>=8)
      LIMIT 500 FOR UPDATE SKIP LOCKED) UPDATE vibin.notification_jobs j SET
      status=CASE WHEN expires_at<=clock_timestamp() THEN 'expired' ELSE 'failed' END,lease_id=NULL,lease_until=NULL
      FROM stale WHERE j.id=stale.id`);
    await source.query(`DELETE FROM vibin.devices WHERE installation_id IN (SELECT d.installation_id FROM vibin.devices d
      JOIN vibin.auth_sessions s ON s.id=d.session_id WHERE s.revoked_at IS NOT NULL OR s.refresh_expires_at<=clock_timestamp() LIMIT 100)`);
    await source.query(`DELETE FROM vibin.notification_jobs WHERE id IN (SELECT id FROM vibin.notification_jobs
      WHERE expires_at<clock_timestamp()-interval '7 days' LIMIT 500)`);
  }
  async flush(limit=20):Promise<void>{
    if(this.running)return this.running;
    this.running=(async()=>{await this.cleanup();for(let i=0;i<limit && !this.stopping;i++){const job=await this.claim();if(!job)break;await this.deliver(job);}})()
      .finally(()=>{this.running=undefined;});return this.running;
  }
  async beforeApplicationShutdown():Promise<void>{this.stopping=true;if(this.timer)clearInterval(this.timer);await this.running?.catch(()=>undefined);}
}
