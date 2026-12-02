import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createApp, createOpenApi } from './app';
import { parseEnvironment } from './config/environment';

async function main(): Promise<void> {
  // Schema generation must work offline and never connect to a real database.
  const config = parseEnvironment({
    NODE_ENV: 'test', DATABASE_URL: 'postgresql://unused:unused@127.0.0.1:1/unused',
    DOCS_ENABLED: 'false',
  });
  const app = await createApp(config, false);
  try {
    await app.init();
    const schema=createOpenApi(app);
    if(process.argv.includes('--check')){
      const saved=JSON.parse(await readFile('docs/api/openapi.json','utf8'));
      if(JSON.stringify(saved)!==JSON.stringify(schema))throw new Error('OpenAPI differs; run npm run openapi:export');
      console.log('OpenAPI matches controllers and DTOs');
    }else{
      await mkdir('docs/api', { recursive: true });
      await writeFile('docs/api/openapi.json', `${JSON.stringify(schema, null, 2)}\n`);
      console.log('Exported docs/api/openapi.json');
    }
  } finally { await app.close(); }
}

void main().catch(() => { console.error('OpenAPI export failed'); process.exitCode = 1; });
