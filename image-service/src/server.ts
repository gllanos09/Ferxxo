import Fastify, { type FastifyInstance } from 'fastify';
import cors from '@fastify/cors';
import helmet from '@fastify/helmet';
import rateLimit from '@fastify/rate-limit';
import type { Config } from './config.js';

export async function buildServer(config: Config): Promise<FastifyInstance> {
  const app = Fastify({
    logger: {
      level: config.NODE_ENV === 'production' ? 'info' : 'debug',
      // Nunca registrar tokens ni cabeceras de autorización.
      redact: ['req.headers.authorization', 'req.headers.cookie'],
    },
    // Detrás de Cloudflare + Caddy: confiar en X-Forwarded-For para obtener la IP real.
    trustProxy: true,
    bodyLimit: 1024 * 1024,
  });

  await app.register(helmet, {
    crossOriginResourcePolicy: { policy: 'same-site' },
  });

  await app.register(cors, {
    origin: config.FRONTEND_ORIGIN,
    methods: ['GET', 'POST'],
    allowedHeaders: ['Authorization', 'Content-Type', 'X-Device-Key'],
    credentials: false,
  });

  // Límite global de respaldo. En el paso 4 se añade el límite por usuario para diapositivas.
  await app.register(rateLimit, {
    max: 120,
    timeWindow: '1 minute',
  });

  app.get('/health', async () => ({
    status: 'ok' as const,
    service: 'image-service',
    time: new Date().toISOString(),
  }));

  return app;
}
