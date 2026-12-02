import { MigrationInterface, QueryRunner } from 'typeorm';

export class Safety1796083205000 implements MigrationInterface {
  name='Safety1796083205000';
  async up(q: QueryRunner): Promise<void> {
    await q.query(`ALTER TABLE vibin.users ADD COLUMN deleted_at timestamptz;
      ALTER TABLE vibin.users ALTER COLUMN email DROP NOT NULL,ALTER COLUMN password_hash DROP NOT NULL;
      ALTER TABLE vibin.messages ADD COLUMN deleted_at timestamptz;
      ALTER TABLE vibin.messages ALTER COLUMN text DROP NOT NULL;
      ALTER TABLE vibin.messages ADD CONSTRAINT messages_deleted_text CHECK((deleted_at IS NULL AND text IS NOT NULL) OR (deleted_at IS NOT NULL AND text IS NULL));
      CREATE TABLE vibin.reports (
        id uuid PRIMARY KEY,reporter_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        reported_user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        reason text NOT NULL CHECK(reason IN ('spam','harassment','fake_profile','other')),
        details varchar(1000),message_id uuid REFERENCES vibin.messages(id) ON DELETE SET NULL,
        created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
        expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '90 days',CHECK(reporter_id<>reported_user_id)
      );
      CREATE INDEX reports_expiry_idx ON vibin.reports(expires_at);
      CREATE TABLE vibin.report_requests (
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        key uuid NOT NULL,request_hash text NOT NULL,response jsonb NOT NULL,
        expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '24 hours',PRIMARY KEY(user_id,key)
      );
      CREATE INDEX report_requests_expiry_idx ON vibin.report_requests(expires_at);
      CREATE TABLE vibin.meeting_feedback (
        conversation_id uuid NOT NULL,user_id uuid NOT NULL,met_in_person boolean NOT NULL,
        updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(conversation_id,user_id),
        FOREIGN KEY(conversation_id,user_id) REFERENCES vibin.conversation_members(conversation_id,user_id) ON DELETE CASCADE
      );
      CREATE TABLE vibin.file_deletions (
        key text PRIMARY KEY CHECK(key ~ '^[a-f0-9-]{36}\\.webp$'),
        created_at timestamptz NOT NULL DEFAULT clock_timestamp()
      );`);
  }
  async down(q: QueryRunner): Promise<void> {
    // A rollback must not invent erased credentials/text or reactivate accounts.
    const [row]=await q.query('SELECT EXISTS(SELECT 1 FROM vibin.users WHERE deleted_at IS NOT NULL) OR EXISTS(SELECT 1 FROM vibin.messages WHERE deleted_at IS NOT NULL) AS erased');
    if(row.erased) throw new Error('Cannot revert Safety after account erasure; restore an approved backup instead');
    await q.query(`DROP TABLE vibin.file_deletions,vibin.meeting_feedback,vibin.report_requests,vibin.reports;
      ALTER TABLE vibin.messages DROP CONSTRAINT messages_deleted_text;
      ALTER TABLE vibin.messages ALTER COLUMN text SET NOT NULL;
      ALTER TABLE vibin.messages DROP COLUMN deleted_at;
      ALTER TABLE vibin.users ALTER COLUMN email SET NOT NULL,ALTER COLUMN password_hash SET NOT NULL;
      ALTER TABLE vibin.users DROP COLUMN deleted_at;`);
  }
}
