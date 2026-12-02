import { Inject, Injectable } from '@nestjs/common';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { secretDigest } from './crypto';
import { apiError } from '../common/api-error';

@Injectable()
export class RateLimitService {
  constructor(private readonly db: DatabaseService, @Inject(APP_CONFIG) private readonly config: AppConfig) {}
  async consume(scope: string, identity: string, max: number, seconds: number): Promise<void> {
    const source = await this.db.connection();
    const key = secretDigest(this.config.authSecret, `${scope}:${identity}`);
    const [row] = await source.query(`
      INSERT INTO vibin.auth_rate_limits(key,hits,expires_at) VALUES($1,1,now()+$2*interval '1 second')
      ON CONFLICT(key) DO UPDATE SET
        hits=CASE WHEN vibin.auth_rate_limits.expires_at<=now() THEN 1 ELSE vibin.auth_rate_limits.hits+1 END,
        expires_at=CASE WHEN vibin.auth_rate_limits.expires_at<=now() THEN now()+$2*interval '1 second' ELSE vibin.auth_rate_limits.expires_at END
      RETURNING hits, GREATEST(1,ceil(EXTRACT(epoch FROM (expires_at-now()))))::integer AS retry
    `, [key, seconds]);
    if (row.hits > max) throw apiError(429, 'RATE_LIMITED', 'Too many requests', { retryAfterSeconds: row.retry });
  }
}
