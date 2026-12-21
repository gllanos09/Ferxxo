import { env } from './env';

export interface HealthResponse {
  status: 'ok';
  service: string;
  time: string;
}

// Comprueba que el servicio de imágenes responde. Se ampliará en el paso 4 del plan.
export async function checkImageService(): Promise<HealthResponse> {
  const res = await fetch(`${env.imageServiceUrl}/health`);
  if (!res.ok) {
    throw new Error(`Servicio de imágenes respondió ${res.status}`);
  }
  return (await res.json()) as HealthResponse;
}
