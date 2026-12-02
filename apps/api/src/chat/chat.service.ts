import { Inject, Injectable } from '@nestjs/common';
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto';
import { EntityManager } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { ProfilesService } from '../profiles/profiles.service';
import { ChatPageQueryDto, ConversationDto, ConversationPageDto, MessageDto, MessagePageDto, MessageQueryDto, ReadResultDto, SendMessageDto } from './chat.dto';
import { RealtimeService } from './realtime.service';
import { messageNotification } from '../notifications/notification-outbox';

interface MessageRow {
  id: string; conversation_id: string; sender_user_id: string; client_message_id: string;
  sequence: number; text: string | null; deleted_at:Date|string|null; created_at: Date | string;
}
interface ConversationRow {
  id: string; user_a: string; user_b: string; last_sequence: number; activity_order: string;
  last_read_sequence: number; other_id: string; display_name: string; avatar_key: string | null;
  last_message: MessageRow | null; unread_count: number; blocked: boolean; other_deleted_at:Date|null; created_at: Date;
}
const CONVERSATIONS=`SELECT c.*,cm.last_read_sequence,
  CASE WHEN c.user_a=$1 THEN c.user_b ELSE c.user_a END AS other_id,p.display_name,p.avatar_key,other.deleted_at AS other_deleted_at,
  to_jsonb(m) AS last_message,
  (SELECT count(*)::int FROM vibin.messages u WHERE u.conversation_id=c.id AND u.sender_user_id<>$1 AND u.sequence>cm.last_read_sequence AND u.deleted_at IS NULL) AS unread_count,
  EXISTS(SELECT 1 FROM vibin.blocks b WHERE (b.blocker_id=c.user_a AND b.blocked_id=c.user_b) OR (b.blocker_id=c.user_b AND b.blocked_id=c.user_a)) AS blocked
  FROM vibin.conversations c JOIN vibin.conversation_members cm ON cm.conversation_id=c.id AND cm.user_id=$1
  JOIN vibin.users me ON me.id=cm.user_id AND me.deleted_at IS NULL
  JOIN vibin.users other ON other.id=CASE WHEN c.user_a=$1 THEN c.user_b ELSE c.user_a END
  JOIN vibin.profiles p ON p.user_id=CASE WHEN c.user_a=$1 THEN c.user_b ELSE c.user_a END
  LEFT JOIN vibin.messages m ON m.conversation_id=c.id AND m.sequence=c.last_sequence`;

@Injectable()
export class ChatService {
  constructor(private readonly db: DatabaseService,private readonly profiles: ProfilesService,
    private readonly realtime: RealtimeService,@Inject(APP_CONFIG) private readonly config: AppConfig) {}
  private message(row: MessageRow): MessageDto {
    return {id:row.id,conversationId:row.conversation_id,senderUserId:row.sender_user_id,clientMessageId:row.client_message_id,
      sequence:row.sequence,text:row.text,isDeleted:!!row.deleted_at,createdAt:new Date(row.created_at).toISOString()};
  }
  private conversation(row: ConversationRow): ConversationDto {
    return {id:row.id,otherUser:{userId:row.other_id,displayName:row.display_name,avatarUrl:row.avatar_key?this.profiles.avatarUrl(row.avatar_key):null,isDeleted:!!row.other_deleted_at},
      lastMessage:row.last_message?this.message(row.last_message):null,unreadCount:row.unread_count,
      lastReadSequence:row.last_read_sequence,sendingAllowed:!row.blocked && !row.other_deleted_at,createdAt:row.created_at.toISOString()};
  }
  private async member(tx: EntityManager,userId: string,id: string): Promise<ConversationRow> {
    const [row]=await tx.query(`${CONVERSATIONS} WHERE c.id=$2`,[userId,id]);
    if(!row) throw apiError(404,'RESOURCE_NOT_FOUND','Conversation is unavailable');
    return row;
  }
  private async locked(tx: EntityManager,userId: string,id: string): Promise<ConversationRow> {
    const initial=await this.member(tx,userId,id);
    // Same user ordering as Invitations/Presence and the future block API.
    await tx.query('SELECT id FROM vibin.users WHERE id=ANY($1::uuid[]) ORDER BY id FOR UPDATE',[[initial.user_a,initial.user_b]]);
    await tx.query('SELECT id FROM vibin.conversations WHERE id=$1 FOR UPDATE',[id]);
    return this.member(tx,userId,id);
  }
  private async total(tx: EntityManager,userId: string): Promise<number> {
    const [row]=await tx.query(`SELECT count(*)::int AS total FROM vibin.messages m
      JOIN vibin.conversation_members cm ON cm.conversation_id=m.conversation_id AND cm.user_id=$1
      WHERE m.sender_user_id<>$1 AND m.sequence>cm.last_read_sequence AND m.deleted_at IS NULL`,[userId]);
    return row.total;
  }
  private sign(payload: string): Buffer {return createHmac('sha256',this.config.authSecret).update(`chat-cursor:${payload}`).digest();}
  private cursor(user: string,kind: string,id: string,after: string,now: Date): string {
    const payload=Buffer.from(JSON.stringify({v:1,user,kind,id,after,expires:now.getTime()+86400000})).toString('base64url');
    return `${payload}.${this.sign(payload).toString('base64url')}`;
  }
  private decode(value: string,user: string,kind: string,id: string,now: Date): string {
    try {
      const [payload,signature,...extra]=value.split('.');
      if(!payload || !signature || extra.length || !/^[A-Za-z0-9_-]+$/.test(payload) || !/^[A-Za-z0-9_-]+$/.test(signature)) throw new Error();
      const expected=this.sign(payload),actual=Buffer.from(signature,'base64url');
      if(expected.length!==actual.length || !timingSafeEqual(expected,actual)) throw new Error();
      const data=JSON.parse(Buffer.from(payload,'base64url').toString());
      if(data.v!==1 || data.user!==user || data.kind!==kind || data.id!==id || !Number.isFinite(data.expires) || data.expires<=now.getTime() ||
        typeof data.after!=='string' || !/^[1-9][0-9]{0,18}$/.test(data.after) || BigInt(data.after)>9223372036854775807n) throw new Error();
      return data.after;
    } catch {throw apiError(400,'INVALID_CURSOR','Restart this list');}
  }
  async list(userId: string,query: ChatPageQueryDto): Promise<ConversationPageDto> {
    return (await this.db.connection()).transaction('REPEATABLE READ',async tx=>{
      const [clock]=await tx.query('SELECT statement_timestamp() AS time');
      const after=query.cursor!==undefined?this.decode(query.cursor,userId,'conversations','',clock.time):null;
      const rows: ConversationRow[]=await tx.query(`${CONVERSATIONS} WHERE ($2::bigint IS NULL OR c.activity_order<$2)
        ORDER BY c.activity_order DESC LIMIT $3`,[userId,after,query.limit+1]);
      const more=rows.length>query.limit;if(more) rows.pop();
      return {items:rows.map(row=>this.conversation(row)),
        nextCursor:more?this.cursor(userId,'conversations','',rows.at(-1)!.activity_order,clock.time):null,
        totalUnreadCount:await this.total(tx,userId)};
    });
  }
  async get(userId: string,id: string): Promise<ConversationDto> {
    return this.conversation(await this.member((await this.db.connection()).manager,userId,id));
  }
  async messages(userId: string,id: string,query: MessageQueryDto): Promise<MessagePageDto> {
    if(query.cursor!==undefined && query.afterSequence!==undefined) throw apiError(400,'VALIDATION_ERROR','Use cursor or afterSequence, not both');
    return (await this.db.connection()).transaction('REPEATABLE READ',async tx=>{
      const state=await this.member(tx,userId,id);
      const [clock]=await tx.query('SELECT statement_timestamp() AS time');
      const recovery=query.afterSequence!==undefined;
      if(recovery && query.afterSequence!>state.last_sequence) throw apiError(400,'INVALID_SEQUENCE','Sequence is ahead of this conversation');
      const boundary=recovery?query.afterSequence:query.cursor!==undefined?this.decode(query.cursor,userId,'messages',id,clock.time):state.last_sequence+1;
      const rows: MessageRow[]=await tx.query(`SELECT * FROM vibin.messages WHERE conversation_id=$1 AND sequence${recovery?'>':'<'}$2::bigint
        ORDER BY sequence ${recovery?'ASC':'DESC'} LIMIT $3`,[id,boundary,query.limit+1]);
      const more=rows.length>query.limit;if(more) rows.pop();
      if(!recovery) rows.reverse();
      return {items:rows.map(row=>this.message(row)),hasMore:more,
        nextCursor:!recovery && more?this.cursor(userId,'messages',id,String(rows[0]!.sequence),clock.time):null,
        nextAfterSequence:recovery?(rows.at(-1)?.sequence??query.afterSequence!):null};
    });
  }
  async send(userId: string,id: string,dto: SendMessageDto): Promise<{message:MessageDto;created:boolean}> {
    const result=await (await this.db.connection()).transaction(async tx=>{
      const state=await this.locked(tx,userId,id);
      if(state.blocked || state.other_deleted_at) throw apiError(403,'ACTION_NOT_ALLOWED','Sending is unavailable');
      const [previous]=await tx.query('SELECT * FROM vibin.messages WHERE conversation_id=$1 AND sender_user_id=$2 AND client_message_id=$3',[id,userId,dto.clientMessageId]);
      if(previous) {
        if(previous.text!==dto.text) throw apiError(409,'IDEMPOTENCY_CONFLICT','clientMessageId was used with different text');
        return {message:this.message(previous),created:false};
      }
      if(state.last_sequence===2147483647) throw apiError(409,'CONVERSATION_LIMIT_REACHED','Conversation sequence limit reached');
      const sequence=state.last_sequence+1;
      const [row]=await tx.query(`INSERT INTO vibin.messages(id,conversation_id,sender_user_id,client_message_id,sequence,text)
        VALUES($1,$2,$3,$4,$5,$6) RETURNING *`,[randomUUID(),id,userId,dto.clientMessageId,sequence,dto.text]);
      await tx.query("UPDATE vibin.conversations SET last_sequence=$2,activity_order=nextval('vibin.chat_activity_seq') WHERE id=$1",[id,sequence]);
      await messageNotification(tx,userId,state.other_id,id,row.id);
      return {message:this.message(row),created:true};
    });
    if(result.created) {
      await this.realtime.publish(id,'message.created',{message:result.message},undefined,result.message.id,result.message.createdAt);
      await this.realtime.publish(id,'conversation.updated',{conversationId:id});
    }
    return result;
  }
  async read(userId: string,id: string,sequence: number): Promise<ReadResultDto> {
    const result=await (await this.db.connection()).transaction(async tx=>{
      const state=await this.locked(tx,userId,id);
      if(sequence>state.last_sequence) throw apiError(400,'INVALID_SEQUENCE','Cannot mark a future message as read');
      if(sequence>0) {
        const [exists]=await tx.query('SELECT 1 FROM vibin.messages WHERE conversation_id=$1 AND sequence=$2',[id,sequence]);
        if(!exists) throw apiError(400,'INVALID_SEQUENCE','Message sequence does not exist');
      }
      await tx.query('UPDATE vibin.conversation_members SET last_read_sequence=GREATEST(last_read_sequence,$3) WHERE conversation_id=$1 AND user_id=$2',[id,userId,sequence]);
      const updated=await this.member(tx,userId,id);
      return {lastReadSequence:updated.last_read_sequence,unreadCount:updated.unread_count,totalUnreadCount:await this.total(tx,userId)};
    });
    await this.realtime.publish(id,'conversation.read',{conversationId:id,...result},userId);
    return result;
  }
}
