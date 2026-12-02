import { MigrationInterface, QueryRunner } from 'typeorm';

export class Chat1796083204000 implements MigrationInterface {
  name = 'Chat1796083204000';
  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      CREATE SEQUENCE vibin.chat_activity_seq;
      ALTER TABLE vibin.conversations
        ADD COLUMN last_sequence integer NOT NULL DEFAULT 0 CHECK(last_sequence>=0),
        ADD COLUMN activity_order bigint NOT NULL DEFAULT nextval('vibin.chat_activity_seq');
      ALTER TABLE vibin.conversation_members ADD COLUMN last_read_sequence integer NOT NULL DEFAULT 0 CHECK(last_read_sequence>=0);
      CREATE TABLE vibin.messages (
        id uuid NOT NULL UNIQUE,
        conversation_id uuid NOT NULL REFERENCES vibin.conversations(id) ON DELETE CASCADE,
        sender_user_id uuid NOT NULL,
        client_message_id uuid NOT NULL,
        sequence integer NOT NULL CHECK(sequence>0),
        text text NOT NULL CHECK(char_length(text) BETWEEN 1 AND 2000 AND text ~ '[^[:space:]]'),
        created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
        PRIMARY KEY(conversation_id,sequence),
        UNIQUE(conversation_id,sender_user_id,client_message_id),
        FOREIGN KEY(conversation_id,sender_user_id) REFERENCES vibin.conversation_members(conversation_id,user_id) ON DELETE CASCADE
      );
      CREATE INDEX messages_unread_idx ON vibin.messages(conversation_id,sender_user_id,sequence);
      CREATE INDEX conversations_activity_idx ON vibin.conversations(activity_order DESC);
    `);
  }
  async down(q: QueryRunner): Promise<void> {
    await q.query(`DROP TABLE vibin.messages;
      DROP INDEX vibin.conversations_activity_idx;
      ALTER TABLE vibin.conversation_members DROP COLUMN last_read_sequence;
      ALTER TABLE vibin.conversations DROP COLUMN last_sequence,DROP COLUMN activity_order;
      DROP SEQUENCE vibin.chat_activity_seq;`);
  }
}
