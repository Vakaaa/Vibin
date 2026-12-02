import { Inject, Injectable, Logger, OnApplicationShutdown, OnModuleInit } from '@nestjs/common';
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto';
import { EntityManager } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { digest } from '../accounts/crypto';
import { ProfilesService } from '../profiles/profiles.service';
import { DiscoveryService } from '../discovery/discovery.service';
import { InvitationDto, InvitationPageDto, InvitationQueryDto, InvitationStatus } from './invitation.dto';
import { invitationNotifications } from '../notifications/notification-outbox';

interface InvitationRow {
  id: string; sequence: string; sender_id: string; recipient_id: string;
  sender_name: string; sender_avatar: string | null; recipient_name: string; recipient_avatar: string | null;
  common_interests: InvitationDto['commonInterests']; effective_status: InvitationStatus;
  created_at: Date; expires_at: Date; effective_responded_at: Date | null; conversation_id: string | null;
}
const VISIBLE = `SELECT i.*,
  CASE WHEN i.status='pending' AND i.expires_at<=statement_timestamp() THEN 'expired' ELSE i.status END AS effective_status,
  CASE WHEN i.status='pending' AND i.expires_at<=statement_timestamp() THEN i.expires_at ELSE i.responded_at END AS effective_responded_at,
  sp.display_name AS sender_name,sp.avatar_key AS sender_avatar,
  rp.display_name AS recipient_name,rp.avatar_key AS recipient_avatar
  FROM vibin.invitations i JOIN vibin.profiles sp ON sp.user_id=i.sender_id
  JOIN vibin.profiles rp ON rp.user_id=i.recipient_id`;
const NO_BLOCK = `NOT EXISTS(SELECT 1 FROM vibin.blocks b WHERE
  (b.blocker_id=i.sender_id AND b.blocked_id=i.recipient_id) OR
  (b.blocker_id=i.recipient_id AND b.blocked_id=i.sender_id))`;

@Injectable()
export class InvitationsService implements OnModuleInit, OnApplicationShutdown {
  private readonly logger = new Logger(InvitationsService.name);
  private timer?: NodeJS.Timeout;
  private cleaning?: Promise<void>;
  constructor(private readonly db: DatabaseService, private readonly discovery: DiscoveryService,
    private readonly profiles: ProfilesService, @Inject(APP_CONFIG) private readonly config: AppConfig) {}

  private view(row: InvitationRow): InvitationDto {
    return { id: row.id,
      sender: { userId: row.sender_id, displayName: row.sender_name, avatarUrl: row.sender_avatar ? this.profiles.avatarUrl(row.sender_avatar) : null },
      recipient: { userId: row.recipient_id, displayName: row.recipient_name, avatarUrl: row.recipient_avatar ? this.profiles.avatarUrl(row.recipient_avatar) : null },
      commonInterests: row.common_interests, status: row.effective_status, createdAt: row.created_at.toISOString(),
      expiresAt: row.expires_at.toISOString(), respondedAt: row.effective_responded_at?.toISOString() ?? null,
      conversationId: row.conversation_id };
  }
  private async read(tx: EntityManager, userId: string, id: string, lock = false): Promise<InvitationRow> {
    const [row] = await tx.query(`${VISIBLE} WHERE i.id=$1 AND ($2=i.sender_id OR $2=i.recipient_id)
      AND ${NO_BLOCK}${lock ? ' FOR UPDATE OF i' : ''}`, [id,userId]);
    if (!row) throw apiError(404,'RESOURCE_NOT_FOUND','Invitation is unavailable');
    return row;
  }
  private async lockPair(tx: EntityManager, a: string, b: string): Promise<void> {
    // Global ordering also matches presence/cleanup user locks. Profiles are
    // locked afterwards to serialize interest replacement with match checks.
    const users = await tx.query('SELECT id,deleted_at FROM vibin.users WHERE id=ANY($1::uuid[]) ORDER BY id FOR UPDATE', [[a,b]]);
    if (users.length !== 2 || users.some((u:{deleted_at:Date|null})=>u.deleted_at)) throw apiError(409,'MATCH_UNAVAILABLE','Match is no longer available');
    await tx.query('SELECT user_id FROM vibin.profiles WHERE user_id=ANY($1::uuid[]) ORDER BY user_id FOR UPDATE', [[a,b]]);
  }
  async get(userId: string, id: string): Promise<InvitationDto> {
    return this.view(await this.read((await this.db.connection()).manager,userId,id));
  }
  async create(userId: string, recipient: string, key: string): Promise<InvitationDto> {
    if (userId === recipient) throw apiError(400,'VALIDATION_ERROR','Cannot invite yourself');
    return (await this.db.connection()).transaction(async tx => {
      await this.lockPair(tx,userId,recipient);
      const [blocked] = await tx.query(`SELECT 1 FROM vibin.blocks WHERE
        (blocker_id=$1 AND blocked_id=$2) OR (blocker_id=$2 AND blocked_id=$1) LIMIT 1`, [userId,recipient]);
      if (blocked) throw apiError(409,'MATCH_UNAVAILABLE','Match is no longer available');
      const hash = digest(JSON.stringify({recipientUserId:recipient}));
      const [request] = await tx.query('SELECT * FROM vibin.invitation_requests WHERE user_id=$1 AND key=$2 AND expires_at>clock_timestamp()', [userId,key]);
      if (request) {
        if (request.request_hash !== hash) throw apiError(409,'IDEMPOTENCY_CONFLICT','Key was used with a different request');
        return request.response;
      }
      const [conversation] = await tx.query('SELECT id FROM vibin.conversations WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)',[userId,recipient]);
      if (conversation) throw apiError(409,'CONVERSATION_ALREADY_EXISTS','Conversation already exists',{conversationId:conversation.id});
      const [latest] = await tx.query(`SELECT *,clock_timestamp() AS server_now FROM vibin.invitations
        WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid) ORDER BY sequence DESC LIMIT 1`,[userId,recipient]);
      if (latest?.status === 'pending' && latest.expires_at > latest.server_now) {
        throw apiError(409,'INVITATION_ALREADY_EXISTS','An invitation already exists',{invitationId:latest.id});
      }
      if (latest?.retry_after && latest.retry_after > latest.server_now) {
        throw apiError(429,'INVITATION_COOLDOWN','Wait before inviting this person again',{
          retryAfterSeconds:Math.max(1,Math.ceil((latest.retry_after.getTime()-latest.server_now.getTime())/1000)), retryAt:latest.retry_after.toISOString() });
      }
      const match = await this.discovery.availableMatch(tx,userId,recipient);
      if (!match) throw apiError(409,'MATCH_UNAVAILABLE','Match is no longer available');
      await tx.query(`UPDATE vibin.invitations SET status='expired',responded_at=expires_at
        WHERE user_a=LEAST($1::uuid,$2::uuid) AND user_b=GREATEST($1::uuid,$2::uuid)
        AND status='pending' AND expires_at<=clock_timestamp()`,[userId,recipient]);
      const id = randomUUID();
      await tx.query(`INSERT INTO vibin.invitations(id,sender_id,recipient_id,status,common_interests,expires_at,retry_after)
        VALUES($1,$2,$3,'pending',$4,clock_timestamp()+interval '10 minutes',clock_timestamp()+interval '15 minutes')`,
      [id,userId,recipient,JSON.stringify(match.commonInterests)]);
      const result = this.view(await this.read(tx,userId,id));
      await invitationNotifications(tx,result);
      await tx.query(`INSERT INTO vibin.invitation_requests(user_id,key,request_hash,response) VALUES($1,$2,$3,$4)
        ON CONFLICT(user_id,key) DO UPDATE SET request_hash=$3,response=$4,expires_at=clock_timestamp()+interval '24 hours'`,[userId,key,hash,JSON.stringify(result)]);
      return result;
    });
  }
  async act(userId: string, id: string, action: 'accept' | 'decline' | 'cancel'): Promise<InvitationDto> {
    return (await this.db.connection()).transaction(async tx => {
      const initial = await this.read(tx,userId,id);
      const required = action === 'cancel' ? initial.sender_id : initial.recipient_id;
      if (required !== userId) throw apiError(403,'ACTION_NOT_ALLOWED','Only the designated participant may perform this action');
      await this.lockPair(tx,initial.sender_id,initial.recipient_id);
      const row = await this.read(tx,userId,id,true);
      if (action === 'accept' && row.effective_status === 'accepted') return this.view(row);
      if (row.effective_status === 'expired') throw apiError(410,'INVITATION_EXPIRED','Invitation has expired');
      if (row.effective_status !== 'pending') throw apiError(409,'INVITATION_NOT_PENDING','Invitation is already completed');
      if (action === 'accept') {
        if (!await this.discovery.availableMatch(tx,userId,row.sender_id)) throw apiError(409,'MATCH_UNAVAILABLE','Match is no longer available');
        // The pair lock + database unique pair protect even concurrent accepts.
        const [conversation] = await tx.query(`INSERT INTO vibin.conversations(id,user_a,user_b)
          VALUES($1,LEAST($2::uuid,$3::uuid),GREATEST($2::uuid,$3::uuid))
          ON CONFLICT(user_a,user_b) DO UPDATE SET user_a=EXCLUDED.user_a RETURNING id`,[randomUUID(),row.sender_id,row.recipient_id]);
        await tx.query(`INSERT INTO vibin.conversation_members(conversation_id,user_id) VALUES($1,$2),($1,$3)
          ON CONFLICT DO NOTHING`,[conversation.id,row.sender_id,row.recipient_id]);
        const changed = await tx.query(`WITH changed AS (UPDATE vibin.invitations SET status='accepted',responded_at=clock_timestamp(),conversation_id=$2,retry_after=NULL
          WHERE id=$1 AND status='pending' AND expires_at>clock_timestamp() RETURNING id) SELECT id FROM changed`,[id,conversation.id]);
        if (!changed.length) throw apiError(410,'INVITATION_EXPIRED','Invitation has expired');
      } else {
        const changed = await tx.query(`WITH changed AS (UPDATE vibin.invitations SET status=$2,responded_at=clock_timestamp(),
          retry_after=clock_timestamp()+$3*interval '1 second' WHERE id=$1 AND status='pending' AND expires_at>clock_timestamp()
          RETURNING id) SELECT id FROM changed`,[id,action === 'decline' ? 'declined' : 'cancelled',action === 'decline' ? 86400 : 300]);
        if (!changed.length) throw apiError(410,'INVITATION_EXPIRED','Invitation has expired');
      }
      const result=this.view(await this.read(tx,userId,id));
      await invitationNotifications(tx,result);
      return result;
    });
  }
  private sign(payload: string): Buffer { return createHmac('sha256',this.config.authSecret).update(`invitations-cursor:${payload}`).digest(); }
  async list(userId: string, query: InvitationQueryDto): Promise<InvitationPageDto> {
    return (await this.db.connection()).transaction('REPEATABLE READ',async tx => {
      const [clock] = await tx.query('SELECT statement_timestamp() AS time');
      let after: string | null = null;
      if (query.cursor) {
        try {
          const [payload,signature,...extra] = query.cursor.split('.');
          if (!payload || !signature || extra.length || !/^[A-Za-z0-9_-]+$/.test(payload) || !/^[A-Za-z0-9_-]+$/.test(signature)) throw new Error();
          const expected = this.sign(payload), actual = Buffer.from(signature,'base64url');
          if (expected.length !== actual.length || !timingSafeEqual(expected,actual)) throw new Error();
          const data = JSON.parse(Buffer.from(payload,'base64url').toString());
          if (data.v!==1 || data.user!==userId || data.direction!==query.direction || data.status!==(query.status??'') ||
            !Number.isFinite(data.expires) || data.expires<=clock.time.getTime() || typeof data.after!=='string' ||
            !/^[1-9][0-9]{0,18}$/.test(data.after) || BigInt(data.after)>9223372036854775807n) throw new Error();
          after=data.after;
        } catch { throw apiError(400,'INVALID_CURSOR','Restart the invitation list'); }
      }
      const rows: InvitationRow[] = await tx.query(`WITH visible AS (${VISIBLE}
        WHERE ${query.direction === 'incoming' ? 'i.recipient_id' : 'i.sender_id'}=$1 AND ${NO_BLOCK})
        SELECT * FROM visible WHERE ($2::text IS NULL OR effective_status=$2)
        AND ($3::bigint IS NULL OR sequence<$3) ORDER BY sequence DESC LIMIT $4`,[userId,query.status??null,after,query.limit+1]);
      const more = rows.length>query.limit;
      if (more) rows.pop();
      let nextCursor: string | null = null;
      if (more) {
        const payload=Buffer.from(JSON.stringify({v:1,user:userId,direction:query.direction,status:query.status??'',
          after:rows.at(-1)!.sequence,expires:clock.time.getTime()+900000})).toString('base64url');
        nextCursor=`${payload}.${this.sign(payload).toString('base64url')}`;
      }
      return {items:rows.map(row=>this.view(row)),nextCursor};
    });
  }
  onModuleInit(): void {
    if (this.config.nodeEnv !== 'test') {
      this.timer=setInterval(()=>{void this.cleanup().catch(()=>this.logger.warn('Invitation key cleanup failed; retrying on next sweep'));},60000);
      this.timer.unref();
    }
  }
  async cleanup(): Promise<void> {
    if (this.cleaning) return this.cleaning;
    this.cleaning=(async()=>{await (await this.db.connection()).query(`DELETE FROM vibin.invitation_requests WHERE ctid IN
      (SELECT ctid FROM vibin.invitation_requests WHERE expires_at<=clock_timestamp() LIMIT 500)`);})()
      .finally(()=>{this.cleaning=undefined;});
    return this.cleaning;
  }
  async onApplicationShutdown(): Promise<void> { if(this.timer) clearInterval(this.timer); await this.cleaning?.catch(()=>undefined); }
}
