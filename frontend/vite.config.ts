import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  build: {
    // Sin source maps en producción: no exponer el código fuente.
    sourcemap: false,
  },
});
