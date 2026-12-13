---

paths:

- "apps/api/**"
- "packages/common/**"

---

# API rules (apps/api)

- Fastify 5 + fastify-decorators: new controllers must be added to the
  explicit list in `src/infra/server.ts`. Routes live under `/api/...`.
  Public routes set `config: { public: true }`; everything else goes through
  `src/hooks/auth.hook.ts` (fails closed).
- Layout: `src/modules/<x>/{x.controller,x.service,x.schemas,x.mapper}.ts`,
  services exported as `export * as XService`. Models in `src/models`.
- Validate every input with zod (`*.schemas.ts`); throw `HTTPError`
  subclasses from `src/infra/http-errors.ts`. Every non-2xx body is
  `{ statusCode, error, message }`.
- The server never sees plaintext vault data. It stores sealed blobs as
  opaque bytes and validates only size, format byte, membership, role and
  `baseRev`. Never log blobs, tokens, passwords or `X-Key-Proof`.
- Writes bump the vault's `changeSeq`; multi-document writes (rotation,
  batch) run in a Mongo transaction (replica set required, also in dev).
- Env goes through the zod schema in `src/infra/env.ts`; add the name (no
  value) to `.env.example`.
- Tests: unit tests colocated (`*.test.ts`), no network or DB. Integration
  tests are gated by `MONGODB_URI_TEST` and use `deploy/compose.dev.yml`.
