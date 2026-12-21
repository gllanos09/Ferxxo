import { mkdir } from 'node:fs/promises';
import { loadConfig } from './config.js';
import { buildServer } from './server.js';

async function main(): Promise<void> {
  const config = loadConfig();
  await mkdir(config.DATA_DIR, { recursive: true });

  const app = await buildServer(config);

  const shutdown = async (signal: string) => {
    app.log.info({ signal }, 'Cerrando servicio');
    await app.close();
    process.exit(0);
  };
  process.on('SIGINT', () => void shutdown('SIGINT'));
  process.on('SIGTERM', () => void shutdown('SIGTERM'));

  await app.listen({ port: config.PORT, host: config.HOST });
}

main().catch((err: unknown) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
