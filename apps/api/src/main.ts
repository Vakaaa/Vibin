import { createApp } from './app';
import { loadEnvironment } from './config/environment';

async function bootstrap(): Promise<void> {
  const config = loadEnvironment();
  const app = await createApp(config);
  await app.listen(config.port, config.host);
}

void bootstrap().catch(() => {
  // Avoid accidentally logging secrets from driver/configuration errors.
  console.error('Backend startup failed. Check environment configuration and port availability.');
  process.exitCode = 1;
});
