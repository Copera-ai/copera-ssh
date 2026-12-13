---

paths:

- "deploy/**"
- ".github/workflows/**"

---

# Infra and CI rules

- `deploy/compose.dev.yml` is local only: services bind to 127.0.0.1, no
  real secrets. Production (Phase 9) copies norsumi's `deploy/` (compose,
  Caddy, Cloudflare Tunnel, `deploy.sh`) into `/opt/termio` on the VPS.
- Secrets: `/opt/termio/api.env` (600) and GitHub Actions secrets; never echo
  them. Record every credential, database, domain or tunnel as a pointer in
  `~/workspace/memories/termio/index.md` (`infra-memory` skill) in the same
  task that creates or changes it.
- CI (`ci.yml`): install, lint, type-check, test, build for JS. macOS is
  verified locally. Validate workflow changes with `actionlint`, compose
  changes with `docker compose -f <file> config`, scripts with `shellcheck`.
- No deploys, pushes, DNS or tunnel changes without the owner's go.
