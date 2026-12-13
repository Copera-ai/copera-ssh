/// <reference types="vite/client" />

interface ImportMetaEnv {
  readonly VITE_API_URL?: string;
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}

declare const __APP_VERSION__: string;
/** brand/brand.json, injected by vite.config.ts. */
declare const __BRAND__: import('@termio/common').Brand;
