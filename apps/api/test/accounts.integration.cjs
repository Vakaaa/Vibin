const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { mkdtemp, readdir, unlink, rmdir } = require('node:fs/promises');
const { join } = require('node:path');
const { tmpdir } = require('node:os');
const { Client } = require('pg');
const request = require('supertest');
const sharp = require('sharp');
require('dotenv').config({ quiet: true });
const { createApp } = require('../../../dist/app');
const { parseEnvironment } = require('../../../dist/config/environment');
const { createDataSource } = require('../../../dist/database/data-source');
const { DatabaseService } = require('../../../dist/database/database.service');
const { MailService } = require('../../../dist/accounts/mail.service');
const { RateLimitService } = require('../../../dist/accounts/rate-limit.service');

test('accounts and profiles on real PostgreSQL, SMTP and avatar storage', { timeout: 120000 }, async (t) => {
  assert.ok(process.env.TEST_DATABASE_URL, 'TEST_DATABASE_URL is required');
  const url = new URL(process.env.TEST_DATABASE_URL);
  assert.ok(['localhost','127.0.0.1','[::1]','db-test'].includes(url.hostname));
  assert.ok(url.pathname.endsWith('_test'));
  const name = `vibin_it_${randomUUID().replaceAll('-', '')}`;
  assert.match(name, /^vibin_it_[a-f0-9]{32}$/);
  const admin = new Client({ connectionString: url.toString() });
  const avatarDir = await mkdtemp(join(tmpdir(), 'vibin-avatars-'));
  const suffix = randomUUID();
  const a = `alice-${suffix}@example.test`, b = `bob-${suffix}@example.test`;
  const password = 'Vibin-test-password-2026';
  const mailIds = new Set();
  const mailpit = 'http://127.0.0.1:8025';
  let app, source, created = false, alice, bob, config;
  await admin.connect();
  try {
    assert.equal((await fetch(`${mailpit}/api/v1/messages`)).status, 200, 'Start local Mailpit first');
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`); created = true;
    url.pathname = `/${name}`;
    config = parseEnvironment({ NODE_ENV: 'test', DATABASE_URL: url.toString(),
      DATABASE_QUERY_TIMEOUT_MS: '15000', AVATAR_DIRECTORY: avatarDir });
    source = createDataSource(config); await source.initialize(); await source.runMigrations();
    app = await createApp(config, false); await app.init();
    const api = request(app.getHttpServer());
    const post = (path, body) => api.post(`/api/v1${path}`).send(body);
    const bearer = (session) => `Bearer ${session.accessToken}`;
    async function codeFor(email, purpose = 'verify') {
      // SMTP acknowledgement and Mailpit's searchable inbox are separate steps.
      // Wait for the observable delivery with a bounded deadline, not one read.
      let message;
      const deadline = Date.now() + 5000;
      do {
        await app.get(MailService).flush();
        const res = await fetch(`${mailpit}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`);
        const list = await res.json();
        message = list.messages.find((m) => purpose === 'verify' ? m.Subject.includes('подтвердите') : m.Subject.includes('восстановление'));
        if (message) break;
        await new Promise(resolve => setTimeout(resolve,100));
      } while (Date.now() < deadline);
      assert.ok(message, `Captured ${purpose} email should exist`);
      mailIds.add(message.ID);
      const full = await (await fetch(`${mailpit}/api/v1/message/${message.ID}`)).json();
      const match = /\b\d{8}\b/.exec(full.Text);
      assert.ok(match, 'Email contains an 8-digit code');
      return match[0];
    }

    await t.test('registration validates inputs, normalises email and keeps credentials private', async () => {
      await post('/auth/register', { email: a, password: 'short' }).expect(400);
      await post('/auth/register', { email: a, password, role: 'admin' }).expect(400);
      const res = await post('/auth/register', { email: ` ${a.toUpperCase()} `, password }).expect(202);
      assert.equal(res.body.accessToken, undefined);
      const [stored] = await source.query('SELECT * FROM vibin.users WHERE email=$1', [a]);
      assert.ok(stored.password_hash.startsWith('scrypt$32768$8$3$'));
      assert.notEqual(stored.password_hash, password);
      const [job] = await source.query('SELECT payload FROM vibin.mail_jobs WHERE user_id=$1', [stored.id]);
      assert.ok(job.payload && !job.payload.includes(a));
      const unverified = await post('/auth/login', { email: a, password }).expect(403);
      assert.equal(unverified.body.error.code, 'EMAIL_NOT_VERIFIED');
      await post('/auth/login', { email: a, password: 'wrong-password' }).expect(401);
    });

    await t.test('captured SMTP confirmation is one-time; duplicate registration cannot change password', async () => {
      const code = await codeFor(a);
      await post('/auth/register', { email: a, password: 'attacker-password-123' }).expect(202);
      await post('/auth/email/verify', { email: a, code, password }).expect(204);
      await post('/auth/email/verify', { email: a, code, password }).expect(400);
      alice = (await post('/auth/login', { email: a, password }).expect(200)).body;
      assert.equal(alice.profileComplete, false);
      await post('/auth/login', { email: a, password: 'attacker-password-123' }).expect(401);
      await post('/auth/register', { email: b, password }).expect(202);
      await post('/auth/email/verify', { email: b, code: await codeFor(b), password }).expect(204);
      bob = (await post('/auth/login', { email: b, password }).expect(200)).body;
      const [row] = await source.query('SELECT access_hash,refresh_hash FROM vibin.auth_sessions WHERE user_id=$1', [alice.userId]);
      assert.notEqual(row.access_hash, alice.accessToken); assert.notEqual(row.refresh_hash, alice.refreshToken);
    });

    await t.test('profile ownership, input validation and atomic interest replacement', async () => {
      await api.get('/api/v1/me').expect(401);
      await api.patch('/api/v1/me').set('Authorization', bearer(alice)).send({ userId: bob.userId, displayName: 'Intruder' }).expect(400);
      await api.patch('/api/v1/me').set('Authorization', bearer(alice)).send({ displayName: null }).expect(400);
      await api.patch('/api/v1/me').set('Authorization', bearer(alice)).send({ displayName: '   ' }).expect(400);
      const mine = await api.patch('/api/v1/me').set('Authorization', bearer(alice)).send({ displayName: ' Азиз ', bio: 'Джаз' }).expect(200);
      assert.equal(mine.body.displayName, 'Азиз'); assert.equal(mine.body.passwordHash, undefined); assert.equal(mine.body.email, undefined);
      const other = await api.get('/api/v1/me').set('Authorization', bearer(bob)).expect(200);
      assert.equal(other.body.displayName, '');
      const catalog = await api.get('/api/v1/interests?limit=2').set('Authorization', bearer(alice)).expect(200);
      assert.equal(catalog.body.items.length, 2); assert.ok(catalog.body.nextCursor);
      const next = await api.get('/api/v1/interests').query({ cursor: catalog.body.nextCursor, limit: 2 }).set('Authorization', bearer(alice)).expect(200);
      assert.notEqual(next.body.items[0].id, catalog.body.items[0].id);
      await api.get('/api/v1/interests').query({ cursor: catalog.body.nextCursor, category: 'books' }).set('Authorization', bearer(alice)).expect(400);
      await api.get('/api/v1/interests?limit=999').set('Authorization', bearer(alice)).expect(400);
      const ids = catalog.body.items.map((i) => i.id);
      const selected = await api.put('/api/v1/me/interests').set('Authorization', bearer(alice)).send({ interestIds: ids }).expect(200);
      assert.equal(selected.body.profileComplete, true);
      await api.put('/api/v1/me/interests').set('Authorization', bearer(alice)).send({ interestIds: [randomUUID()] }).expect(400);
      assert.equal((await api.get('/api/v1/me').set('Authorization', bearer(alice))).body.interests.length, 2);
      await api.put('/api/v1/me/interests').set('Authorization', bearer(alice)).send({ interestIds: [ids[0], ids[0]] }).expect(400);
    });

    await t.test('avatar is decoded, resized and stripped of metadata; old avatar is inaccessible', async () => {
      const picture = await sharp({ create: { width: 800, height: 600, channels: 3, background: 'purple' } }).jpeg().withMetadata().toBuffer();
      const upload = await api.post('/api/v1/me/avatar').set('Authorization', bearer(alice))
        .attach('file', picture, { filename: 'portrait.jpg', contentType: 'image/jpeg' }).expect(200);
      const path = new URL(upload.body.avatarUrl).pathname;
      const downloaded = await api.get(path).expect(200).expect('Content-Type', /image\/webp/);
      const metadata = await sharp(downloaded.body).metadata();
      assert.ok(metadata.width <= 512); assert.equal(metadata.exif, undefined);
      await api.post('/api/v1/me/avatar').set('Authorization', bearer(alice))
        .attach('file', Buffer.from('not-an-image'), { filename: 'bad.jpg', contentType: 'image/jpeg' }).expect(415);
      await api.post('/api/v1/me/avatar').set('Authorization', bearer(alice))
        .attach('file', Buffer.alloc(5 * 1024 * 1024 + 1), { filename: 'big.jpg', contentType: 'image/jpeg' }).expect(413);
      await api.delete('/api/v1/me/avatar').set('Authorization', bearer(alice)).expect(204);
      await api.get(path).expect(404);
      assert.equal((await api.get('/api/v1/me').set('Authorization', bearer(bob))).body.avatarUrl, null);
    });

    await t.test('refresh rotates tokens and replay revokes the session; logout revokes access', async () => {
      await source.query("UPDATE vibin.auth_sessions SET refresh_expires_at=now()+interval '1 minute' WHERE user_id=$1", [alice.userId]);
      const rotated = (await post('/auth/refresh', { refreshToken: alice.refreshToken }).expect(200)).body;
      assert.notEqual(rotated.refreshToken, alice.refreshToken);
      assert.ok(Date.parse(rotated.accessTokenExpiresAt) <= Date.parse(rotated.refreshTokenExpiresAt));
      await api.get('/api/v1/me').set('Authorization', bearer(alice)).expect(401);
      await api.get('/api/v1/me').set('Authorization', bearer(rotated)).expect(200);
      await post('/auth/refresh', { refreshToken: alice.refreshToken }).expect(401);
      await api.get('/api/v1/me').set('Authorization', bearer(rotated)).expect(401);
      alice = (await post('/auth/login', { email: a, password }).expect(200)).body;
      await api.post('/api/v1/auth/logout').set('Authorization', bearer(alice)).expect(204);
      await api.get('/api/v1/me').set('Authorization', bearer(alice)).expect(401);
      await post('/auth/refresh', { refreshToken: alice.refreshToken }).expect(401);
      alice = (await post('/auth/login', { email: a, password }).expect(200)).body;
    });

    await t.test('password reset email is generic, code expires and successful reset revokes sessions', async () => {
      const known = await post('/auth/password/forgot', { email: a }).expect(202);
      const unknown = await post('/auth/password/forgot', { email: `absent-${suffix}@example.test` }).expect(202);
      assert.deepEqual(known.body, unknown.body);
      const code = await codeFor(a, 'reset');
      await source.query("UPDATE vibin.email_challenges SET expires_at=now()-interval '1 second' WHERE user_id=$1 AND purpose='reset'", [alice.userId]);
      await post('/auth/password/reset', { email: a, code, newPassword: 'new-password-2026' }).expect(400);
      await source.query("UPDATE vibin.email_challenges SET expires_at=now()+interval '1 minute' WHERE user_id=$1 AND purpose='reset'", [alice.userId]);
      await post('/auth/password/reset', { email: a, code, newPassword: 'new-password-2026' }).expect(204);
      await post('/auth/password/reset', { email: a, code, newPassword: 'new-password-2026' }).expect(400);
      await api.get('/api/v1/me').set('Authorization', bearer(alice)).expect(401);
      await post('/auth/refresh', { refreshToken: alice.refreshToken }).expect(401);
      await post('/auth/login', { email: a, password }).expect(401);
      alice = (await post('/auth/login', { email: a, password: 'new-password-2026' }).expect(200)).body;
    });

    await t.test('five wrong code attempts remain committed and block even the correct code', async () => {
      const c = `attempts-${suffix}@example.test`;
      await post('/auth/register', { email: c, password }).expect(202);
      const realCode = await codeFor(c);
      const wrong = realCode === '00000000' ? '11111111' : '00000000';
      for (let i = 0; i < 5; i++) await post('/auth/email/verify', { email: c, code: wrong, password }).expect(400);
      await post('/auth/email/verify', { email: c, code: realCode, password }).expect(400);
      const [challenge] = await source.query("SELECT attempts FROM vibin.email_challenges c JOIN vibin.users u ON u.id=c.user_id WHERE u.email=$1", [c]);
      assert.equal(challenge.attempts, 5);
    });

    await t.test('rate limits survive service recreation and expose Retry-After', async () => {
      const limiter = app.get(RateLimitService);
      await limiter.consume('integration-limit', a, 1, 60);
      const recreated = new RateLimitService(app.get(DatabaseService), config);
      await assert.rejects(recreated.consume('integration-limit', a, 1, 60), (e) => e.getStatus() === 429);
      const email = `limited-${suffix}@example.test`;
      for (let i = 0; i < 3; i++) await post('/auth/password/forgot', { email }).expect(202);
      const limited = await post('/auth/password/forgot', { email }).expect(429);
      assert.ok(Number(limited.headers['retry-after']) > 0);
    });

    await t.test('mailbox owner replaces a pre-registered password when confirming email', async () => {
      const victim = `owner-${suffix}@example.test`;
      const attackerPassword = 'attacker-knows-this-password';
      await post('/auth/register', { email: victim, password: attackerPassword }).expect(202);
      const code = await codeFor(victim);
      await post('/auth/email/verify', { email: victim, code, password }).expect(204);
      await post('/auth/login', { email: victim, password: attackerPassword }).expect(401);
      await post('/auth/login', { email: victim, password }).expect(200);
      await post('/auth/register', { email: victim, password: attackerPassword }).expect(202);
      await post('/auth/login', { email: victim, password: attackerPassword }).expect(401);
    });

    await t.test('SMTP failure keeps an encrypted retryable job, then successful send clears its payload', async () => {
      const d = `retry-${suffix}@example.test`;
      await post('/auth/register', { email: d, password }).expect(202);
      const broken = new MailService(app.get(DatabaseService), { ...config, smtpPort: 1 });
      try { await broken.flush(); } finally { await broken.onApplicationShutdown(); }
      const [job] = await source.query('SELECT j.* FROM vibin.mail_jobs j JOIN vibin.users u ON u.id=j.user_id WHERE u.email=$1', [d]);
      assert.equal(job.status, 'pending'); assert.equal(job.attempts, 1); assert.ok(job.payload);
      await source.query('UPDATE vibin.mail_jobs SET next_attempt_at=now() WHERE id=$1', [job.id]);
      assert.ok(await codeFor(d));
      const [sent] = await source.query('SELECT status,payload FROM vibin.mail_jobs WHERE id=$1', [job.id]);
      assert.equal(sent.status, 'sent'); assert.equal(sent.payload, null);
    });
  } finally {
    await app?.close();
    if (source?.isInitialized) await source.destroy();
    if (created) await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);
    await admin.end();
    for (const file of await readdir(avatarDir)) await unlink(join(avatarDir, file));
    await rmdir(avatarDir);
    if (mailIds.size) await fetch(`${mailpit}/api/v1/messages`, {
      method: 'DELETE', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ IDs: [...mailIds] }),
    }).catch(() => undefined);
  }
});
