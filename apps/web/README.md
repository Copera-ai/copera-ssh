# @termio/web

Account portal: sign-in, account, devices, vaults, members and invitations.
It holds no vault keys and never sees decrypted data (plan §4.4): it never
calls a ✱ route, invitation accept/respond/reveal, member grant/pin, pairing
or key routes. Accepting an invitation and comparing its security code happen
in the Mac app.

Vite 8 + React 19 + react-router + TanStack Query (react-query-kit) +
zustand + Tailwind 4 + shadcn (new-york). The product name comes from
`brand/brand.json` through Vite `define` (`__BRAND__`); never hard-code it.

- `src/services/*`: the `Backend` interface (`backend.ts`) and its axios
  implementation; `src/queries/*`: react-query-kit hooks; keys in
  `src/lib/query-keys.ts`.
- Sessions (`src/lib/axios.ts`, `src/lib/refresh.ts`): the access token lives
  in memory, the refresh token is persisted (`src/stores/auth.store.ts`). One
  refresh in flight per tab; `409 REFRESH_RACE` retries with the newest
  token another tab stored; a refresh refused with 401 signs out.
- Live updates (`src/hooks/use-live-updates.ts`): `/sync/events` via
  EventSource refetches vaults and invitations on `membership` / `invite`.
- Sign-up is always reachable; the API answers `403 REGISTRATION_CLOSED`
  when `REGISTRATION_MODE=closed` (it does not publish the mode).

```sh
pnpm -F @termio/web dev     # :8080, proxies /api to :3000
pnpm -F @termio/web test    # vitest: refresh single-flight, REFRESH_RACE, error mapping
pnpm -F @termio/web build
```
