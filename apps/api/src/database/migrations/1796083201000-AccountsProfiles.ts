import { MigrationInterface, QueryRunner } from 'typeorm';

export class AccountsProfiles1796083201000 implements MigrationInterface {
  name = 'AccountsProfiles1796083201000';
  async up(q: QueryRunner): Promise<void> {
    await q.query(`
      CREATE TABLE vibin.users (
        id uuid PRIMARY KEY, email varchar(254) NOT NULL UNIQUE,
        password_hash text NOT NULL, email_verified_at timestamptz,
        created_at timestamptz NOT NULL DEFAULT now()
      );
      CREATE TABLE vibin.profiles (
        user_id uuid PRIMARY KEY REFERENCES vibin.users(id) ON DELETE CASCADE,
        display_name varchar(50) NOT NULL DEFAULT '', bio varchar(300) NOT NULL DEFAULT '',
        avatar_key text, updated_at timestamptz NOT NULL DEFAULT now()
      );
      CREATE TABLE vibin.interests (
        id uuid PRIMARY KEY, name varchar(100) NOT NULL, category varchar(20) NOT NULL,
        CHECK(category IN ('music','movies','books','hobbies')), UNIQUE(category,name)
      );
      CREATE TABLE vibin.user_interests (
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        interest_id uuid NOT NULL REFERENCES vibin.interests(id), PRIMARY KEY(user_id,interest_id)
      );
      CREATE TABLE vibin.auth_sessions (
        id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        access_hash text NOT NULL UNIQUE, refresh_hash text NOT NULL UNIQUE,
        access_expires_at timestamptz NOT NULL, refresh_expires_at timestamptz NOT NULL,
        revoked_at timestamptz, created_at timestamptz NOT NULL DEFAULT now()
      );
      CREATE INDEX auth_sessions_user_idx ON vibin.auth_sessions(user_id);
      CREATE TABLE vibin.used_refresh_tokens (
        token_hash text PRIMARY KEY, session_id uuid NOT NULL REFERENCES vibin.auth_sessions(id) ON DELETE CASCADE,
        expires_at timestamptz NOT NULL
      );
      CREATE TABLE vibin.email_challenges (
        user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        purpose text NOT NULL CHECK(purpose IN ('verify','reset')),
        code_hash text NOT NULL, attempts integer NOT NULL DEFAULT 0,
        expires_at timestamptz NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
        PRIMARY KEY(user_id,purpose)
      );
      CREATE TABLE vibin.auth_rate_limits (
        key text PRIMARY KEY, hits integer NOT NULL, expires_at timestamptz NOT NULL
      );
      CREATE TABLE vibin.mail_jobs (
        id uuid PRIMARY KEY, user_id uuid NOT NULL REFERENCES vibin.users(id) ON DELETE CASCADE,
        purpose text NOT NULL, payload text, status text NOT NULL DEFAULT 'pending',
        attempts integer NOT NULL DEFAULT 0, next_attempt_at timestamptz NOT NULL DEFAULT now(),
        lease_until timestamptz, expires_at timestamptz NOT NULL, created_at timestamptz NOT NULL DEFAULT now(),
        CHECK(status IN ('pending','processing','sent','failed','expired'))
      );
      CREATE INDEX mail_jobs_pending_idx ON vibin.mail_jobs(next_attempt_at) WHERE status IN ('pending','processing');
    `);
    const catalog = [
      ['Джаз','music'], ['Рок','music'], ['Хип-хоп','music'], ['Классическая музыка','music'],
      ['Фантастика','movies'], ['Комедии','movies'], ['Аниме','movies'], ['Документальное кино','movies'],
      ['Фэнтези','books'], ['Детективы','books'], ['Научная фантастика','books'], ['Нон-фикшн','books'],
      ['Настольные игры','hobbies'], ['Фотография','hobbies'], ['Походы','hobbies'], ['Программирование','hobbies'],
    ];
    for (const [index, item] of catalog.entries()) {
      await q.query('INSERT INTO vibin.interests(id,name,category) VALUES($1,$2,$3)',
        [`10000000-0000-4000-8000-${String(index + 1).padStart(12, '0')}`, item[0], item[1]]);
    }
  }
  async down(q: QueryRunner): Promise<void> {
    await q.query(`DROP TABLE vibin.mail_jobs, vibin.auth_rate_limits, vibin.email_challenges,
      vibin.used_refresh_tokens, vibin.auth_sessions, vibin.user_interests, vibin.interests,
      vibin.profiles, vibin.users`);
  }
}
