import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { compression } from 'vite-plugin-compression2';

export default defineConfig(async ({ command, mode }) => ({
  cacheDir: `.build-output/vite-${command === 'serve' ? 'dev' : 'build'}`,
  plugins: [
    react(),
    compression({ algorithms: ['gzip', 'brotliCompress'], threshold: 1024 }),
    ...(command === 'build' && mode === 'analyze' ? [(await import('rollup-plugin-visualizer')).visualizer({
      filename: fileURLToPath(new URL('.build-output/bundle-analysis.html', import.meta.url)),
      gzipSize: true,
      brotliSize: true,
      open: false,
    })] : []),
  ],
  optimizeDeps: { include: ['react', 'react-dom/client', 'lucide-react', 'opencc-js/t2cn'] },
  server: {
    host: '127.0.0.1',
    watch: { ignored: ['**/dist/**', '**/.build-output/**', '**/.local/**'] },
  },
  build: {
    outDir: 'dist/public',
    emptyOutDir: true,
    rolldownOptions: {
      output: {
        codeSplitting: {
          groups: [
            { name: 'react-vendor', test: /node_modules[\\/](?:react|react-dom|scheduler)[\\/]/ },
            { name: 'lyric-converter', test: /node_modules[\\/]opencc-js[\\/]/ },
          ],
        },
      },
    },
  },
}));
