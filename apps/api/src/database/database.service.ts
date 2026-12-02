import { Inject, Injectable, OnApplicationShutdown } from '@nestjs/common';
import { DataSource } from 'typeorm';
import { APP_CONFIG, AppConfig } from '../config/environment';
import { createDataSource, REQUIRED_MIGRATIONS } from './data-source';

export interface DependencyChecks {
  database: 'up' | 'down';
  postgis: 'up' | 'down' | 'unknown';
  migrations: 'up' | 'down' | 'unknown';
}

@Injectable()
export class DatabaseService implements OnApplicationShutdown {
  private readonly source: DataSource;
  private connecting?: Promise<DataSource>;
  private closing = false;

  constructor(@Inject(APP_CONFIG) config: AppConfig) {
    this.source = createDataSource(config);
  }

  async connection(): Promise<DataSource> {
    if (this.closing) throw new Error('Database is shutting down');
    if (this.source.isInitialized) return this.source;
    if (!this.connecting) {
      this.connecting = this.source.initialize().finally(() => { this.connecting = undefined; });
    }
    return this.connecting;
  }

  async check(): Promise<DependencyChecks> {
    const checks: DependencyChecks = { database: 'down', postgis: 'unknown', migrations: 'unknown' };
    try {
      const source = await this.connection();
      const [row] = await source.query(`
        SELECT EXISTS(SELECT 1 FROM pg_extension WHERE extname = 'postgis') AS postgis,
               to_regclass('public.vibin_migrations') IS NOT NULL AS migration_table,
               to_regnamespace('vibin') IS NOT NULL AS app_schema
      `) as { postgis: boolean; migration_table: boolean; app_schema: boolean }[];
      if (!row) return checks;
      checks.database = 'up';
      checks.postgis = row.postgis ? 'up' : 'down';
      checks.migrations = 'down';
      if (row.postgis) await source.query('SELECT public.PostGIS_Version()');
      if (row.migration_table && row.app_schema) {
        const rows = await source.query('SELECT name FROM public.vibin_migrations') as { name: string }[];
        const applied = new Set(rows.map((migration) => migration.name));
        checks.migrations = REQUIRED_MIGRATIONS.every((name) => applied.has(name)) ? 'up' : 'down';
      }
      return checks;
    } catch {
      // Never return SQL, connection credentials or driver errors in a public probe.
      return { database: 'down', postgis: 'unknown', migrations: 'unknown' };
    }
  }

  async onApplicationShutdown(): Promise<void> {
    this.closing = true;
    await this.connecting?.catch(() => undefined);
    if (this.source.isInitialized) await this.source.destroy();
  }
}
