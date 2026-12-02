import { loadEnvironment } from '../config/environment';
import { createDataSource } from './data-source';

async function main(): Promise<void> {
  const action = process.argv[2];
  if (!['run', 'revert', 'status'].includes(action ?? '')) {
    throw new Error('Use run, revert or status');
  }
  const source = createDataSource(loadEnvironment());
  try {
    await source.initialize();
    if (action === 'run') {
      const applied = await source.runMigrations({ transaction: 'all' });
      console.log(JSON.stringify({ applied: applied.map((migration) => migration.name) }));
    } else if (action === 'revert') {
      await source.undoLastMigration({ transaction: 'all' });
      console.log('Last migration reverted. Shared PostGIS extension is preserved.');
    } else {
      console.log(JSON.stringify({ pending: await source.showMigrations() }));
    }
  } finally {
    if (source.isInitialized) await source.destroy();
  }
}

void main().catch(() => {
  console.error('Migration command failed. Check configuration, database availability and migration permissions.');
  process.exitCode = 1;
});
