const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const request = require('supertest');
const { createApp } = require('../../../dist/app');
const { parseEnvironment } = require('../../../dist/config/environment');

let app;
let server;
before(async () => {
  app = await createApp(parseEnvironment({
    NODE_ENV: 'test', DATABASE_URL: 'postgresql://test:should-not-leak@127.0.0.1:1/missing',
    DATABASE_CONNECT_TIMEOUT_MS: '500', DATABASE_QUERY_TIMEOUT_MS: '500',
    CORS_ORIGINS: 'https://client.example',
  }), false);
  await app.init();
  server = app.getHttpServer();
});
after(async () => { await app?.close(); });

test('liveness works without PostgreSQL and carries a server-generated request ID', async () => {
  const res = await request(server).get('/health/live').set('X-Request-Id', 'client-untrusted-value').expect(200);
  assert.deepEqual(res.body, { status: 'ok' });
  assert.match(res.headers['x-request-id'], /^[0-9a-f-]{36}$/);
  assert.equal(res.headers['cache-control'], 'no-store');
  assert.equal(res.headers['x-content-type-options'], 'nosniff');
  assert.equal(res.headers['x-powered-by'], undefined);
});

test('readiness returns bounded, sanitised 503 while DB is unreachable', async () => {
  const start = Date.now();
  const res = await request(server).get('/health/ready').expect(503);
  assert.ok(Date.now() - start < 5000);
  assert.equal(res.body.error.code, 'SERVICE_UNAVAILABLE');
  assert.equal(res.body.error.requestId, res.headers['x-request-id']);
  assert.deepEqual(res.body.error.details.checks, { database: 'down', postgis: 'unknown', migrations: 'unknown' });
  assert.doesNotMatch(JSON.stringify(res.body), /should-not-leak|ECONNREFUSED|SELECT/);
  await request(server).get('/health/live').expect(200);
});

test('unknown routes use the error envelope without echoing query secrets', async () => {
  const res = await request(server).get('/api/v1/not-implemented?token=secret-value').expect(404);
  assert.equal(res.body.error.code, 'RESOURCE_NOT_FOUND');
  assert.equal(res.body.error.requestId, res.headers['x-request-id']);
  assert.doesNotMatch(JSON.stringify(res.body), /secret-value/);
});

test('OpenAPI exposes devices, safety and chat; Swagger assets are served', async () => {
  const res = await request(server).get('/openapi.json').expect(200);
  assert.ok(res.body.paths['/api/v1/auth/register']);
  assert.ok(res.body.paths['/api/v1/me']);
  assert.ok(res.body.paths['/api/v1/discovery']);
  assert.ok(res.body.paths['/api/v1/me/availability'].post.parameters.some(p => p.name === 'Idempotency-Key' && p.required));
  assert.ok(res.body.paths['/api/v1/invitations']);
  assert.ok(res.body.paths['/api/v1/invitations/{invitationId}/accept']);
  assert.ok(res.body.paths['/api/v1/conversations']);
  assert.ok(res.body.paths['/api/v1/conversations/{conversationId}/messages'].post.responses['200']);
  assert.ok(res.body.paths['/api/v1/reports']);
  assert.ok(res.body.paths['/api/v1/me'].delete);
  assert.ok(res.body.paths['/api/v1/me/devices/{installationId}'].put);
  assert.ok(res.body.paths['/api/v1/me/devices/{installationId}'].delete);
  assert.ok(res.body.paths['/health/ready'].get.responses['503']);
  assert.ok(res.body.components.schemas.ReadyResponseDto);
  await request(server).get('/docs/').expect(200).expect('Content-Type', /html/);
  await request(server).get('/docs/swagger-ui-init.js').expect(200);
});

test('only allowlisted browser origins receive CORS headers', async () => {
  const allowed = await request(server).get('/health/live').set('Origin', 'https://client.example').expect(200);
  assert.equal(allowed.headers['access-control-allow-origin'], 'https://client.example');
  const denied = await request(server).get('/health/live').set('Origin', 'https://untrusted.example').expect(200);
  assert.equal(denied.headers['access-control-allow-origin'], undefined);
});

test('invalid and oversized JSON produce safe 400 and 413 responses', async () => {
  const invalid = await request(server).post('/api/v1/missing').set('Content-Type', 'application/json').send('{"token":"secret-value",').expect(400);
  assert.equal(invalid.body.error.code, 'VALIDATION_ERROR');
  assert.doesNotMatch(JSON.stringify(invalid.body), /secret-value/);
  const oversized = await request(server).post('/api/v1/missing').send({ value: 'x'.repeat(70000) }).expect(413);
  assert.equal(oversized.body.error.code, 'PAYLOAD_TOO_LARGE');
});

test('production disables both documentation routes', async () => {
  const prod = await createApp(parseEnvironment({
    NODE_ENV: 'production', DATABASE_URL: 'postgresql://test:test@127.0.0.1:1/missing',
    AUTH_SECRET: 'test-production-secret-not-for-real-use-12345678', MAIL_WORKER_ENABLED: 'false',
  }), false);
  try {
    await prod.init();
    await request(prod.getHttpServer()).get('/docs').expect(404);
    await request(prod.getHttpServer()).get('/openapi.json').expect(404);
    await request(prod.getHttpServer()).get('/health/live').expect(200);
  } finally { await prod.close(); }
});
