# atlas-infra

Infrastructure and GitOps repository for **IKIGAI ATLAS**. It holds the Kubernetes manifests (Kustomize), the Argo CD
project and application definitions, the local full-stack Docker Compose setup, validation scripts and CI, and the
infrastructure plan, cost comparison, runbooks and ADRs.

> **Status: Phase 0 planning + Phase 1 foundations.** Nothing in this repository is applied to a cluster yet.
> The Kubernetes platform (k3s on a VM vs AKS), the Azure region and subscription type, database hosting and
> secret management are open decisions. See [docs/adr/](docs/adr/README.md) and
> [docs/plan/PLAN-INFRASTRUCTURE-CICD.md](docs/plan/PLAN-INFRASTRUCTURE-CICD.md); phase order and gates are in
> [docs/implementation/roadmap.md](docs/implementation/roadmap.md).

## Repository map

| Repository | Purpose | Image |
|---|---|---|
| [`atlas`](https://github.com/hsnrzv/atlas) | Angular frontend (+ Capacitor mobile later), design package, cross-repo docs and roadmap | `ghcr.io/hsnrzv/atlas-frontend` |
| [`atlas-microservices`](https://github.com/hsnrzv/atlas-microservices) | Spring Boot backend (a modular monolith despite the historical repo name) | `ghcr.io/hsnrzv/atlas-backend` |
| **`atlas-infra`** (this repo) | Local full stack, Kubernetes/GitOps manifests, Argo CD, infra CI, infra docs | — |

The local full stack expects all three repositories to be checked out side by side:

```text
project-atlas/
  atlas/                 # frontend (Dockerfile at repo root)
  atlas-microservices/   # backend  (Dockerfile at repo root)
  atlas-infra/           # this repo
```

## Prerequisites

| Tool | Used for | Notes |
|---|---|---|
| Docker Engine / Docker Desktop with Compose v2 | local full stack | `docker compose version` |
| `kubectl` (bundled Kustomize) **or** standalone `kustomize` | rendering overlays | any recent kubectl; CI pins v1.37.2 |
| `kubeconform` (optional locally) | schema validation | CI pins v0.8.0 with checksum; skipped locally with a warning if missing |
| `shellcheck`, `yamllint` (optional locally) | linting | CI pins shellcheck v0.11.0 and yamllint 1.38.0 |

No cloud CLI, credentials or cluster access are needed for anything in this repository today.

## Quick start: local full stack

```bash
# from the atlas-infra repository root
docker compose -f local/compose.yaml up --build -d
open http://127.0.0.1:8000/                    # frontend through the edge proxy
curl -fsS http://127.0.0.1:8000/actuator/health # backend health through the edge proxy
docker compose -f local/compose.yaml down       # stop (add -v to also delete the database volume)
```

The stack is PostgreSQL 18 + backend + frontend + an `edge` nginx that routes `/api/` to the backend and `/` to the
frontend, mirroring the Kubernetes Ingress. Everything binds to `127.0.0.1` only. Details, ports and troubleshooting:
[local/README.md](local/README.md) and [docs/runbooks/local-development.md](docs/runbooks/local-development.md).

## Validation commands

```bash
scripts/validate.sh                                  # render every overlay, image policy, kubeconform (if installed)
REQUIRE_KUBECONFORM=1 scripts/validate.sh            # what CI runs: fail if kubeconform is missing
kubectl kustomize environments/test                  # inspect one rendered environment
docker compose -f local/compose.yaml config -q       # validate the compose file
yamllint --strict -c .yamllint.yaml .                # YAML style (CI)
shellcheck scripts/*.sh local/*.sh bootstrap/*.sh apps/*/base/*.sh   # shell lint (CI)
```

`scripts/validate.sh` fails on: render errors, images without an explicit tag, any `latest` tag, prod images that are
not digest-pinned (the explicit placeholder `0.0.0-unreleased` is tolerated until the first release), any rendered
`Secret`, and schema violations. See [policies/README.md](policies/README.md).

## Structure

```text
apps/
  backend/base/            Deployment, Service, ServiceAccount, NetworkPolicies, ConfigMap generator
  frontend/base/           Deployment, Service, NetworkPolicies
  ingress/base/            Ingress: /api -> atlas-backend, / -> atlas-frontend, TLS secret `atlas-tls`
  namespace-baseline/base/ default-deny ingress NetworkPolicy for every environment namespace
  postgres/base/           test only (ADR-0012): PostgreSQL StatefulSet, Service, NetworkPolicies
  smoke-test/base/         Argo CD PostSync smoke-test Job + script + NetworkPolicies (test; INF-4.3)
environments/
  test/ prod/              overlays: Namespace (Pod Security `restricted`), replicas, resources, host, image pins;
                           test also: SecretStore + ExternalSecrets (Key Vault via ESO)
argocd/
  projects/atlas-<stage>.yaml  AppProject per cluster: this repo only, one namespace, whitelisted kinds
  applications/            atlas-test (automated sync) and atlas-prod (manual sync)
bootstrap/install.sh       pinned k3s, Argo CD, cert-manager, ESO install on a stage VM (docs/runbooks/cluster-bootstrap.md)
local/                     Docker Compose full stack (local stage, demo data) + edge nginx config + stack.sh
policies/                  policy checks (what is enforced now, what is planned)
scripts/validate.sh        render + validate all overlays
scripts/promote.sh         copy tag + digest test → prod for the promotion PR (docs/runbooks/promotion.md)
scripts/test-token.sh      access token of the test e2e client (backend R-2; docs/runbooks/azure-environments.md)
docs/
  plan/                    PLAN-INFRASTRUCTURE-CICD.md
  architecture/            COST-COMPARISON.md
  runbooks/                operational runbooks
  adr/                     architecture decision records
```

Prod PostgreSQL is a managed service (Azure Database for PostgreSQL Flexible Server,
[ADR-0004](docs/adr/0004-database-hosting.md)). `apps/postgres/` exists for **test only**
([ADR-0012](docs/adr/0012-self-managed-postgresql-for-test.md)): disposable data, no backups; `environments/prod` must
never include it.

## Stages

There are three stages ([ADR-0010](docs/adr/0010-three-stages-local-test-prod.md)). Test and prod are separate Azure
environments ([ADR-0011](docs/adr/0011-separate-test-and-prod-environments.md)): each has its own resource group,
network, k3s VM with Argo CD, PostgreSQL Flexible Server and Key Vault. Test runs on the free quotas; prod uses paid
sizes. Setup: [docs/runbooks/azure-environments.md](docs/runbooks/azure-environments.md).

| Stage | Where | Namespace | Argo CD sync | Replicas (backend/frontend) | Demo data |
|---|---|---|---|---|---|
| `local` | developer machine: Docker Compose (`local/stack.sh up`) or the sibling repos' own dev servers | — | — | 1/1 | yes (backend profile `local`) |
| `test` | `rg-atlas-test`: k3s VM B2ls_v2, PostgreSQL in k3s (ADR-0012) | `atlas-test` | automated, prune + self-heal | 1/1 | no |
| `prod` | `rg-atlas` (from Phase 9): k3s VM B2as_v2, PostgreSQL B2s | `atlas-prod` | manual | 2/2 (+ PodDisruptionBudgets) | no |

Each cluster applies only its own AppProject (`argocd/projects/atlas-<stage>.yaml`) and Application, so the test
Argo CD cannot deploy into prod.

## Promotion flow (summary)

`PR → CI → merge to main → image published to GHCR → automated PR bumps the test tag → Argo CD auto-syncs test →
integration and E2E tests → release tag → PR promotes the same tag+digest to prod (digest-pinned, CODEOWNERS
review) → manual sync`.

Production is never deployed because a feature branch merged. Full details:
[docs/plan/PLAN-INFRASTRUCTURE-CICD.md](docs/plan/PLAN-INFRASTRUCTURE-CICD.md) and
[ADR-0007](docs/adr/0007-image-publishing-and-promotion.md).

## Secrets contract

No Secret is committed to this repository (enforced by `scripts/validate.sh`). The manifests reference:

| Secret | Namespace | Keys | Consumer | Source ([ADR-0005](docs/adr/0005-secrets-management.md)) |
|---|---|---|---|---|
| `atlas-backend-db` | each `atlas-<env>` | `SPRING_DATASOURCE_URL`, `SPRING_DATASOURCE_USERNAME`, `SPRING_DATASOURCE_PASSWORD` | backend Deployment | External Secrets Operator ← Azure Key Vault |
| `atlas-postgres` | `atlas-test` only | `POSTGRES_PASSWORD` | in-cluster PostgreSQL ([ADR-0012](docs/adr/0012-self-managed-postgresql-for-test.md)) | ESO ← Key Vault secret `atlas-postgres-password` (same value as the backend password) |
| `atlas-backend-oidc` | `atlas-test` (prod with its tenant) | `SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_OIDC_CLIENT_SECRET` | backend Deployment (web sign-in, BFF) | ESO ← Key Vault secret `atlas-web-client-secret` |
| `atlas-tls` | each `atlas-<env>` | `tls.crt`, `tls.key` | Ingress | cert-manager (ClusterIssuer `letsencrypt`, DNS-01) |

Test: `environments/test/secretstore.yaml` and `externalsecrets.yaml` (ESO reads `kv-atlas-test-gwc-001` with the VM's
managed identity). Prod gets its own SecretStore and ExternalSecret for the managed server in Phase 9. Without the
Secret the backend pods do not start, which is intentional: there is no fallback to committed credentials.

The JWT issuer and audience are configuration, not secrets: `SPRING_SECURITY_OAUTH2_RESOURCESERVER_JWT_ISSUER_URI` and
`_AUDIENCES` are ConfigMap literals per overlay (test: Entra External ID tenant "Atlas Test"). Outside `local` the
backend refuses to start without both (backend ADR-0005); its egress allows HTTPS to public addresses for discovery,
JWKS and the token endpoint. The web sign-in client (BFF) is configuration too: the client ID, the provider issuer
(equal to the resource-server issuer) and `ATLAS_SECURITY_SUBJECT_CLAIM=oid`; only its client secret comes from the
vault ([runbook §2.3](docs/runbooks/azure-environments.md#23-turn-on-web-sign-in-on-test-inf-91-inf-910)).

## Links

- Infrastructure & CI/CD plan: [docs/plan/PLAN-INFRASTRUCTURE-CICD.md](docs/plan/PLAN-INFRASTRUCTURE-CICD.md)
- Cost comparison (Azure retail prices, 2026-11-12): [docs/architecture/COST-COMPARISON.md](docs/architecture/COST-COMPARISON.md)
- ADRs: [docs/adr/README.md](docs/adr/README.md) · Runbooks: [docs/runbooks/README.md](docs/runbooks/README.md)
- Cross-repo roadmap and system context live in `atlas`: `docs/plan/IMPLEMENTATION-ROADMAP.md`,
  `docs/architecture/CONTEXT.md` (see `atlas` ADR-0002, repository topology)
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md) · Security: [SECURITY.md](SECURITY.md) ·
  Third-party tools: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)

## License

No LICENSE file is included: the license is an open owner decision (tracked in the plan's open decisions).
