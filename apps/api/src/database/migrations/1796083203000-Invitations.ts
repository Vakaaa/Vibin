import { MigrationInterface, QueryRunner } from 'typeorm';

export class Invitations1796083203000 implements MigrationInterface {
  name = 'Invitations1796083203000';
  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      CREATE TABLE vibin.conversations (
        id uuid PRIMARY KEY,
        user_a uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        user_b uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
        CHECK(user_a<user_b), UNIQUE(user_a,user_b)
      );
      CREATE TABLE vibin.conversation_members (
        conversation_id uuid NOT NULL REFERENCES vibin.conversations(id) ON DELETE CASCADE,
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        PRIMARY KEY(conversation_id,user_id)
      );
      CREATE INDEX conversation_members_user_idx ON vibin.conversation_members(user_id,conversation_id);
      CREATE TABLE vibin.invitations (
        id uuid PRIMARY KEY, sequence bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
        sender_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        recipient_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        user_a uuid GENERATED ALWAYS AS (LEAST(sender_id,recipient_id)) STORED,
        user_b uuid GENERATED ALWAYS AS (GREATEST(sender_id,recipient_id)) STORED,
        status text NOT NULL CHECK(status IN ('pending','accepted','declined','cancelled','expired')),
        common_interests jsonb NOT NULL,
        created_at timestamptz NOT NULL DEFAULT clock_timestamp(), expires_at timestamptz NOT NULL,
        responded_at timestamptz, retry_after timestamptz,
        conversation_id uuid REFERENCES vibin.conversations(id),
        CHECK(sender_id<>recipient_id), CHECK(expires_at>created_at),
        CHECK((status='accepted')=(conversation_id IS NOT NULL))
      );
      CREATE UNIQUE INDEX invitations_pending_pair_idx ON vibin.invitations(user_a,user_b) WHERE status='pending';
      CREATE INDEX invitations_pair_history_idx ON vibin.invitations(user_a,user_b,sequence DESC);
      CREATE INDEX invitations_sender_idx ON vibin.invitations(sender_id,sequence DESC);
      CREATE INDEX invitations_recipient_idx ON vibin.invitations(recipient_id,sequence DESC);
      CREATE TABLE vibin.invitation_requests (
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        key uuid NOT NULL, request_hash text NOT NULL, response jsonb NOT NULL,
        expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '24 hours',
        PRIMARY KEY(user_id,key)
      );
      CREATE INDEX invitation_requests_expiry_idx ON vibin.invitation_requests(expires_at);
    `);
  }
  async down(q: QueryRunner): Promise<void> {
    await q.query('DROP TABLE vibin.invitation_requests, vibin.invitations, vibin.conversation_members, vibin.conversations');
  }
}
