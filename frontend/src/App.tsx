import { useEffect, useState } from 'react';
import { checkImageService } from './lib/imageService';

type Status = 'checking' | 'ok' | 'error';

export default function App() {
  const [imageService, setImageService] = useState<Status>('checking');

  useEffect(() => {
    checkImageService()
      .then(() => setImageService('ok'))
      .catch(() => setImageService('error'));
  }, []);

  return (
    <main style={{ fontFamily: 'system-ui, sans-serif', padding: 24 }}>
      <h1>Plataforma de material — base</h1>
      <p>Servicio de imágenes: {imageService}</p>
      <p>Siguiente paso: autenticación por invitación (paso 2 del plan).</p>
    </main>
  );
}
