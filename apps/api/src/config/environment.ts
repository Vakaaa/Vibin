import { config as loadDotenv } from 'dotenv';

export const APP_CONFIG = Symbol('APP_CONFIG');

export interface AppConfig {
  nodeEnv: 'development' | 'test' | 'production';
  host: string;
  port: number;
  docsEnabled: boolean;
  corsOrigins: string[];
  databaseUrl: string;
  databaseSsl: boolean;
  databaseConnectTimeoutMs: number;
  databaseQueryTimeoutMs: number;
  databasePoolMax: number;
  authSecret: string;
  smtpHost: string;
  smtpPort: number;
  smtpSecure: boolean;
  smtpUser?: string;
  smtpPassword?: string;
  mailFrom: string;
  mailWorkerEnabled: boolean;
  avatarDirectory: string;
  publicBaseUrl: string;
  pushProvider: 'local'|'disabled'|'fcm';
  notificationWorkerEnabled: boolean;
  fcmServiceAccountFile?: string;
}

function integer(env: NodeJS.ProcessEnv, key: string, fallback: number, min: number, max: number): number {
  const input = env[key] ?? String(fallback);
  const value = Number(input);
  if (!/^\d+$/.test(input) || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new Error(`${key} must be an integer from ${min} to ${max}`);
  }
  return value;
}

function boolean(env: NodeJS.ProcessEnv, key: string, fallback: boolean): boolean {
  const value = env[key];
  if (value === undefined) return fallback;
  if (value === 'true') return true;
  if (value === 'false') return false;
  throw new Error(`${key} must be true or false`);
}

export function parseEnvironment(env: NodeJS.ProcessEnv): AppConfig {
  const nodeEnv = env.NODE_ENV ?? 'development';
  if (!['development', 'test', 'production'].includes(nodeEnv)) {
    throw new Error('NODE_ENV must be development, test or production');
  }
  const databaseUrl = env.DATABASE_URL;
  if (!databaseUrl) throw new Error('DATABASE_URL is required');
  try {
    const url = new URL(databaseUrl);
    if (!['postgres:', 'postgresql:'].includes(url.protocol) || !url.hostname || url.pathname.length < 2) {
      throw new Error();
    }
    // TLS must be explicit and verified; URL options must not override it.
    if ([...url.searchParams.keys()].some((key) => key.toLowerCase().startsWith('ssl'))) {
      throw new Error();
    }
  } catch {
    throw new Error('DATABASE_URL must be a PostgreSQL URL with database name and no SSL query options');
  }
  const corsOrigins = (env.CORS_ORIGINS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  for (const origin of corsOrigins) {
    try {
      const url = new URL(origin);
      if (!['http:', 'https:'].includes(url.protocol) || url.origin !== origin || url.username || url.password) {
        throw new Error();
      }
    } catch {
      throw new Error('CORS_ORIGINS must contain comma-separated HTTP origins without paths or wildcards');
    }
  }
  const host = env.HOST ?? '127.0.0.1';
  if (!host.trim()) throw new Error('HOST cannot be empty');
  const docsEnabled = boolean(env, 'DOCS_ENABLED', nodeEnv !== 'production');
  if (nodeEnv === 'production' && docsEnabled) {
    throw new Error('DOCS_ENABLED must be false in production until authenticated documentation is implemented');
  }
  const authSecret = env.AUTH_SECRET ?? 'local-development-only-change-before-deploy-2026';
  if (nodeEnv === 'production' && (!env.AUTH_SECRET || authSecret.length < 32 || authSecret.startsWith('local-development'))) {
    throw new Error('Production requires a unique AUTH_SECRET of at least 32 characters');
  }
  const publicBaseUrl = env.PUBLIC_BASE_URL ?? 'http://127.0.0.1:3000';
  try {
    const url = new URL(publicBaseUrl);
    if (!['http:', 'https:'].includes(url.protocol) || url.origin !== publicBaseUrl) throw new Error();
  } catch { throw new Error('PUBLIC_BASE_URL must be an HTTP origin'); }
  const pushProvider=env.PUSH_PROVIDER??(nodeEnv==='production'?'disabled':'local');
  if(!['local','disabled','fcm'].includes(pushProvider))throw new Error('PUSH_PROVIDER must be local, disabled or fcm');
  if(nodeEnv==='production' && pushProvider==='local')throw new Error('Local push simulation is forbidden in production');
  if(pushProvider==='fcm' && !env.FCM_SERVICE_ACCOUNT_FILE?.trim())throw new Error('FCM_SERVICE_ACCOUNT_FILE is required for FCM');
  return {
    nodeEnv: nodeEnv as AppConfig['nodeEnv'], host,
    port: integer(env, 'PORT', 3000, 1, 65535), docsEnabled, corsOrigins,
    databaseUrl,
    databaseSsl: boolean(env, 'DATABASE_SSL', false),
    databaseConnectTimeoutMs: integer(env, 'DATABASE_CONNECT_TIMEOUT_MS', 2000, 100, 30000),
    databaseQueryTimeoutMs: integer(env, 'DATABASE_QUERY_TIMEOUT_MS', 2000, 100, 30000),
    databasePoolMax: integer(env, 'DATABASE_POOL_MAX', 10, 1, 50),
    authSecret, publicBaseUrl,
    pushProvider:pushProvider as AppConfig['pushProvider'],fcmServiceAccountFile:env.FCM_SERVICE_ACCOUNT_FILE,
    notificationWorkerEnabled:boolean(env,'NOTIFICATION_WORKER_ENABLED',nodeEnv!=='test'),
    smtpHost: env.SMTP_HOST ?? '127.0.0.1',
    smtpPort: integer(env, 'SMTP_PORT', 1025, 1, 65535),
    smtpSecure: boolean(env, 'SMTP_SECURE', false),
    smtpUser: env.SMTP_USER, smtpPassword: env.SMTP_PASSWORD,
    mailFrom: env.MAIL_FROM ?? 'Vibin <noreply@vibin.local>',
    mailWorkerEnabled: boolean(env, 'MAIL_WORKER_ENABLED', nodeEnv !== 'test'),
    avatarDirectory: env.AVATAR_DIRECTORY ?? '.data/avatars',
  };
}

export function loadEnvironment(): AppConfig {
  loadDotenv({ quiet: true });
  return parseEnvironment(process.env);
}
