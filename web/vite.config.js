import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';

const directory = (path) => fileURLToPath(new URL(path, import.meta.url));

export default defineConfig({
  build: {
    outDir: directory('../build/site/'),
    emptyOutDir: true,
  },
  server: {
    fs: { allow: [directory('./'), directory('../ranges/')] },
    proxy: { '/api': 'http://127.0.0.1:8000' },
  },
});
