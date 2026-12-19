import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// Der Build landet direkt im Backend (app/static), damit FastAPI die SPA unter "/" ausliefert.
// `base: './'` hält die Assets relativ – läuft auch im Tor Browser und unter Unterpfaden.
export default defineConfig({
  base: './',
  plugins: [react()],
  build: {
    outDir: '../app/static',
    emptyOutDir: true,
    target: 'es2020',
  },
  server: {
    proxy: {
      '/api': 'http://127.0.0.1:8484',
      '/health': 'http://127.0.0.1:8484',
    },
  },
});
