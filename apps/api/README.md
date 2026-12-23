# @termio/api

Fastify API for Copera SSH: accounts, devices, opaque key material, vaults,
membership and end-to-end encrypted item sync. The server never sees
plaintext vault data.

Contract: [`docs/api.md`](../../docs/api.md) and `packages/common`.

## Setup

```sh
cp .env.example .env   # fill in every value
docker compose -f ../../deploy/compose.dev.yml up -d   # local MongoDB replica set
pnpm install
pnpm -F @termio/api dev
```

## Scripts

| Script             | What it does                                                                                                                         |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| `dev`              | `tsc --watch` + `node --watch` on `dist/` (loads `.env`)                                                                             |
| `build`            | Compiles `src/` to `dist/` with `tsc -p tsconfig.build.json`                                                                         |
| `start`            | Runs `dist/main.js` (loads `.env` if present)                                                                                        |
| `type-check`       | `tsc --noEmit` over sources and tests                                                                                                |
| `test`             | Vitest unit tests (no network, no DB)                                                                                                |
| `test:integration` | Integration suite against a real replica set; skipped unless `MONGODB_URI_TEST` is set (random database per run, dropped afterwards) |
| `create-user`      | `-- --email a@b.c --name "A"`: creates an account when registration is closed; reads the password from stdin                         |
| `scenario`         | Two-user end-to-end scenario against a running API (`API_URL`, needs `REGISTRATION_MODE=open`)                                       |

```sh
MONGODB_URI_TEST="mongodb://127.0.0.1:27017/?replicaSet=rs0" pnpm -F @termio/api test:integration
```
