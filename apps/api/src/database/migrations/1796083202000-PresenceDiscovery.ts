import { MigrationInterface, QueryRunner } from 'typeorm';

export class PresenceDiscovery1796083202000 implements MigrationInterface {
  name = 'PresenceDiscovery1796083202000';
  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      CREATE TABLE vibin.availability_sessions (
        user_id uuid PRIMARY KEY REFERENCES vibin.users(id) ON DELETE CASCADE,
        id uuid NOT NULL UNIQUE, status text NOT NULL CHECK(status IN ('active','paused','expired')),
        radius_meters integer NOT NULL CHECK(radius_meters IN (50,100,300,1000)),
        expires_at timestamptz NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
        location_captured_at timestamptz, location_valid_until timestamptz, location_accuracy_meters double precision,
        revision integer NOT NULL DEFAULT 0, UNIQUE(user_id,id)
      );
      CREATE TABLE vibin.user_locations (
        user_id uuid PRIMARY KEY, availability_id uuid NOT NULL,
        point geography(Point,4326) NOT NULL, sample_hash text NOT NULL,
        received_at timestamptz NOT NULL, valid_until timestamptz NOT NULL,
        FOREIGN KEY(user_id,availability_id) REFERENCES vibin.availability_sessions(user_id,id) ON DELETE CASCADE
      );
      CREATE INDEX user_locations_point_gist ON vibin.user_locations USING gist(point);
      CREATE INDEX user_locations_expiry_idx ON vibin.user_locations(valid_until);
      CREATE TABLE vibin.availability_requests (
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        key uuid NOT NULL, request_hash text NOT NULL, response jsonb NOT NULL,
        expires_at timestamptz NOT NULL DEFAULT now()+interval '24 hours', PRIMARY KEY(user_id,key)
      );
      CREATE INDEX availability_requests_expiry_idx ON vibin.availability_requests(expires_at);
      -- Storage/filter only. User-facing block endpoints remain in stage 6.
      CREATE TABLE vibin.blocks (
        blocker_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        blocked_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        created_at timestamptz NOT NULL DEFAULT now(),
        PRIMARY KEY(blocker_id,blocked_id), CHECK(blocker_id<>blocked_id)
      );
      CREATE INDEX blocks_reverse_idx ON vibin.blocks(blocked_id,blocker_id);
    `);
  }
  async down(q: QueryRunner): Promise<void> {
    await q.query('DROP TABLE vibin.blocks, vibin.availability_requests, vibin.user_locations, vibin.availability_sessions');
  }
}
