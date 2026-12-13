# Deploying Termio

Production runs at `https://termio.christiancuri.dev`: prebuilt images from
Docker Hub on the owner's VPS, reached only through a Cloudflare Tunnel, next
to (and independent of) the other stacks on that host. The layout copies
norsumi's deploy.

## Topology

```
Cloudflare (TLS) ── Tunnel ──> cloudflared ──> caddy:80 ─┬─ /api/*  -> api:3000 (Fastify)
                                                         └─ else    -> web:8080 (SPA)
MongoDB: Atlas (norsumi's cluster), database `termio`. No database container.
```

Docker Compose project `termio` in `/opt/termio`. No host ports are
published. `/api/sync/events` (SSE) is proxied unbuffered
(`flush_interval -1`, no read/write timeout, no compression); the API sends
a ping every 25 s, under Cloudflare's 100 s idle timeout.

| File on the VPS   | Source                    | Who writes it                  |
| ----------------- | ------------------------- | ------------------------------ |
| `compose.prod.yml`| `deploy/compose.prod.yml` | CI (`infra` input) or by hand  |
| `Caddyfile`       | `deploy/Caddyfile`        | CI (`infra` input) or by hand  |
| `deploy.sh`       | `deploy/deploy.sh`        | CI (`infra` input) or by hand  |
| `api.env.example` | `deploy/api.env.example`  | CI (`infra` input) or by hand  |
| `.env`            | by hand                   | owner, once (mode 600)         |
| `api.env`         | from `api.env.example`    | owner, once (mode 600)         |
| `.tags`           | `deploy.sh`               | running tag per service        |

Where every credential lives (pointers only):
`~/workspace/memories/termio/index.md`.

## 1. Cloudflare Tunnel and DNS

In the Cloudflare account that owns the `christiancuri.dev` zone:

1. Zero Trust > Networks > Tunnels > Create a tunnel (Cloudflared), name
   `termio`. Skip the connector install step (the `cloudflared` container is
   the connector). Keep the token for step 3; do not paste it anywhere else.
2. Public hostname: `termio.christiancuri.dev`, service type `HTTP`, URL
   `caddy:80`. Cloudflare creates the proxied `CNAME` to
   `<tunnel-id>.cfargotunnel.com`. Remove any older record for `termio` first.
3. SSL/TLS > Edge Certificates: "Always Use HTTPS" is on for the zone. Caddy
   speaks plain HTTP inside the tunnel and sends HSTS.

## 2. MongoDB Atlas

On norsumi's cluster (host in the memory file):

1. Database Access > Add user `termio-prod`, password auth (Atlas
   "Autogenerate"), role `readWrite` on database `termio` only.
2. Network Access already allows the VPS IP for norsumi; confirm it is there.
3. The database `termio` is created on the first write. Transactions work on
   Atlas (replica set), which vault rotation and item batches need.

## 3. VPS directory and compose env

As root on the VPS (Docker Engine + compose plugin already installed, and
already logged in to Docker Hub for norsumi):

```bash
install -d -m 750 /opt/termio
cd /opt/termio
umask 077
# IMAGE_PREFIX = Docker Hub namespace (same as norsumi). Open the file in an
# editor and paste TUNNEL_TOKEN from step 1; never echo it.
printf 'IMAGE_PREFIX=<namespace>\nTUNNEL_TOKEN=\n' > .env
${EDITOR:-nano} .env
chmod 600 .env
```

Copy the tracked files once from a checkout (later the Deploy workflow's
`infra` input keeps them in sync):

```bash
scp deploy/compose.prod.yml deploy/Caddyfile deploy/deploy.sh \
  deploy/api.env.example <vps-user>@<vps>:/opt/termio/
```

## 4. API secrets (generated on the VPS, never printed)

```bash
cd /opt/termio
umask 077
cp api.env.example api.env
# Fresh prod secrets, written straight into the file (not shown on screen).
sed -i "s|^JWT_SECRET=.*|JWT_SECRET=$(openssl rand -hex 32)|" api.env
sed -i "s|^ARGON2_PEPPER=.*|ARGON2_PEPPER=$(openssl rand -hex 32)|" api.env
# MONGODB_URI: paste the Atlas connection string for termio-prod in an editor.
${EDITOR:-nano} api.env
chmod 600 api.env
grep -oE '^[A-Z0-9_]+=' api.env   # check: names only
```

Back up `ARGON2_PEPPER` and `JWT_SECRET` to 1Password item "termio prod env"
(vault Private). Losing `ARGON2_PEPPER` means nobody can sign in with their
password; `JWT_SECRET` loss only logs everyone out. The server stores only
sealed vault data: there is no server-side master key.

## 5. GitHub (repo `christiancuri/termio`)

Secrets (names; same values as norsumi's where noted):

| Secret                | Notes                                                        |
| --------------------- | ------------------------------------------------------------ |
| `DOCKERHUB_USERNAME`  | same Docker Hub account as norsumi                           |
| `DOCKERHUB_TOKEN`     | Docker Hub access token (read/write)                         |
| `DOCKERHUB_NAMESPACE` | same namespace as norsumi (optional, defaults to username)   |
| `VPS_HOST`            | VPS address                                                  |
| `VPS_USER`            | deploy user (same as norsumi)                                |
| `VPS_SSH_KEY`         | private CI deploy key (same key as norsumi)                  |
| `VPS_SSH_PORT`        | optional, default 22                                         |
| `VPS_KNOWN_HOSTS`     | optional `ssh-keyscan` line; otherwise trust-on-first-use    |

Variable `HEALTHCHECK_URL=https://termio.christiancuri.dev/api/health` once
DNS answers. Set secrets with `gh secret set NAME < file` or by pasting into
the prompt of `gh secret set NAME`, never with the value on the command line.

## 6. First deploy

Actions > Deploy > Run workflow with `api`, `web` and `infra` checked. It
runs CI, pushes `termio-{api,web}:latest` and `:<sha7>` (linux/amd64), syncs
`deploy/`, and runs `deploy.sh`, which pulls, waits for health, records the
tags in `.tags`, and restarts Caddy when the Caddyfile changed.

By hand on the VPS: `cd /opt/termio && API_TAG=latest WEB_TAG=latest ./deploy.sh`.

Check: `curl -fsS https://termio.christiancuri.dev/api/health` returns
`{"ok":true,...,"registrationOpen":false}`.

## 7. Bootstrap accounts (registration closed)

`REGISTRATION_MODE=closed` makes `POST /api/auth/register` refuse sign-ups.
Accounts are created with the API's create-user CLI inside the running
container; the password is read from the terminal (hidden, asked twice),
never from argv:

```bash
cd /opt/termio
docker compose -f compose.prod.yml exec api \
  node dist/cli/create-user.js --email <email> --name "<display name>"
```

Run it once per person. Each person then signs in on the macOS app, which
creates their keys and shows the recovery key once.

## 8. Rollback and operations

```bash
cd /opt/termio
cat .tags                          # what runs now
API_TAG=<older sha7> ./deploy.sh   # roll back the API only
WEB_TAG=<older sha7> ./deploy.sh   # roll back the portal only
./deploy.sh                        # re-apply config, same tags
docker compose -f compose.prod.yml logs -f api
```

Image tags are the short commit SHA; Docker Hub keeps every pushed tag.
`deploy.sh` prunes local images older than 72 h, so an older tag is pulled
again on rollback. A rollback across a data-model change needs a look at
the migration first.

## 9. Backups

- **Database:** Atlas cluster backups (tier-dependent) cover `termio` like
  norsumi. For an on-demand copy from a trusted machine:
  `mongodump --uri "$TERMIO_MONGODB_URI" --db termio --archive=termio-$(date +%F).gz --gzip`
  with the URI in an env var read from 1Password, not typed inline. The data
  is end-to-end encrypted; a dump is useless without the users' keys, but it
  still holds account emails and password hashes: store it encrypted.
- **Secrets:** 1Password item "termio prod env" (step 4).
- **Nothing else is stateful** on the VPS (Caddy volumes hold no certs: TLS
  is Cloudflare's).

## Owner-only actions

Tracked as files in `~/workspace/user-pending-actions/` (`2026-12-13--termio--*`):

1. Create the GitHub repo `christiancuri/termio`, push, and set the Actions
   secrets and variable (§5).
2. Create the Cloudflare Tunnel `termio` and its public hostname (§1).
3. Create the Atlas user `termio-prod` scoped to `termio` (§2).
4. Create `/opt/termio` with `.env` and `api.env` on the VPS (§3, §4) and back
   up the prod secrets to 1Password.
5. Give the go for the first deploy, then create the two accounts (§6, §7).
