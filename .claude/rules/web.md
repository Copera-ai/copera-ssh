---

paths:

- "apps/web/**"

---

# Web rules (apps/web)

- The portal holds **no keys**: never receive, derive or store MK, VK or
  item plaintext. It manages account, password, devices, vault list,
  members, roles and invitations only. Key actions happen in the macOS app.
- Product name and links come from `config.brand` (`__BRAND__`, injected by
  `vite.config.ts` from `brand/brand.json`). Never hard-code them.
- Data access: services in `src/services/*` + react-query-kit hooks in
  `src/queries/*`; routes lazy in `src/routes/elements.tsx`; state in
  zustand stores (`src/stores/*`). Forms: react-hook-form + zod.
- UI: shadcn (new-york) in `src/components/ui` (excluded from biome; add with
  the shadcn CLI or copy from norsumi). Icons: lucide only. Colors from the
  CSS variables in `src/app.css` (`docs/design.md`).
- Verify: `pnpm -F @termio/web build` and a real look in Chrome.
