import { Inject, Injectable } from '@nestjs/common';
import { randomInt, randomUUID, timingSafeEqual } from 'node:crypto';
import { EntityManager } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { digest, encryptMail, hashPassword, secretDigest, token, verifyPassword } from './crypto';
import { SessionDto } from './auth.dto';

export interface Principal { userId: string; sessionId: string }
const accepted = { message: 'If the request is eligible, an email will be sent.' };

@Injectable()
export class AccountsService {
  private readonly dummyHash = hashPassword('dummy-account-password-not-used-for-login');
  constructor(private readonly db: DatabaseService, @Inject(APP_CONFIG) private readonly config: AppConfig) {}

  async register(email: string, password: string): Promise<typeof accepted> {
    const passwordHash = await hashPassword(password);
    const source = await this.db.connection();
    await source.transaction(async (tx) => {
      await tx.query('INSERT INTO vibin.users(id,email,password_hash) VALUES($1,$2,$3) ON CONFLICT(email) DO NOTHING',
        [randomUUID(), email, passwordHash]);
      const [user] = await tx.query('SELECT * FROM vibin.users WHERE email=$1 FOR UPDATE', [email]);
      await tx.query('INSERT INTO vibin.profiles(user_id) VALUES($1) ON CONFLICT DO NOTHING', [user.id]);
      // Never replace an existing password on a repeated registration.
      if (!user.email_verified_at) await this.issueCode(tx, user, 'verify');
    });
    return accepted;
  }

  async requestCode(email: string, purpose: 'verify' | 'reset'): Promise<typeof accepted> {
    const source = await this.db.connection();
    await source.transaction(async (tx) => {
      const [user] = await tx.query('SELECT * FROM vibin.users WHERE email=$1 FOR UPDATE', [email]);
      if (user && (purpose === 'reset' || !user.email_verified_at)) await this.issueCode(tx, user, purpose);
    });
    return accepted;
  }

  private async issueCode(tx: EntityManager, user: { id: string; email: string }, purpose: string): Promise<void> {
    const [recent] = await tx.query(`SELECT 1 FROM vibin.email_challenges
      WHERE user_id=$1 AND purpose=$2 AND created_at>now()-interval '60 seconds'`, [user.id, purpose]);
    if (recent) return;
    const code = String(randomInt(100000000)).padStart(8, '0');
    const codeHash = secretDigest(this.config.authSecret, `${user.id}:${purpose}:${code}`);
    await tx.query(`INSERT INTO vibin.email_challenges(user_id,purpose,code_hash,expires_at)
      VALUES($1,$2,$3,now()+interval '10 minutes') ON CONFLICT(user_id,purpose) DO UPDATE
      SET code_hash=$3, attempts=0, expires_at=now()+interval '10 minutes', created_at=now()`, [user.id, purpose, codeHash]);
    await tx.query(`UPDATE vibin.mail_jobs SET status='expired',payload=NULL
      WHERE user_id=$1 AND purpose=$2 AND status IN ('pending','processing')`, [user.id, purpose]);
    await tx.query(`INSERT INTO vibin.mail_jobs(id,user_id,purpose,payload,expires_at)
      VALUES($1,$2,$3,$4,now()+interval '10 minutes')`,
    [randomUUID(), user.id, purpose, encryptMail(this.config.authSecret, { to: user.email, code, purpose })]);
  }

  async confirmCode(email: string, code: string, purpose: 'verify' | 'reset', newPassword?: string): Promise<void> {
    const source = await this.db.connection();
    const newHash = newPassword !== undefined ? await hashPassword(newPassword) : undefined;
    const valid = await source.transaction(async (tx) => {
      const [user] = await tx.query('SELECT * FROM vibin.users WHERE email=$1 FOR UPDATE', [email]);
      if (!user) return false;
      const [challenge] = await tx.query(`SELECT * FROM vibin.email_challenges
        WHERE user_id=$1 AND purpose=$2 AND expires_at>now() AND attempts<5 FOR UPDATE`, [user.id, purpose]);
      if (!challenge) return false;
      const expected = Buffer.from(challenge.code_hash, 'hex');
      const supplied = Buffer.from(secretDigest(this.config.authSecret, `${user.id}:${purpose}:${code}`), 'hex');
      await tx.query('UPDATE vibin.email_challenges SET attempts=attempts+1 WHERE user_id=$1 AND purpose=$2', [user.id, purpose]);
      // Return a value instead of throwing: unsuccessful attempts must be committed.
      if (expected.length !== supplied.length || !timingSafeEqual(expected, supplied)) return false;
      if (purpose === 'reset') {
        if (!newHash) return false;
        await tx.query('UPDATE vibin.users SET password_hash=$2,email_verified_at=COALESCE(email_verified_at,now()) WHERE id=$1', [user.id, newHash]);
        await tx.query('UPDATE vibin.auth_sessions SET revoked_at=now() WHERE user_id=$1 AND revoked_at IS NULL', [user.id]);
        await tx.query('DELETE FROM vibin.email_challenges WHERE user_id=$1', [user.id]);
      } else {
        // The mailbox owner chooses the final password. A pending account could
        // have been pre-registered by someone else; never activate that password.
        if (!newHash || user.email_verified_at) return false;
        await tx.query('UPDATE vibin.users SET email_verified_at=now(),password_hash=$2 WHERE id=$1', [user.id, newHash]);
        await tx.query('DELETE FROM vibin.email_challenges WHERE user_id=$1 AND purpose=$2', [user.id, purpose]);
      }
      await tx.query(`UPDATE vibin.mail_jobs SET status='expired',payload=NULL
        WHERE user_id=$1 AND status IN ('pending','processing')` + (purpose === 'verify' ? ' AND purpose=$2' : ''),
      purpose === 'verify' ? [user.id, purpose] : [user.id]);
      return true;
    });
    if (!valid) throw apiError(400, 'INVALID_OR_EXPIRED_CODE', 'Code is invalid or expired');
  }

  async login(email: string, password: string): Promise<SessionDto> {
    const source = await this.db.connection();
    const [user] = await source.query('SELECT * FROM vibin.users WHERE email=$1', [email]);
    const matches = await verifyPassword(password, user?.password_hash ?? await this.dummyHash);
    if (!user || !matches) throw apiError(401, 'INVALID_CREDENTIALS', 'Email or password is incorrect');
    if (!user.email_verified_at) throw apiError(403, 'EMAIL_NOT_VERIFIED', 'Confirm your email before signing in');
    return source.transaction(async (tx) => {
      const [current] = await tx.query('SELECT * FROM vibin.users WHERE id=$1 FOR UPDATE', [user.id]);
      if (!current || current.password_hash !== user.password_hash) throw apiError(401, 'INVALID_CREDENTIALS', 'Email or password is incorrect');
      const result = await this.newTokens(tx, user.id);
      await tx.query(`INSERT INTO vibin.auth_sessions(id,user_id,access_hash,refresh_hash,access_expires_at,refresh_expires_at)
        VALUES($1,$2,$3,$4,$5,$6)`, [randomUUID(), user.id, digest(result.accessToken), digest(result.refreshToken),
        result.accessTokenExpiresAt, result.refreshTokenExpiresAt]);
      return result;
    });
  }

  private async newTokens(tx: EntityManager, userId: string, refreshExpiry?: Date): Promise<SessionDto> {
    const [profile] = await tx.query(`SELECT p.display_name<>'' AND EXISTS(
      SELECT 1 FROM vibin.user_interests i WHERE i.user_id=p.user_id) AS complete FROM vibin.profiles p WHERE user_id=$1`, [userId]);
    const absoluteExpiry = refreshExpiry ?? new Date(Date.now() + 30 * 24 * 60 * 60 * 1000);
    return {
      accessToken: token(), refreshToken: token(), userId, profileComplete: !!profile?.complete,
      accessTokenExpiresAt: new Date(Math.min(Date.now() + 15 * 60 * 1000, absoluteExpiry.getTime())).toISOString(),
      refreshTokenExpiresAt: absoluteExpiry.toISOString(),
    };
  }

  async refresh(refreshToken: string): Promise<SessionDto> {
    const source = await this.db.connection();
    const hash = digest(refreshToken);
    const [owner] = await source.query(`SELECT user_id FROM vibin.auth_sessions WHERE refresh_hash=$1
      UNION SELECT s.user_id FROM vibin.used_refresh_tokens t JOIN vibin.auth_sessions s ON s.id=t.session_id
      WHERE t.token_hash=$1 AND t.expires_at>now() LIMIT 1`, [hash]);
    if (!owner) throw apiError(401, 'SESSION_REVOKED', 'Session is invalid or expired');
    const result = await source.transaction(async (tx) => {
      // Lock order is user -> session, shared by login/reset/refresh.
      await tx.query('SELECT id FROM vibin.users WHERE id=$1 FOR UPDATE', [owner.user_id]);
      const [session] = await tx.query(`SELECT * FROM vibin.auth_sessions WHERE refresh_hash=$1
        AND revoked_at IS NULL AND refresh_expires_at>now() FOR UPDATE`, [hash]);
      if (!session) {
        await tx.query(`UPDATE vibin.auth_sessions SET revoked_at=COALESCE(revoked_at,now())
          WHERE id IN (SELECT session_id FROM vibin.used_refresh_tokens WHERE token_hash=$1 AND expires_at>now())`, [hash]);
        return null;
      }
      const tokens = await this.newTokens(tx, session.user_id, new Date(session.refresh_expires_at));
      await tx.query('INSERT INTO vibin.used_refresh_tokens(token_hash,session_id,expires_at) VALUES($1,$2,$3)',
        [hash, session.id, session.refresh_expires_at]);
      await tx.query('UPDATE vibin.auth_sessions SET access_hash=$2,refresh_hash=$3,access_expires_at=$4 WHERE id=$1',
        [session.id, digest(tokens.accessToken), digest(tokens.refreshToken), tokens.accessTokenExpiresAt]);
      return tokens;
    });
    if (!result) throw apiError(401, 'SESSION_REVOKED', 'Session is invalid or expired');
    return result;
  }

  async authenticate(authorization?: string): Promise<Principal> {
    const match = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(authorization ?? '');
    if (!match?.[1]) throw apiError(401, 'UNAUTHORIZED', 'Authentication required');
    const source = await this.db.connection();
    const [session] = await source.query(`SELECT id,user_id FROM vibin.auth_sessions
      WHERE access_hash=$1 AND revoked_at IS NULL AND access_expires_at>now() AND refresh_expires_at>now()`, [digest(match[1])]);
    if (!session) throw apiError(401, 'UNAUTHORIZED', 'Session is invalid or expired');
    return { userId: session.user_id, sessionId: session.id };
  }
  async logout(principal: Principal): Promise<void> {
    const source = await this.db.connection();
    await source.query('UPDATE vibin.auth_sessions SET revoked_at=now() WHERE id=$1 AND user_id=$2', [principal.sessionId, principal.userId]);
  }
}
