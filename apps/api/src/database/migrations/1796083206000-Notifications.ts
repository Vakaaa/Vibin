import { MigrationInterface, QueryRunner } from 'typeorm';

export class Notifications1796083206000 implements MigrationInterface {
  name='Notifications1796083206000';
  async up(q:QueryRunner):Promise<void>{
    await q.query(`CREATE TABLE vibin.devices (
      installation_id uuid PRIMARY KEY,user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
      session_id uuid NOT NULL REFERENCES vibin.auth_sessions(id) ON DELETE CASCADE,
      platform text NOT NULL CHECK(platform IN ('android','ios')),
      token_hash text NOT NULL UNIQUE,token_cipher text NOT NULL,generation uuid NOT NULL,
      updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
    );
    CREATE INDEX devices_user_idx ON vibin.devices(user_id);
    CREATE INDEX devices_session_idx ON vibin.devices(session_id);
    CREATE FUNCTION vibin.revoke_session_devices() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN IF NEW.revoked_at IS NOT NULL THEN DELETE FROM vibin.devices WHERE session_id=NEW.id; END IF; RETURN NEW; END $$;
    CREATE TRIGGER auth_session_revoke_devices AFTER UPDATE OF revoked_at ON vibin.auth_sessions
      FOR EACH ROW EXECUTE FUNCTION vibin.revoke_session_devices();
    CREATE TABLE vibin.notification_jobs (
      id uuid PRIMARY KEY,event_id uuid NOT NULL,
      recipient_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
      actor_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
      channel text NOT NULL CHECK(channel IN ('push','socket')),
      kind text NOT NULL CHECK(kind IN ('invitation_received','invitation_accepted','invitation_updated','message_received')),
      invitation_id uuid REFERENCES vibin.invitations(id) ON DELETE CASCADE,
      conversation_id uuid REFERENCES vibin.conversations(id) ON DELETE CASCADE,
      message_id uuid REFERENCES vibin.messages(id) ON DELETE CASCADE,
      invitation_status text CHECK(invitation_status IN ('pending','accepted','declined','cancelled')),
      installation_id uuid REFERENCES vibin.devices(installation_id) ON DELETE CASCADE,device_generation uuid,
      status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','processing','sent','simulated','cancelled','expired','failed')),
      attempts integer NOT NULL DEFAULT 0,lease_id uuid,lease_until timestamptz,
      next_attempt_at timestamptz NOT NULL DEFAULT clock_timestamp(),last_error text,
      created_at timestamptz NOT NULL DEFAULT clock_timestamp(),expires_at timestamptz NOT NULL,
      CHECK((channel='socket' AND installation_id IS NULL AND device_generation IS NULL) OR
        (channel='push' AND installation_id IS NOT NULL AND device_generation IS NOT NULL))
    );
    CREATE UNIQUE INDEX notification_socket_unique ON vibin.notification_jobs(event_id,recipient_id) WHERE channel='socket';
    CREATE UNIQUE INDEX notification_push_unique ON vibin.notification_jobs(event_id,installation_id) WHERE channel='push';
    CREATE INDEX notification_ready_idx ON vibin.notification_jobs(next_attempt_at,lease_until) WHERE status IN ('pending','processing');
    CREATE INDEX notification_expiry_idx ON vibin.notification_jobs(expires_at);
    CREATE INDEX notification_pair_idx ON vibin.notification_jobs(actor_id,recipient_id);
    CREATE INDEX notification_device_idx ON vibin.notification_jobs(installation_id);`);
  }
  async down(q:QueryRunner):Promise<void>{await q.query(`DROP TABLE vibin.notification_jobs;
    DROP TRIGGER auth_session_revoke_devices ON vibin.auth_sessions;
    DROP FUNCTION vibin.revoke_session_devices();DROP TABLE vibin.devices;`);}
}
