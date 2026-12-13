/// <reference types="vitest/config" />
import tailwindcss from '@tailwindcss/vite';
import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';

import path from 'node:path';
import brand from '../../brand/brand.json' with { type: 'json' };
import pkg from './package.json' with { type: 'json' };

const PORT = 8080;

/** Replaces %BRAND_NAME% in index.html, so no product name is hard-coded. */
function brandHtml(): Plugin {
  return {
    name: 'brand-html',
    transformIndexHtml: (html) => html.replaceAll('%BRAND_NAME%', brand.name),
  };
}

export default defineConfig({
  envDir: import.meta.dirname,
  publicDir: path.resolve(import.meta.dirname, 'public'),
  define: {
    __APP_VERSION__: JSON.stringify(pkg.version),
    // brand/brand.json is the single source of the display name and links.
    __BRAND__: JSON.stringify(brand),
  },
  build: {
    outDir: path.resolve(import.meta.dirname, 'build'),
    sourcemap: true,
    rolldownOptions: {
      output: {
        // Stable vendor chunks so app deploys don't bust their cache.
        codeSplitting: {
          groups: [
            {
              name: 'react',
              test: /node_modules[\\/](react|react-dom|scheduler)[\\/]/,
              priority: 40,
            },
            {
              name: 'router',
              test: /node_modules[\\/]react-router[\\/]/,
              priority: 30,
            },
            {
              name: 'data',
              test: /node_modules[\\/](@tanstack|react-query-kit|zustand|axios)[\\/]/,
              priority: 30,
            },
            {
              name: 'ui',
              test: /node_modules[\\/](radix-ui|@radix-ui|@floating-ui|lucide-react|sonner|class-variance-authority|clsx|tailwind-merge)[\\/]/,
              priority: 20,
            },
          ],
        },
      },
    },
  },
  plugins: [brandHtml(), tailwindcss(), react()],
  resolve: {
    alias: [
      {
        find: /^src\/(.+)/,
        replacement: path.resolve(import.meta.dirname, 'src/$1'),
      },
    ],
  },
  server: {
    port: PORT,
    host: true,
    proxy: {
      '/api': { target: 'http://localhost:3000', changeOrigin: true },
    },
  },
  preview: { port: PORT, host: true },
  test: {
    environment: 'node',
    include: ['src/**/*.test.ts'],
    setupFiles: ['src/test/setup.ts'],
  },
});
