import { z } from 'zod';

const schema = z.object({
  NODE_ENV: z.enum(['development', 'production', 'test']).default('development'),
  PORT: z.coerce.number().int().positive().default(3000),
  HOST: z.string().default('0.0.0.0'),
  FRONTEND_ORIGIN: z.string().url(),
  SUPABASE_URL: z.string().url(),
  SUPABASE_SECRET_KEY: z.string().startsWith('sb_secret_', 'SUPABASE_SECRET_KEY debe empezar con sb_secret_'),
  WATERMARK_SECRET: z
    .string()
    .regex(/^[0-9a-f]{64}$/i, 'WATERMARK_SECRET debe tener 64 caracteres hexadecimales (32 bytes)'),
  DATA_DIR: z.string().default('./data'),
});

export type Config = z.infer<typeof schema>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const parsed = schema.safeParse(env);
  if (!parsed.success) {
    const issues = parsed.error.issues.map((i) => `  - ${i.path.join('.')}: ${i.message}`).join('\n');
    // Falla al arrancar: nunca levantar el servicio con configuración incompleta.
    throw new Error(`Configuración inválida del servicio de imágenes:\n${issues}`);
  }
  return parsed.data;
}
