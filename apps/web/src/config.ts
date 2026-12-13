export const config = {
  apiUrl: import.meta.env.VITE_API_URL || '/api',
  version: __APP_VERSION__,
  brand: __BRAND__,
} as const;
