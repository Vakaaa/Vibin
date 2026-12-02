import 'reflect-metadata';
import { DataSource, DataSourceOptions } from 'typeorm';
import { AppConfig } from '../config/environment';
import { EnablePostgis1796083200000 } from './migrations/1796083200000-EnablePostgis';
import { AccountsProfiles1796083201000 } from './migrations/1796083201000-AccountsProfiles';
import { PresenceDiscovery1796083202000 } from './migrations/1796083202000-PresenceDiscovery';
import { Invitations1796083203000 } from './migrations/1796083203000-Invitations';
import { Chat1796083204000 } from './migrations/1796083204000-Chat';
import { Safety1796083205000 } from './migrations/1796083205000-Safety';
import { Notifications1796083206000 } from './migrations/1796083206000-Notifications';

export const MIGRATIONS = [EnablePostgis1796083200000, AccountsProfiles1796083201000, PresenceDiscovery1796083202000, Invitations1796083203000, Chat1796083204000, Safety1796083205000, Notifications1796083206000];
export const REQUIRED_MIGRATIONS = MIGRATIONS.map((migration) => new migration().name);

export function databaseOptions(config: AppConfig): DataSourceOptions {
  return {
    type: 'postgres', url: config.databaseUrl,
    ssl: config.databaseSsl ? { rejectUnauthorized: true } : false,
    schema: 'public', entities: [], migrations: MIGRATIONS,
    migrationsTableName: 'vibin_migrations', migrationsTransactionMode: 'all',
    synchronize: false, migrationsRun: false, installExtensions: false,
    logging: false,
    extra: {
      max: config.databasePoolMax,
      connectionTimeoutMillis: config.databaseConnectTimeoutMs,
      query_timeout: config.databaseQueryTimeoutMs,
      statement_timeout: config.databaseQueryTimeoutMs,
      idleTimeoutMillis: 10000,
      application_name: 'vibin-api',
    },
  };
}

export function createDataSource(config: AppConfig): DataSource {
  return new DataSource(databaseOptions(config));
}
