const { test } = require('node:test');
const assert = require('node:assert/strict');
const { parseEnvironment } = require('../../../dist/config/environment');

const base = { DATABASE_URL: 'postgresql://user:secret@127.0.0.1:5432/vibin', AUTH_SECRET: 'test-production-secret-not-for-real-use-12345678' };

test('configuration defaults are local and production disables docs', () => {
  const config = parseEnvironment(base);
  assert.equal(config.host, '127.0.0.1');
  assert.equal(config.port, 3000);
  assert.equal(config.docsEnabled, true);
  assert.deepEqual(config.corsOrigins, []);
  assert.equal(parseEnvironment({ ...base, NODE_ENV: 'production' }).docsEnabled, false);
  assert.throws(() => parseEnvironment({ ...base, NODE_ENV: 'production', DOCS_ENABLED: 'true' }));
});

test('configuration rejects ambiguous booleans, numbers and unsafe database URLs', () => {
  for (const invalid of [
    { DATABASE_URL: undefined }, { DATABASE_URL: 'https://user:secret@example.com/db' },
    { DATABASE_URL: 'postgresql://user:secret@localhost' },
    { DATABASE_URL: `${base.DATABASE_URL}?sslmode=no-verify` },
    { PORT: '3000abc' }, { PORT: '0' }, { PORT: '65536' },
    { DATABASE_POOL_MAX: '1000' }, { DATABASE_QUERY_TIMEOUT_MS: '0' },
    { DOCS_ENABLED: 'yes' }, { DATABASE_SSL: '0' }, { NODE_ENV: 'staging' },
  ]) {
    assert.throws(() => parseEnvironment({ ...base, ...invalid }));
  }
});

test('configuration accepts explicit origins and rejects wildcards or URL credentials', () => {
  assert.deepEqual(parseEnvironment({ ...base, CORS_ORIGINS: 'https://vibin.example,http://localhost:8080' }).corsOrigins,
    ['https://vibin.example', 'http://localhost:8080']);
  for (const origin of ['*', 'https://example.com/path', 'https://user:secret@example.com', 'null']) {
    assert.throws(() => parseEnvironment({ ...base, CORS_ORIGINS: origin }));
  }
});
