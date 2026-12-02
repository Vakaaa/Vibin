const { test } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { Client } = require('pg');
const request = require('supertest');
require('dotenv').config({ quiet: true });
const { createApp } = require('../../../dist/app');
const { parseEnvironment } = require('../../../dist/config/environment');
const { createDataSource } = require('../../../dist/database/data-source');

test('real PostGIS: fresh DB, migration, repeat, spatial query, rollback and recovery', { timeout: 60000 }, async () => {
  const target = process.env.TEST_DATABASE_URL;
  assert.ok(target, 'Set TEST_DATABASE_URL to the dedicated local db-test service');
  const url = new URL(target);
  assert.ok(['localhost', '127.0.0.1', '[::1]', 'db-test'].includes(url.hostname), 'Tests require a local database');
  assert.ok(url.pathname.endsWith('_test'), 'Test admin database name must end in _test');
  const name = `vibin_it_${randomUUID().replaceAll('-', '')}`;
  assert.match(name, /^vibin_it_[a-f0-9]{32}$/);
  const admin = new Client({ connectionString: target, connectionTimeoutMillis: 3000 });
  let app;
  let source;
  let created = false;
  await admin.connect();
  try {
    // Only this fresh, uniquely named DB is mutated/dropped; never the configured database.
    await admin.query(`CREATE DATABASE "${name}" TEMPLATE template0`);
    created = true;
    url.pathname = `/${name}`;
    const config = parseEnvironment({ NODE_ENV: 'test', DATABASE_URL: url.toString(), DATABASE_QUERY_TIMEOUT_MS: '15000' });
    app = await createApp(config, false);
    await app.init();
    const server = app.getHttpServer();
    const before = await request(server).get('/health/ready').expect(503);
    assert.deepEqual(before.body.error.details.checks, { database: 'up', postgis: 'down', migrations: 'down' });
    // A read-only health probe must not create the migration ledger.
    source = createDataSource(config);
    await source.initialize();
    const [ledger] = await source.query("SELECT to_regclass('public.vibin_migrations') AS name");
    assert.equal(ledger.name, null);
    const migrations = await source.runMigrations({ transaction: 'all' });
    assert.equal(migrations.length, 7);
    assert.deepEqual(await source.runMigrations({ transaction: 'all' }), []);
    const ready = await request(server).get('/health/ready').expect(200);
    assert.deepEqual(ready.body, { status: 'ok', checks: { database: 'up', postgis: 'up', migrations: 'up' } });
    const [spatial] = await source.query(`
      SELECT ST_DWithin(
        ST_SetSRID(ST_MakePoint(69.2401, 41.2995),4326)::geography,
        ST_SetSRID(ST_MakePoint(69.2402, 41.2995),4326)::geography, 100) AS nearby,
      ST_DWithin(
        ST_SetSRID(ST_MakePoint(69.2401, 41.2995),4326)::geography,
        ST_SetSRID(ST_MakePoint(69.2501, 41.2995),4326)::geography, 100) AS distant
    `);
    assert.deepEqual(spatial, { nearby: true, distant: false });
    await source.undoLastMigration({ transaction: 'all' });
    const rolledBack = await request(server).get('/health/ready').expect(503);
    assert.equal(rolledBack.body.error.details.checks.migrations, 'down');
    assert.equal(rolledBack.body.error.details.checks.postgis, 'up');
    await source.undoLastMigration({ transaction: 'all' });
    // The spatial table has been rolled back; PostGIS now has no dependent columns.
    await source.undoLastMigration({ transaction: 'all' });
    await source.undoLastMigration({ transaction: 'all' });
    await source.undoLastMigration({ transaction: 'all' });
    await source.query('DROP EXTENSION postgis');
    const missingExtension = await request(server).get('/health/ready').expect(503);
    assert.equal(missingExtension.body.error.details.checks.postgis, 'down');
    await source.query('CREATE EXTENSION postgis WITH SCHEMA public');
    await source.runMigrations({ transaction: 'all' });
    await request(server).get('/health/ready').expect(200);
  } finally {
    await app?.close();
    if (source?.isInitialized) await source.destroy();
    if (created) await admin.query(`DROP DATABASE "${name}" WITH (FORCE)`);
    await admin.end();
  }
});
