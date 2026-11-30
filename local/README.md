# Local full stack (LOCAL DEVELOPMENT ONLY)

`local/compose.yaml` runs the whole IKIGAI ATLAS stack on a developer machine from the three sibling repositories.
It is the **local stage** of the three-stage model (local, test, prod; [ADR-0010](../docs/adr/0010-three-stages-local-test-prod.md))
and mirrors the Kubernetes routing, so "works through the edge locally" means "works through the Ingress in a
cluster". It is the only place with demo data.

```text
browser ──► edge (nginx:1.30-alpine, 127.0.0.1:8000)
              ├─ /api, /api/...             ──► backend  (atlas-microservices Dockerfile, :8080) ──► postgres (:5432)
              ├─ /actuator/health[/...]     ──► backend  (local-only, for smoke tests)
              └─ everything else            ──► frontend (atlas Dockerfile, nginx-unprivileged :8080)
```

## Services

| Service | Image / build | Host port | Notes |
|---|---|---|---|
| `postgres` | `postgres:18.6-alpine` | `127.0.0.1:${ATLAS_DB_PORT:-5432}` | db/user/password `atlas`/`atlas`/`atlas` — **local only**; named volume `postgres-data` |
| `backend` | build `../../atlas-microservices` → `atlas-backend:local` | not published | `SPRING_PROFILES_ACTIVE=local` (fixed), datasource via `SPRING_DATASOURCE_*`; development identity and demo data; waits for a healthy database |
| `frontend` | build `../../atlas` → `atlas-frontend:local` | not published | static SPA served by nginx-unprivileged |
| `edge` | `nginx:1.30-alpine` + `edge/nginx.conf` | `127.0.0.1:${ATLAS_EDGE_PORT:-8000}` | the only entry point; starts once backend and frontend are healthy |

All published ports bind to `127.0.0.1`, never to all interfaces.

### The backend runs the `local` stage

The backend container always runs with the Spring profile `local`:

- **Development identity:** requests without a token act as the local user (`urn:atlas:local` / `local-user`), so
  no identity provider is needed. The backend refuses to start with it in `test` or `prod`.
- **Demo data:** `ATLAS_DEMO_DATA_ENABLED` (default `true` here) makes the backend create one sample goal for the
  local user when the first API request registers that user. The backend refuses to start with demo data unless the
  profile is `local`, so demo data never reaches test or prod. The frontend has no mock or sample data of its own.
- **Datasource:** the image does not contain `spring-boot-docker-compose`, so the profile's Docker Compose setting
  has no effect in the container; the datasource comes from `SPRING_DATASOURCE_URL`, `SPRING_DATASOURCE_USERNAME` and
  `SPRING_DATASOURCE_PASSWORD` (the same variables a cluster provides from the `atlas-backend-db` Secret).
- Logs are human-readable (the deployed stages log JSON).

## Usage

Run everything from the `atlas-infra` repository root. `local/stack.sh` wraps Compose for the local stage:

```bash
local/stack.sh up        # build, start, wait until healthy, import the demo data and list the local user's goals
local/stack.sh status    # health of every service and the local user's goals
local/stack.sh logs      # follow the backend logs
local/stack.sh down      # stop, keep the database (and the demo data)
local/stack.sh reset     # stop and DELETE the database; the next `up` imports the demo data again
```

`up` checks that the backend runs with the `local` profile before it starts anything. The demo data is imported
once, when the local user is registered; an existing database keeps its data, so use `reset` to start over.

Plain Compose works too:

```bash
docker compose -f local/compose.yaml up --build -d     # build sibling images and start
docker compose -f local/compose.yaml ps                # health status of every service
docker compose -f local/compose.yaml logs -f backend   # follow logs of one service
curl -fsS http://127.0.0.1:8000/                       # frontend
curl -fsS http://127.0.0.1:8000/actuator/health        # backend health via the edge
docker compose -f local/compose.yaml down              # stop, keep the database volume
docker compose -f local/compose.yaml down -v           # stop and DELETE the local database volume
```

Connect to the database directly: `psql "postgresql://atlas:atlas@127.0.0.1:${ATLAS_DB_PORT:-5432}/atlas"`.

## Configuration

Copy `local/.env.example` to `local/.env` (git-ignored) to override:

| Variable | Default | Purpose |
|---|---|---|
| `ATLAS_EDGE_PORT` | `8000` | host port of the edge proxy |
| `ATLAS_DB_PORT` | `5432` | host port of PostgreSQL (use e.g. `5433` if `atlas-microservices/compose.yaml` or a native PostgreSQL already uses 5432) |
| `ATLAS_DEMO_DATA_ENABLED` | `true` | demo data for the local user; `false` gives an empty account (run `local/stack.sh reset` first if the user already exists). The backend profile is always `local` and cannot be changed here |
| `ATLAS_STACK_TIMEOUT` | `300` | seconds `local/stack.sh up` waits for the stack to become healthy |
| `ATLAS_BACKEND_DIR` | `../../atlas-microservices` | backend build context, relative to `local/` or absolute |
| `ATLAS_FRONTEND_DIR` | `../../atlas` | frontend build context, relative to `local/` or absolute |

## What the sibling repositories must provide

| | Backend (`atlas-microservices/Dockerfile`) | Frontend (`atlas/Dockerfile`) |
|---|---|---|
| Location | repository root | repository root |
| Runtime base | `eclipse-temurin:25-jre-noble` | `nginxinc/nginx-unprivileged:1.30-alpine` |
| Port | `8080` | `8080` |
| Health | `/actuator/health/{liveness,readiness}` | `GET /healthz` → 200 |
| User | numeric non-root UID/GID `10001` | image default `101` (nginx) |
| Filesystem | writes only to `/tmp` (read-only root FS in Kubernetes) | writes only to `/tmp` (and `/var/cache/nginx`) |
| Tools for health checks | `bash` (`/dev/tcp`; Temurin 25 images ship neither `curl` nor `wget`) | `curl` (present in the base image) |
| Behaviour | reads `SPRING_PROFILES_ACTIVE`, `SPRING_DATASOURCE_*` and `ATLAS_DEMO_DATA_ENABLED`; graceful shutdown on SIGTERM | SPA fallback to `index.html`; always calls the backend at `/api` (no mock data); no upstream proxying (the edge/Ingress routes `/api`) |

## Future: local identity provider (Phase 9)

Authentication is Phase 9. The deployed identity provider is Microsoft Entra External ID (owner decision of
2026-11-12, project-instruction §21 item 1). For offline full-stack auth work, an optional local Keycloak test IdP may
be added under a Compose profile (`docker compose --profile auth up`). A commented sketch is at the bottom of
`compose.yaml`; it is intentionally not active.

## Troubleshooting

See [docs/runbooks/local-development.md](../docs/runbooks/local-development.md).
