import { Inject, Injectable } from '@nestjs/common';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { InterestPageDto, InterestQueryDto, ProfileDto, SelectedInterestsDto, UpdateProfileDto } from './profile.dto';
import { lockActiveUser } from '../common/active-user';

@Injectable()
export class ProfilesService {
  constructor(private readonly db: DatabaseService, @Inject(APP_CONFIG) private readonly config: AppConfig) {}
  avatarUrl(key: string): string { return `${this.config.publicBaseUrl}/api/v1/media/avatars/${key}`; }
  async get(userId: string): Promise<ProfileDto> {
    const source = await this.db.connection();
    const [profile] = await source.query('SELECT p.* FROM vibin.profiles p JOIN vibin.users u ON u.id=p.user_id WHERE user_id=$1 AND u.deleted_at IS NULL', [userId]);
    if (!profile) throw apiError(404, 'RESOURCE_NOT_FOUND', 'Profile not found');
    const interests = await source.query(`SELECT i.id,i.name,i.category FROM vibin.interests i
      JOIN vibin.user_interests ui ON ui.interest_id=i.id WHERE ui.user_id=$1 ORDER BY i.id`, [userId]);
    return { id: userId, displayName: profile.display_name, bio: profile.bio,
      avatarUrl: profile.avatar_key ? this.avatarUrl(profile.avatar_key) : null,
      interests, profileComplete: profile.display_name.length > 0 && interests.length > 0 };
  }
  async update(userId: string, dto: UpdateProfileDto): Promise<ProfileDto> {
    const source = await this.db.connection();
    await source.transaction(async tx=>{
      await lockActiveUser(tx,userId);
      await tx.query(`UPDATE vibin.profiles SET display_name=COALESCE($2,display_name),
        bio=COALESCE($3,bio),updated_at=now() WHERE user_id=$1`, [userId, dto.displayName, dto.bio]);
    });
    return this.get(userId);
  }
  async selectInterests(userId: string, ids: string[]): Promise<SelectedInterestsDto> {
    const source = await this.db.connection();
    await source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      await tx.query('SELECT user_id FROM vibin.profiles WHERE user_id=$1 FOR UPDATE', [userId]);
      const known = await tx.query('SELECT id FROM vibin.interests WHERE id=ANY($1::uuid[])', [ids]);
      if (known.length !== ids.length) throw apiError(400, 'VALIDATION_ERROR', 'Some interests do not exist');
      await tx.query('DELETE FROM vibin.user_interests WHERE user_id=$1', [userId]);
      if (ids.length) await tx.query('INSERT INTO vibin.user_interests(user_id,interest_id) SELECT $1,unnest($2::uuid[])', [userId, ids]);
    });
    const profile = await this.get(userId);
    return { interests: profile.interests, profileComplete: profile.profileComplete };
  }
  async catalog(query: InterestQueryDto): Promise<InterestPageDto> {
    let after: string | null = null;
    if (query.cursor) {
      try {
        const value = JSON.parse(Buffer.from(query.cursor, 'base64url').toString('utf8'));
        if (value.category !== (query.category ?? '') || value.q !== (query.q ?? '') ||
          !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value.after)) throw new Error();
        after = value.after;
      } catch { throw apiError(400, 'INVALID_CURSOR', 'Cursor is invalid for this query'); }
    }
    const source = await this.db.connection();
    const items = await source.query(`SELECT id,name,category FROM vibin.interests
      WHERE ($1::text IS NULL OR category=$1) AND ($2::text IS NULL OR strpos(lower(name),lower($2))>0)
      AND ($3::uuid IS NULL OR id>$3) ORDER BY id LIMIT $4`,
    [query.category ?? null, query.q ?? null, after, query.limit + 1]);
    const hasMore = items.length > query.limit;
    if (hasMore) items.pop();
    return { items, nextCursor: hasMore ? Buffer.from(JSON.stringify({ after: items.at(-1).id,
      category: query.category ?? '', q: query.q ?? '' })).toString('base64url') : null };
  }
}
