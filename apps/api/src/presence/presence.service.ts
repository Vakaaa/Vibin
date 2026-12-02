import { Inject, Injectable, Logger, OnModuleInit, OnApplicationShutdown } from '@nestjs/common';
import { randomUUID } from 'node:crypto';
import { EntityManager } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { DatabaseService } from '../database/database.service';
import { apiError } from '../common/api-error';
import { digest } from '../accounts/crypto';
import { AvailabilityDto, LocationDto, LocationResultDto } from './presence.dto';
import { lockActiveUser } from '../common/active-user';

export const LOCATION_TTL_MS = 120000;
export const maxAccuracy = (radius: number): number => Math.min(100, radius / 2);
export interface PresenceContext {
  id: string | null; status: AvailabilityDto['status']; radius_meters: number;
  expires_at: Date | null; location_captured_at: Date | null; location_valid_until: Date | null;
  location_accuracy_meters: number | null; revision: number;
  has_point: boolean; complete: boolean; interest_ids: string[]; server_now: Date;
}

@Injectable()
export class PresenceService implements OnModuleInit, OnApplicationShutdown {
  private readonly logger = new Logger(PresenceService.name);
  private timer?: NodeJS.Timeout;
  private cleaning?: Promise<void>;
  constructor(private readonly db: DatabaseService, @Inject(APP_CONFIG) private readonly config: AppConfig) {}

  async context(tx: EntityManager, userId: string): Promise<PresenceContext> {
    const [row] = await tx.query(`SELECT a.*,u.deleted_at AS account_deleted_at, statement_timestamp() AS server_now,
      l.user_id IS NOT NULL AS has_point,
      p.display_name<>'' AND EXISTS(SELECT 1 FROM vibin.user_interests i WHERE i.user_id=u.id) AS complete,
      ARRAY(SELECT interest_id::text FROM vibin.user_interests WHERE user_id=u.id ORDER BY interest_id) AS interest_ids
      FROM vibin.users u JOIN vibin.profiles p ON p.user_id=u.id
      LEFT JOIN vibin.availability_sessions a ON a.user_id=u.id
      LEFT JOIN vibin.user_locations l ON l.user_id=u.id AND l.availability_id=a.id WHERE u.id=$1`, [userId]);
    if (!row || row.account_deleted_at) throw apiError(401, 'UNAUTHORIZED', 'Account is unavailable');
    return { ...row, radius_meters: row.radius_meters ?? 100, revision: row.revision ?? 0 };
  }

  view(row: PresenceContext): AvailabilityDto {
    const active = row.id && row.status === 'active' && row.expires_at!.getTime() > row.server_now.getTime();
    const status = !row.id ? 'paused' : row.status === 'paused' ? 'paused' : active ? 'active' : 'expired';
    let locationStatus: AvailabilityDto['locationStatus'] = 'missing';
    if (active && row.location_valid_until) {
      if (row.location_valid_until.getTime() <= row.server_now.getTime()) locationStatus = 'stale';
      else if ((row.location_accuracy_meters ?? Infinity) > maxAccuracy(row.radius_meters)) locationStatus = 'inaccurate';
      else if (row.has_point) locationStatus = 'fresh';
    }
    return { id: row.id ?? null, status, radiusMeters: row.radius_meters,
      expiresAt: row.expires_at?.toISOString() ?? null, locationStatus,
      locationValidUntil: active ? row.location_valid_until?.toISOString() ?? null : null };
  }

  requireSearchable(row: PresenceContext): void {
    if (!row.complete) throw apiError(409, 'PROFILE_INCOMPLETE', 'Add a name and at least one interest');
    const view = this.view(row);
    if (view.status !== 'active') throw apiError(409, 'AVAILABILITY_INACTIVE', 'Enable availability first');
    const errors = { missing: 'LOCATION_MISSING', stale: 'LOCATION_STALE', inaccurate: 'LOCATION_INACCURATE' };
    if (view.locationStatus !== 'fresh') throw apiError(409, errors[view.locationStatus], 'A recent, accurate location is required');
  }

  async get(userId: string): Promise<AvailabilityDto> {
    return this.view(await this.context((await this.db.connection()).manager, userId));
  }

  async start(userId: string, radius: number, key: string): Promise<AvailabilityDto> {
    const source = await this.db.connection();
    return source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      const requestHash = digest(JSON.stringify({ radiusMeters: radius }));
      const [previous] = await tx.query('SELECT * FROM vibin.availability_requests WHERE user_id=$1 AND key=$2 AND expires_at>now()', [userId, key]);
      if (previous) {
        if (previous.request_hash !== requestHash) throw apiError(409, 'IDEMPOTENCY_CONFLICT', 'Key was used with a different request');
        return previous.response;
      }
      const state = await this.context(tx, userId);
      if (!state.complete) throw apiError(409, 'PROFILE_INCOMPLETE', 'Add a name and at least one interest');
      if (this.view(state).status === 'active') throw apiError(409, 'AVAILABILITY_ALREADY_ACTIVE', 'Availability is already active');
      await tx.query('DELETE FROM vibin.user_locations WHERE user_id=$1', [userId]);
      await tx.query(`INSERT INTO vibin.availability_sessions(user_id,id,status,radius_meters,expires_at)
        VALUES($1,$2,'active',$3,now()+interval '30 minutes') ON CONFLICT(user_id) DO UPDATE SET
        id=EXCLUDED.id,status='active',radius_meters=$3,expires_at=EXCLUDED.expires_at,created_at=now(),
        location_captured_at=NULL,location_valid_until=NULL,location_accuracy_meters=NULL,revision=0`, [userId, randomUUID(), radius]);
      const result = this.view(await this.context(tx, userId));
      await tx.query(`INSERT INTO vibin.availability_requests(user_id,key,request_hash,response) VALUES($1,$2,$3,$4)
        ON CONFLICT(user_id,key) DO UPDATE SET request_hash=$3,response=$4,expires_at=now()+interval '24 hours'`,
      [userId, key, requestHash, JSON.stringify(result)]);
      return result;
    });
  }

  async changeRadius(userId: string, radius: number): Promise<AvailabilityDto> {
    const source = await this.db.connection();
    return source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      if (this.view(await this.context(tx, userId)).status !== 'active') throw apiError(409, 'AVAILABILITY_INACTIVE', 'Enable availability first');
      await tx.query(`UPDATE vibin.availability_sessions SET radius_meters=$2,
        revision=revision+CASE WHEN radius_meters=$2 THEN 0 ELSE 1 END WHERE user_id=$1`, [userId, radius]);
      return this.view(await this.context(tx, userId));
    });
  }

  async pause(userId: string): Promise<void> {
    const source = await this.db.connection();
    await source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      await tx.query('DELETE FROM vibin.user_locations WHERE user_id=$1', [userId]);
      await tx.query(`UPDATE vibin.availability_sessions SET status='paused',location_captured_at=NULL,
        location_valid_until=NULL,location_accuracy_meters=NULL,revision=revision+1 WHERE user_id=$1`, [userId]);
    });
  }

  async locate(userId: string, dto: LocationDto): Promise<LocationResultDto> {
    const source = await this.db.connection();
    return source.transaction(async (tx) => {
      await lockActiveUser(tx,userId);
      const state = await this.context(tx, userId);
      if (this.view(state).status !== 'active' || state.id !== dto.availabilityId) {
        throw apiError(409, 'AVAILABILITY_INACTIVE', 'Location belongs to an inactive availability session');
      }
      const captured = Date.parse(dto.capturedAt);
      if (!Number.isFinite(captured) || !/(Z|[+-]\d{2}:\d{2})$/i.test(dto.capturedAt) || captured > state.server_now.getTime() + 15000) {
        throw apiError(400, 'LOCATION_INVALID', 'Use an ISO timestamp with timezone, not more than 15 seconds in the future');
      }
      if (captured <= state.server_now.getTime() - LOCATION_TTL_MS) throw apiError(409, 'LOCATION_STALE', 'Location is older than two minutes');
      const sampleHash = digest(JSON.stringify([dto.availabilityId, dto.latitude, dto.longitude, dto.accuracyMeters, captured]));
      const [previous] = await tx.query('SELECT sample_hash,received_at,valid_until FROM vibin.user_locations WHERE user_id=$1', [userId]);
      const status = dto.accuracyMeters <= maxAccuracy(state.radius_meters) ? 'fresh' : 'inaccurate';
      if (state.location_captured_at && captured <= state.location_captured_at.getTime()) {
        if (captured === state.location_captured_at.getTime() && previous?.sample_hash === sampleHash) {
          return { locationStatus: status, receivedAt: previous.received_at.toISOString(), validUntil: previous.valid_until.toISOString() };
        }
        throw apiError(409, 'LOCATION_OUTDATED', 'A newer sample has already been received');
      }
      const validUntil = new Date(Math.min(state.expires_at!.getTime(), Math.min(captured, state.server_now.getTime()) + LOCATION_TTL_MS));
      await tx.query(`INSERT INTO vibin.user_locations(user_id,availability_id,point,sample_hash,received_at,valid_until)
        VALUES($1,$2,ST_SetSRID(ST_MakePoint($3,$4),4326)::geography,$5,$7,$6)
        ON CONFLICT(user_id) DO UPDATE SET availability_id=$2,point=EXCLUDED.point,sample_hash=$5,received_at=$7,valid_until=$6`,
      [userId, dto.availabilityId, dto.longitude, dto.latitude, sampleHash, validUntil, state.server_now]);
      await tx.query(`UPDATE vibin.availability_sessions SET location_captured_at=$2,location_valid_until=$3,
        location_accuracy_meters=$4,revision=revision+1 WHERE user_id=$1`, [userId, new Date(captured), validUntil, dto.accuracyMeters]);
      return { locationStatus: status, receivedAt: state.server_now.toISOString(), validUntil: validUntil.toISOString() };
    });
  }

  onModuleInit(): void {
    if (this.config.nodeEnv !== 'test') {
      this.timer = setInterval(() => { void this.cleanup().catch(() => this.logger.warn('Presence cleanup failed; retrying on next sweep')); }, 30000);
      this.timer.unref();
    }
  }
  async cleanup(): Promise<void> {
    if (this.cleaning) return this.cleaning;
    this.cleaning = this.purge().finally(() => { this.cleaning = undefined; });
    return this.cleaning;
  }
  private async purge(): Promise<void> {
    const source = await this.db.connection();
    // Lock user rows in the same order as mutations. Small batches prevent a
    // sweep from blocking active users; queries exclude expiry independently.
    await source.transaction(async (tx) => {
      const rows = await tx.query(`SELECT u.id FROM vibin.users u JOIN vibin.user_locations l ON l.user_id=u.id
        JOIN vibin.availability_sessions a ON a.user_id=u.id WHERE l.valid_until<=now() OR a.status<>'active' OR a.expires_at<=now()
        ORDER BY u.id LIMIT 500 FOR UPDATE OF u SKIP LOCKED`);
      for (const row of rows) {
        await tx.query(`DELETE FROM vibin.user_locations l USING vibin.availability_sessions a
          WHERE l.user_id=$1 AND a.user_id=l.user_id AND (l.valid_until<=now() OR a.status<>'active' OR a.expires_at<=now())`, [row.id]);
      }
      await tx.query('DELETE FROM vibin.availability_requests WHERE expires_at<=now()');
    });
  }
  async onApplicationShutdown(): Promise<void> {
    if (this.timer) clearInterval(this.timer);
    await this.cleaning?.catch(() => undefined);
  }
}
