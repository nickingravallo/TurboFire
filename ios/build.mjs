import { build } from '../web/node_modules/vite/dist/node/index.js'
import { copyFile } from 'node:fs/promises'

const outDir = process.argv[2]
await build({
  configFile: false,
  publicDir: false,
  define: { 'process.env.NODE_ENV': '"production"' },
  build: {
    outDir,
    emptyOutDir: true,
    lib: { entry: 'entry.js', formats: ['iife'], name: 'TurboFire', fileName: () => 'app.js', cssFileName: 'app' },
  },
})
await copyFile('index.html', outDir + '/index.html')
