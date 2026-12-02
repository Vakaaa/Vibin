import { Inject, Injectable } from '@nestjs/common';
import { createHmac, timingSafeEqual } from 'node:crypto';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { digest } from '../accounts/crypto';
import { ProfilesService } from '../profiles/profiles.service';
import { PresenceContext, PresenceService } from '../presence/presence.service';
import { DiscoveryCardDto, DiscoveryPageDto, DiscoveryQueryDto } from './discovery.dto';
import { EntityManager } from 'typeorm';
import { RelationshipsService } from '../invitations/relationships.service';

interface Position { score: number; after: string }
interface Cursor extends Position { v: number; user: string; session: string; revision: number; interests: string; expires: number }
// The fixed viewer radius supplies an indexable ST_DWithin bounding box. The
// second predicate enforces the candidate's radius without widening the first.
const CANDIDATES = `WITH candidates AS MATERIALIZED (
 SELECT u.id,p.display_name,p.bio,p.avatar_key,shared.interests,shared.score,
   CASE WHEN ST_DWithin(l.point,me.point,300) THEN 'nearby' ELSE 'within_1km' END AS proximity
 FROM vibin.user_locations me
 JOIN vibin.user_locations l ON l.user_id<>me.user_id
 JOIN vibin.availability_sessions a ON a.user_id=l.user_id AND a.id=l.availability_id
 JOIN vibin.users u ON u.id=l.user_id
 JOIN vibin.profiles p ON p.user_id=u.id
 CROSS JOIN LATERAL (
   SELECT count(*)::int AS score,jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'category',i.category) ORDER BY i.id) AS interests
   FROM vibin.user_interests ui JOIN vibin.interests i ON i.id=ui.interest_id
   WHERE ui.user_id=u.id AND ui.interest_id=ANY($3::uuid[])
 ) shared
 WHERE me.user_id=$1 AND me.valid_until>statement_timestamp() AND a.status='active' AND a.expires_at>statement_timestamp()
   AND l.valid_until>statement_timestamp() AND a.location_valid_until>statement_timestamp()
   AND a.location_accuracy_meters<=LEAST(100,a.radius_meters/2.0)
   AND u.email_verified_at IS NOT NULL AND u.deleted_at IS NULL AND p.display_name<>'' AND shared.score>0
   AND ST_DWithin(l.point,me.point,$2) AND ST_DWithin(l.point,me.point,a.radius_meters)
   AND NOT EXISTS(SELECT 1 FROM vibin.blocks b WHERE
     (b.blocker_id=$1 AND b.blocked_id=u.id) OR (b.blocker_id=u.id AND b.blocked_id=$1))
)`;

@Injectable()
export class DiscoveryService {
  constructor(private readonly db: DatabaseService, private readonly presence: PresenceService,
    private readonly profiles: ProfilesService, private readonly relationships: RelationshipsService,
    @Inject(APP_CONFIG) private readonly config: AppConfig) {}

  private signature(payload: string): Buffer {
    return createHmac('sha256', this.config.authSecret).update(`discovery-cursor:${payload}`).digest();
  }
  private decode(value: string, userId: string, state: PresenceContext): Position {
    try {
      const parts = value.split('.');
      if (parts.length !== 2 || !parts.every((part) => /^[A-Za-z0-9_-]+$/.test(part))) throw new Error();
      const signature = this.signature(parts[0]!);
      const actual = Buffer.from(parts[1]!, 'base64url');
      if (actual.length !== signature.length || !timingSafeEqual(actual, signature)) throw new Error();
      const data: Cursor = JSON.parse(Buffer.from(parts[0]!, 'base64url').toString('utf8'));
      if (data.v !== 1 || data.user !== userId || data.session !== state.id || data.revision !== state.revision ||
        data.interests !== digest(state.interest_ids.join(',')) || !Number.isFinite(data.expires) || data.expires <= state.server_now.getTime() ||
        !Number.isInteger(data.score) || data.score < 1 || !/^[a-f0-9-]{36}$/.test(data.after)) throw new Error();
      return { score: data.score, after: data.after };
    } catch { throw apiError(400, 'INVALID_CURSOR', 'Restart discovery with a fresh first page'); }
  }
  private encode(userId: string, state: PresenceContext, position: Position): string {
    const data: Cursor = { v: 1, user: userId, session: state.id!, revision: state.revision,
      interests: digest(state.interest_ids.join(',')), expires: Math.min(state.server_now.getTime() + 120000,
        state.location_valid_until!.getTime(), state.expires_at!.getTime()), ...position };
    const payload = Buffer.from(JSON.stringify(data)).toString('base64url');
    return `${payload}.${this.signature(payload).toString('base64url')}`;
  }
  private card(row: { id: string; display_name: string; bio: string; avatar_key: string | null;
    interests: DiscoveryCardDto['commonInterests']; score: number; proximity: DiscoveryCardDto['proximity'] }): DiscoveryCardDto {
    return { userId: row.id, displayName: row.display_name, bio: row.bio,
      avatarUrl: row.avatar_key ? this.profiles.avatarUrl(row.avatar_key) : null,
      commonInterests: row.interests, commonInterestCount: row.score, proximity: row.proximity,
      invitationState: 'none', invitationId: null, conversationId: null };
  }
  async list(userId: string, query: DiscoveryQueryDto): Promise<DiscoveryPageDto> {
    return (await this.db.connection()).transaction('REPEATABLE READ', async (tx) => {
      const state = await this.presence.context(tx, userId);
      this.presence.requireSearchable(state);
      const cursor = query.cursor ? this.decode(query.cursor, userId, state) : null;
      const [result] = await tx.query(`${CANDIDATES}, page AS (
        SELECT * FROM candidates WHERE ($4::int IS NULL OR score<$4 OR (score=$4 AND id>$5::uuid))
        ORDER BY score DESC,id LIMIT $6
      ) SELECT (SELECT count(*)::int FROM candidates) AS total,
        COALESCE((SELECT jsonb_agg(to_jsonb(page) ORDER BY score DESC,id) FROM page),'[]'::jsonb) AS items`,
      [userId, state.radius_meters, state.interest_ids, cursor?.score ?? null, cursor?.after ?? null, query.limit + 1]);
      const hasMore = result.items.length > query.limit;
      if (hasMore) result.items.pop();
      const last = result.items.at(-1);
      const states = await this.relationships.states(tx, userId, result.items.map((row: { id: string }) => row.id));
      return { items: result.items.map((row: Parameters<DiscoveryService['card']>[0]) => ({ ...this.card(row), ...states.get(row.id) })),
        nextCursor: hasMore ? this.encode(userId, state, { score: last.score, after: last.id }) : null,
        summary: { matchingUsersCount: result.total, radiusMeters: state.radius_meters }, generatedAt: state.server_now.toISOString() };
    });
  }
  async get(userId: string, targetId: string): Promise<DiscoveryCardDto> {
    return (await this.db.connection()).transaction('REPEATABLE READ', async (tx) => {
      const state = await this.presence.context(tx, userId);
      this.presence.requireSearchable(state);
      const [row] = await tx.query(`${CANDIDATES} SELECT * FROM candidates WHERE id=$4::uuid`, [userId, state.radius_meters, state.interest_ids, targetId]);
      if (!row) throw apiError(404, 'RESOURCE_NOT_FOUND', 'User is not available in discovery');
      const states = await this.relationships.states(tx, userId, [targetId]);
      return { ...this.card(row), ...states.get(targetId) };
    });
  }
  // Invitation mutations call this inside their transaction after locking both
  // users/profiles. Reuses exactly the discovery eligibility rules, not a second
  // geo algorithm or another database connection.
  async availableMatch(tx: EntityManager, userId: string, targetId: string): Promise<DiscoveryCardDto | null> {
    const state = await this.presence.context(tx, userId);
    if (!state.complete || this.presence.view(state).status !== 'active' || this.presence.view(state).locationStatus !== 'fresh') return null;
    const [row] = await tx.query(`${CANDIDATES} SELECT * FROM candidates WHERE id=$4::uuid`, [userId, state.radius_meters, state.interest_ids, targetId]);
    return row ? this.card(row) : null;
  }
}
