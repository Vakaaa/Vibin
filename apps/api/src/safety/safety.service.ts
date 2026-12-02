import { Inject, Injectable, Logger, OnApplicationShutdown, OnModuleInit } from '@nestjs/common';
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto';
import { EntityManager } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { lockActiveUser } from '../common/active-user';
import { digest, verifyPassword } from '../accounts/crypto';
import { ProfilesService } from '../profiles/profiles.service';
import { AvatarService } from '../profiles/avatar.service';
import { DiscoveryService } from '../discovery/discovery.service';
import { RealtimeService } from '../chat/realtime.service';
import { BlockPageDto, FeedbackDto, ReportInputDto, ReportReceiptDto, SafetyPageQueryDto } from './safety.dto';

@Injectable()
export class SafetyService implements OnModuleInit,OnApplicationShutdown {
  private readonly logger=new Logger(SafetyService.name);
  private timer?:NodeJS.Timeout;
  private cleaning?:Promise<void>;
  constructor(private readonly db:DatabaseService,private readonly profiles:ProfilesService,private readonly avatars:AvatarService,
    private readonly discovery:DiscoveryService,private readonly realtime:RealtimeService,@Inject(APP_CONFIG) private readonly config:AppConfig) {}

  private async pair(tx:EntityManager,actor:string,target:string,requireTarget=true):Promise<void> {
    const rows=await tx.query('SELECT id,deleted_at FROM vibin.users WHERE id=ANY($1::uuid[]) ORDER BY id FOR UPDATE',[[actor,target]]);
    if(!rows.some((r:{id:string;deleted_at:Date|null})=>r.id===actor && !r.deleted_at)) throw apiError(401,'UNAUTHORIZED','Account is unavailable');
    if(requireTarget && !rows.some((r:{id:string;deleted_at:Date|null})=>r.id===target && !r.deleted_at)) throw apiError(404,'RESOURCE_NOT_FOUND','User is unavailable');
  }
  async block(actor:string,target:string,enabled:boolean):Promise<void> {
    if(actor===target) throw apiError(400,'VALIDATION_ERROR','Cannot block yourself');
    const conversations=await (await this.db.connection()).transaction(async tx=>{
      await this.pair(tx,actor,target,enabled);
      if(enabled) {
        await tx.query('INSERT INTO vibin.blocks(blocker_id,blocked_id) VALUES($1,$2) ON CONFLICT DO NOTHING',[actor,target]);
        await tx.query(`UPDATE vibin.notification_jobs SET status='cancelled',lease_id=NULL,lease_until=NULL
          WHERE status IN ('pending','processing') AND ((actor_id=$1 AND recipient_id=$2) OR (actor_id=$2 AND recipient_id=$1))`,[actor,target]);
        await tx.query(`UPDATE vibin.invitations SET status=CASE WHEN expires_at<=clock_timestamp() THEN 'expired' ELSE 'cancelled' END,
          responded_at=CASE WHEN expires_at<=clock_timestamp() THEN expires_at ELSE clock_timestamp() END,
          retry_after=GREATEST(retry_after,clock_timestamp()+interval '5 minutes')
          WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid) AND status='pending'`,[actor,target]);
      } else await tx.query('DELETE FROM vibin.blocks WHERE blocker_id=$1 AND blocked_id=$2',[actor,target]);
      return tx.query('SELECT id FROM vibin.conversations WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)',[actor,target]);
    });
    for(const conversation of conversations) await this.realtime.publish(conversation.id,'conversation.updated',{conversationId:conversation.id});
  }
  private sign(value:string):Buffer{return createHmac('sha256',this.config.authSecret).update(`blocks-cursor:${value}`).digest();}
  async blocks(userId:string,query:SafetyPageQueryDto):Promise<BlockPageDto> {
    const tx=(await this.db.connection()).manager;
    const [clock]=await tx.query('SELECT clock_timestamp() AS time');
    let after:string|null=null;
    if(query.cursor!==undefined) {
      try {
        const [payload,signature,...rest]=query.cursor.split('.');
        if(!payload || !signature || rest.length || !/^[A-Za-z0-9_-]+$/.test(payload) || !/^[A-Za-z0-9_-]+$/.test(signature)) throw new Error();
        const expected=this.sign(payload),actual=Buffer.from(signature,'base64url');
        if(actual.length!==expected.length || !timingSafeEqual(actual,expected)) throw new Error();
        const value=JSON.parse(Buffer.from(payload,'base64url').toString());
        if(value.user!==userId || value.v!==1 || !Number.isFinite(value.expires) || value.expires<=clock.time.getTime() || !/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(value.after)) throw new Error();
        after=value.after;
      } catch {throw apiError(400,'INVALID_CURSOR','Restart your block list');}
    }
    const rows=await tx.query(`SELECT b.blocked_id,p.display_name,p.avatar_key,b.created_at FROM vibin.blocks b
      JOIN vibin.profiles p ON p.user_id=b.blocked_id JOIN vibin.users u ON u.id=b.blocked_id AND u.deleted_at IS NULL
      WHERE b.blocker_id=$1 AND ($2::uuid IS NULL OR b.blocked_id>$2) ORDER BY b.blocked_id LIMIT $3`,[userId,after,query.limit+1]);
    const more=rows.length>query.limit;if(more)rows.pop();
    let nextCursor:string|null=null;
    if(more){const payload=Buffer.from(JSON.stringify({v:1,user:userId,after:rows.at(-1).blocked_id,expires:clock.time.getTime()+86400000})).toString('base64url');nextCursor=`${payload}.${this.sign(payload).toString('base64url')}`;}
    return {items:rows.map((r:{blocked_id:string;display_name:string;avatar_key:string|null;created_at:Date})=>({userId:r.blocked_id,displayName:r.display_name,avatarUrl:r.avatar_key?this.profiles.avatarUrl(r.avatar_key):null,createdAt:r.created_at.toISOString()})),nextCursor};
  }
  async report(userId:string,dto:ReportInputDto,key:string):Promise<ReportReceiptDto> {
    const target=dto.reportedUserId.toLowerCase();
    if(target===userId)throw apiError(400,'VALIDATION_ERROR','Cannot report yourself');
    return (await this.db.connection()).transaction(async tx=>{
      await this.pair(tx,userId,target);
      const hash=digest(JSON.stringify([target,dto.reason,dto.details??'',dto.messageId?.toLowerCase()??null]));
      const [previous]=await tx.query('SELECT * FROM vibin.report_requests WHERE user_id=$1 AND key=$2 AND expires_at>clock_timestamp()',[userId,key]);
      if(previous){if(previous.request_hash!==hash)throw apiError(409,'IDEMPOTENCY_CONFLICT','Key was used with different report data');return previous.response;}
      if(dto.messageId){
        const [message]=await tx.query(`SELECT 1 FROM vibin.messages m JOIN vibin.conversation_members cm ON cm.conversation_id=m.conversation_id
          WHERE m.id=$1 AND m.sender_user_id=$2 AND cm.user_id=$3 AND m.deleted_at IS NULL`,[dto.messageId,target,userId]);
        if(!message)throw apiError(404,'RESOURCE_NOT_FOUND','Message is unavailable');
      } else {
        const [known]=await tx.query(`SELECT 1 WHERE
          EXISTS(SELECT 1 FROM vibin.conversations WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)) OR
          EXISTS(SELECT 1 FROM vibin.invitations WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)) OR
          EXISTS(SELECT 1 FROM vibin.blocks WHERE blocker_id=$1 AND blocked_id=$2)`,[userId,target]);
        if(!known && !await this.discovery.availableMatch(tx,userId,target))throw apiError(404,'RESOURCE_NOT_FOUND','User is unavailable');
      }
      const [row]=await tx.query(`INSERT INTO vibin.reports(id,reporter_id,reported_user_id,reason,details,message_id)
        VALUES($1,$2,$3,$4,$5,$6) RETURNING id,created_at`,[randomUUID(),userId,target,dto.reason,dto.details??null,dto.messageId??null]);
      const result:ReportReceiptDto={id:row.id,status:'received',createdAt:row.created_at.toISOString()};
      await tx.query(`INSERT INTO vibin.report_requests(user_id,key,request_hash,response) VALUES($1,$2,$3,$4)
        ON CONFLICT(user_id,key) DO UPDATE SET request_hash=$3,response=$4,expires_at=clock_timestamp()+interval '24 hours'`,[userId,key,hash,JSON.stringify(result)]);
      return result;
    });
  }
  private async conversation(tx:EntityManager,userId:string,id:string):Promise<void> {
    const [row]=await tx.query('SELECT 1 FROM vibin.conversation_members WHERE conversation_id=$1 AND user_id=$2',[id,userId]);
    if(!row)throw apiError(404,'RESOURCE_NOT_FOUND','Conversation is unavailable');
  }
  async feedback(userId:string,id:string,value?:boolean):Promise<FeedbackDto> {
    return (await this.db.connection()).transaction(async tx=>{
      await lockActiveUser(tx,userId);await this.conversation(tx,userId,id);
      if(value!==undefined)await tx.query(`INSERT INTO vibin.meeting_feedback(conversation_id,user_id,met_in_person) VALUES($1,$2,$3)
        ON CONFLICT(conversation_id,user_id) DO UPDATE SET met_in_person=$3,updated_at=CASE WHEN vibin.meeting_feedback.met_in_person=$3
          THEN vibin.meeting_feedback.updated_at ELSE clock_timestamp() END`,[id,userId,value]);
      const [row]=await tx.query('SELECT * FROM vibin.meeting_feedback WHERE conversation_id=$1 AND user_id=$2',[id,userId]);
      return {metInPerson:row?.met_in_person??null,updatedAt:row?.updated_at.toISOString()??null};
    });
  }
  async deleteAccount(userId:string,password:string):Promise<void> {
    const conversations=await (await this.db.connection()).transaction(async tx=>{
      await lockActiveUser(tx,userId);
      const [user]=await tx.query('SELECT password_hash FROM vibin.users WHERE id=$1',[userId]);
      if(!await verifyPassword(password,user.password_hash))throw apiError(401,'INVALID_CREDENTIALS','Password is incorrect');
      const [profile]=await tx.query('SELECT avatar_key FROM vibin.profiles WHERE user_id=$1 FOR UPDATE',[userId]);
      if(profile?.avatar_key)await tx.query('INSERT INTO vibin.file_deletions(key) VALUES($1) ON CONFLICT DO NOTHING',[profile.avatar_key]);
      // Retain only relational tombstones needed by the other participant's
      // sequence/history. This is not a promise to erase third-party copies.
      await tx.query('UPDATE vibin.messages SET text=NULL,deleted_at=clock_timestamp() WHERE sender_user_id=$1 AND deleted_at IS NULL',[userId]);
      await tx.query('UPDATE vibin.profiles SET display_name=$2,bio=$3,avatar_key=NULL,updated_at=clock_timestamp() WHERE user_id=$1',[userId,'Удалённый аккаунт','']);
      await tx.query('DELETE FROM vibin.invitation_requests WHERE user_id=$1 OR response->\'sender\'->>\'userId\'=$1::text OR response->\'recipient\'->>\'userId\'=$1::text',[userId]);
      await tx.query('DELETE FROM vibin.invitations WHERE sender_id=$1 OR recipient_id=$1',[userId]);
      await tx.query('DELETE FROM vibin.notification_jobs WHERE actor_id=$1 OR recipient_id=$1',[userId]);
      await tx.query('DELETE FROM vibin.reports WHERE reporter_id=$1',[userId]);
      await tx.query('UPDATE vibin.reports SET details=NULL WHERE reported_user_id=$1',[userId]);
      for(const table of ['auth_sessions','email_challenges','mail_jobs','user_interests','availability_sessions','availability_requests','report_requests','meeting_feedback']) {
        await tx.query(`DELETE FROM vibin.${table} WHERE user_id=$1`,[userId]);
      }
      await tx.query('DELETE FROM vibin.blocks WHERE blocker_id=$1 OR blocked_id=$1',[userId]);
      await tx.query('UPDATE vibin.users SET email=NULL,password_hash=NULL,email_verified_at=NULL,deleted_at=clock_timestamp() WHERE id=$1',[userId]);
      const rows=await tx.query('SELECT id FROM vibin.conversations WHERE user_a=$1 OR user_b=$1',[userId]);
      await tx.query("UPDATE vibin.conversations SET activity_order=nextval('vibin.chat_activity_seq') WHERE user_a=$1 OR user_b=$1",[userId]);
      return rows;
    });
    this.realtime.disconnectUser(userId);
    for(const conversation of conversations)await this.realtime.publish(conversation.id,'conversation.updated',{conversationId:conversation.id});
    await this.cleanup().catch(()=>this.logger.warn('Account erased; queued file cleanup will retry'));
  }
  onModuleInit():void {if(this.config.nodeEnv!=='test'){this.timer=setInterval(()=>{void this.cleanup().catch(()=>this.logger.warn('Safety cleanup failed; retrying next sweep'));},60000);this.timer.unref();}}
  async cleanup():Promise<void>{
    if(this.cleaning)return this.cleaning;
    this.cleaning=(async()=>{
      const source=await this.db.connection();
      for(const table of ['reports','report_requests'])await source.query(`DELETE FROM vibin.${table} WHERE ctid IN
        (SELECT ctid FROM vibin.${table} WHERE expires_at<=clock_timestamp() LIMIT 500)`);
      const files=await source.query('SELECT key FROM vibin.file_deletions ORDER BY created_at LIMIT 100');
      for(const file of files){try{await this.avatars.eraseFile(file.key);await source.query('DELETE FROM vibin.file_deletions WHERE key=$1',[file.key]);}
        catch{this.logger.warn('Queued avatar deletion failed; retrying next sweep');}}
    })().finally(()=>{this.cleaning=undefined;});return this.cleaning;
  }
  async onApplicationShutdown():Promise<void>{if(this.timer)clearInterval(this.timer);await this.cleaning?.catch(()=>undefined);}
}
