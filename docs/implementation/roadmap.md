# Implementation roadmap — atlas-infra

- Status: **Proposed 2026-11-17**, awaiting owner approval. Phase 0 and Phase 1 are done (Gate 1 met 2026-11-27:
  `manifests-ci` green and required on `main`). Phase 2 publishing is done (ADR-0007 accepted; backend and
  frontend images published, dev bump PRs auto-merge; Gate 2 met 2026-11-27). Phase 3: the test stage `atlas-test` runs on Azure since
  2026-12-03 (INF-3.7, Gate 3); prod follows in Phase 9. Phase 4: Gate 4 met 2026-12-16 (e2e on test, rollback drill,
  first promotion PR #50); app releases request the prod promotion PR since 2026-12-16. **Phases 1–8 are closed
  (2026-12-23):** the owner confirmed the budgets (INF-3.1) and accepted ADR-0006 (INF-2.0); INF-4.7 moved to
  Phase 11; Phases 5–8 needed no infrastructure work. Next: Phase 9 (prod).
- **Stages (2026-11-30, [ADR-0010](../adr/0010-three-stages-local-test-prod.md)):** `local`, `test` and `prod`.
  `environments/dev` became `environments/test` (automated bumps, e2e acceptance); `staging` is retired. Demo data exists only
  on `local`.
- **Azure environments (2026-11-30, [ADR-0011](../adr/0011-separate-test-and-prod-environments.md)):** test and prod are separate: `rg-atlas-test` (free quotas, VM
  B2ls_v2; PostgreSQL in k3s since ADR-0012) and `rg-atlas` (VM B2as_v2, PostgreSQL B2s, from Phase 9), each with its own VNet, NSG,
  public IP, k3s cluster, Argo CD, Key Vault and identity. Setup:
  [runbooks/azure-environments.md](../runbooks/azure-environments.md). Older rows that name `dev`/`staging` are kept as history.
- Purpose: set the order in which the platform is built, with an explicit gate between phases, the cost gates, and
  the cross-repository hand-offs to `atlas` (frontend) and `atlas-microservices` (backend).
- Maps the cross-repository phases P0–P11 in `atlas` `docs/plan/IMPLEMENTATION-ROADMAP.md` onto the backlog in
  [PLAN-INFRASTRUCTURE-CICD § Backlog](../plan/PLAN-INFRASTRUCTURE-CICD.md#backlog-pr-sized). This roadmap gives
  those items stable `INF-<phase>.<n>` IDs (also shown in the plan). The plan stays authoritative for scope and
  acceptance criteria; this one sets the order, the gates and the dependencies.
- Related: [ADR index](../adr/README.md), [COST-COMPARISON](../architecture/COST-COMPARISON.md),
  [runbooks](../runbooks/README.md); siblings: `atlas` `docs/implementation/roadmap.md` (frontend),
  `atlas-microservices` `docs/implementation/roadmap.md` (backend, `BE-…` IDs).

## 1. Working rules

- **One backlog item per PR**, small and reviewable. Each PR names its `INF-…` ID.
- Every PR keeps `manifests-ci` green: `scripts/validate.sh` (kustomize render, kubeconform `-strict`, no `latest`,
  no rendered `Secret`), shellcheck, yamllint, `docker compose config`.
- **Cost gate:** no Azure resource is created before the owner explicitly approves Phase 3 and the subscription
  budget with alerts exists (INF-3.1 first). Prices are re-checked before each resource is created.
- **Exposure gate:** test stays allow-listed (NSG or tunnel) until Phase 9 authentication exists; prod
  only after the Phase 9 exit criteria. **Revised 2026-12-23 (owner): no IP limit on any stage.** `/api/**` requires
  authentication, so test opens to the Internet (INF-9.11) and prod is open from its creation. SSH and the Kubernetes
  API stay restricted.
- GitOps only: the cluster state changes through this repository and Argo CD, never by `kubectl apply` outside the
  documented bootstrap runbook. No secrets in Git (ESO pulls from Key Vault).
- Images are pinned by tag **and** digest; `latest` is never deployed. Prod syncs manually; test syncs automatically.
- Tools and actions are pinned (versions and checksums or commit SHAs); permissive licences only, recorded in
  `THIRD-PARTY-NOTICES.md`.

## 2. Phases

### Phase 1 — Foundations (repo P1 finish)

| ID | Item | Status |
|---|---|---|
| INF-1.1…1.9 | Hygiene, local full stack, Kustomize bases and overlays, Argo CD project and apps (not applied), `validate.sh`, `manifests-ci`, docs and ADRs, ADR-0009 | done 2026-11-12 (local) |
| INF-1.10 | First push and first green `manifests-ci` run on GitHub | done 2026-11-27: `manifests-ci` green on `main` and on the bump PRs |
| INF-1.11 | Branch protection on `main` requiring `manifests-ci`; Dependabot alerts; secret scanning with push protection | done 2026-11-27: ruleset `protect-main` requires `Render & validate manifests`; Dependabot and secret scanning set by the owner. Private vulnerability reporting enabled 2026-11-27 |

**Gate 1:** `manifests-ci` green on GitHub and required on `main` (together with `atlas` F1-15 and backend
BE-1.14/1.15, which closes repo P1).

### Phase 2 — Publishing (no cloud cost)

| ID | Item | Status |
|---|---|---|
| INF-2.0 | Owner decisions: ADR-0005 (secrets), 0006 (frontend hosting), 0007 (image publishing), 0008 (migrations) accepted or amended; region; domain; shared image scanner (Trivy proposed) | done 2026-12-23: ADR-0007 accepted 2026-11-27 (unblocks INF-2.1…2.3); Trivy runs in all repositories; ADR-0005 accepted 2026-12-02; region Germany West Central and domain `myatlas.dev` in use since 2026-12-02; GHCR packages public; ADR-0006 accepted by the owner 2026-12-23. ADR-0008 (migrations) stays Proposed and is decided with INF-9.5 (§4.1) |
| INF-2.1 | `atlas` `frontend-container` publishes `main-<sha>` to GHCR with SBOM, provenance and scan (`atlas` F2-12) | done 2026-11-27 (`atlas` F2-12): `main-14311115909a` published with provenance and SBOM attestations, digest scanned |
| INF-2.2 | `atlas-microservices` `backend-container` publishes `main-<sha>` to GHCR (BE-1.13, BE-2.4) | done 2026-11-27 |
| INF-2.3 | GitHub App for cross-repo PRs; bump-PR job in both container workflows targeting `environments/dev` | partly done 2026-11-27: App installed; backend `bump-infra-dev` opens `chore/bump-backend-dev` with auto-merge (squash) once `manifests-ci` passes (#2, #3); frontend `bump-infra-dev` opens `chore/bump-frontend-dev` the same way (first run #8, 2026-11-27). Done 2026-11-27 |
| INF-2.4 | Optional: local kind/k3d rehearsal of the Argo CD Applications (documented, not CI) | open, optional |

**Gate 2:** a merge to `main` in each application repository produces a scanned, signed-provenance image in GHCR and
an automated bump PR here that passes `manifests-ci`. **Status 2026-11-27:** met for both (backend #7, frontend #8:
`atlas-frontend:main-14311115909a` merged into `environments/dev` after `manifests-ci`).

### Phase 3 — Azure test environment (creates paid resources)

**Needs explicit owner approval** (≈ 36 EUR/month in the free year, ≈ 64 EUR after it, ADR-0011) and the region confirmed. Order is
fixed: the budget comes first.

| ID | Item | Depends on | Status |
|---|---|---|---|
| INF-3.1 | Azure free account (pay-as-you-go within 30 days), subscription budget + `rg-atlas-test` budget 40 EUR with 50/80/100 % and anomaly alerts, `rg-atlas-test` with tags | owner approval | done: the owner confirmed on 2026-12-23 that the subscription budget and `bud-atlas-test` (with alerts) exist |
| INF-3.2 | Public DNS zone `myatlas.dev` in `rg-atlas`, child zone `test.myatlas.dev` in `rg-atlas-test` (NS delegation) | INF-3.1, domain | done 2026-12-02: public zones `myatlas.dev` (CAA Let's Encrypt) and `test.myatlas.dev` (delegated, A record) created, name servers switched at IONOS and visible in public resolvers the same night; no private DNS zone for test since ADR-0012 |
| INF-3.3 | Test network (VNet, NSG allow-list, public IP) and `vm-atlas-test-gwc-001` (B2ls_v2); cluster bootstrap runbook + pinned bootstrap (k3s, Argo CD, ESO, cert-manager) | INF-3.1 | done 2026-12-02: network and VM created 2026-12-01; bootstrap run on test (k3s, Argo CD, cert-manager, ESO, AppProject `atlas-test`); access through the SSH tunnel, Argo CD admin password changed |
| INF-3.4 | Test database: PostgreSQL 18 StatefulSet `atlas-postgres` in k3s (`apps/postgres/base`, 5 GiB local-path, disposable data; ADR-0012, because Flexible Server B1ms was not offered in any region) | INF-3.3 | done 2026-12-03 (PR #32): `atlas-postgres-0` Running, PVC `data-atlas-postgres-0` Bound (5 GiB local-path, ≈ 50 MiB memory); the backend connected and Flyway validated 12 migrations |
| INF-3.5 | Key Vault `kv-atlas-test-gwc-001` + SecretStore and ExternalSecrets (`atlas-postgres`, `atlas-backend-db`) from the secret `atlas-postgres-password`; AppProject whitelist update | INF-3.3, ADR-0005 | done 2026-12-03: Key Vault secret `atlas-postgres-password` created, `id-atlas-test-gwc-001` has *Key Vault Secrets User* on the vault; both ExternalSecrets `SecretSynced` with the VM identity (no `identityId`) |
| INF-3.6 | TLS: ClusterIssuer (DNS-01, created by the bootstrap) + `atlas-tls` for test; `ingressClassName` set; access limited by the test NSG (own public IP since ADR-0011, no Ingress allow-list) | INF-3.2, INF-3.3 | done 2026-12-02: ClusterIssuer `letsencrypt` (Azure DNS, VM managed identity, IDs read from IMDS by `bootstrap/install.sh`); Let's Encrypt certificate for `test.myatlas.dev` issued about 1 minute after the first sync, challenge record cleaned up; `https://test.myatlas.dev` serves the frontend |
| INF-3.7 | Apply the AppProject `atlas-test` and the Application `atlas-test` on the test cluster; first automated sync; verify probes and NetworkPolicies on the real controller | INF-3.4…3.6, Gate 2 | done 2026-12-03 (PR #33): Application `atlas-test` Synced/Healthy; backend 1/1 after the Entra External ID issuer and audience were set (R-2); frontend `200`, `/api/*` `401` problem JSON over TLS (authentication enforced; probes use `/actuator/health/*` inside the cluster, not exposed); NetworkPolicies enforced by the k3s controller (test pods: backend label reaches the issuer on 443 and `atlas-postgres:5432`, but not IMDS, the Kubernetes API or HTTP 80; other pods reach neither `atlas-postgres` nor the backend); memory ≈ 1.3 GiB available |

**Gate 3:** `atlas-test` is synced and healthy from Git, serves the frontend and `/api` over TLS to allow-listed
clients, reads its secrets from Key Vault, and the actual monthly run rate is within the budget. **Status 2026-12-03:**
met for the cluster criteria (INF-3.7); the run rate is to be confirmed in Cost Management after the first full days of billing.
**Closed 2026-12-23:** the owner confirmed the subscription budget and `bud-atlas-test`, whose alerts watch the run
rate (INF-3.1).

### Phase 4 — Acceptance on test and promotion

Needs Gate 3 and backend Gate 3 (real endpoints and OpenAPI snapshot).

| ID | Item | Depends on | Status |
|---|---|---|---|
| INF-4.1 | `openapi-publish.yml` in `atlas-microservices` (BE-4.1) | backend Gate 3 | done 2026-11-30 (backend BE-4.1, PR #16): green on `main`; uploads `openapi-v1-<sha12>` and fails PRs with breaking changes |
| INF-4.2 | ~~`atlas-staging` live~~ | Gate 3 | retired 2026-11-30 (ADR-0010): test takes the acceptance role |
| INF-4.3 | PostSync smoke-test Job for test (AppProject allows `batch/Job`) | Gate 3 | done 2026-12-03 (`apps/smoke-test/base`): Service health, Ingress + TLS + CSP, `/api` 401 problem JSON, forged token 401 (issuer reachable). First PostSync run on test passed after the AppProject was applied (cluster-bootstrap.md log) |
| INF-4.4 | `promote.yml`: promotion PR copying tag and digest test → prod | Gate 3 | implemented 2026-12-03: `scripts/promote.sh` (tested against GHCR and the test pins) + `.github/workflows/promote.yml` + [promotion.md](../runbooks/promotion.md). Done 2026-12-16: GitHub Actions may create PRs; the first run opened #50 (test's `main-<sha>` digests into `environments/prod`), approved and merged by the owner. Release path 2026-12-16: a GitHub release `X.Y.Z` in `atlas` or `atlas-microservices` runs its `release` workflow (tags test's digest `X.Y.Z`, then `repository_dispatch` `promote-prod`); `promote.yml` collects concurrent requests into one PR |
| INF-4.5 | e2e suite runs against test with the agreed access model (backend R-2, BE-4.5; `atlas` F4-6) | INF-4.3, BE-4.5 | done 2026-12-11: the owner created `atlas-e2e-test` (azure-environments.md §2 step 14); `atlas` `npm run e2e:test-stage`, with a token from `scripts/test-token.sh`, is green from an allow-listed workstation |
| INF-4.6 | Rollback runbook + drill in test (revert promotion, sync, verify) | INF-4.4 | done 2026-12-11 ([rollback.md](../runbooks/rollback.md) log): two runs on test. Revert of #42: rollback works on the current schema, 23 min because `gh` was missing on the VM. Restore (revert of #43) from the workstation: 1 min 24 s, smoke Job passed |
| INF-4.7 | ~~Rendered-manifest diff on `atlas-infra` PRs~~ | — | moved to Phase 11 as INF-11.1 (owner, 2026-12-23): fine-tuning, not a Gate 4 criterion |

**Gate 4:** repo phase-4 gate: e2e green in test; promotion and rollback rehearsed; no demo data outside `local`
(local stack: backend profile `local`, `local/stack.sh`; done 2026-11-30). **Status 2026-12-11:** e2e green in test
(INF-4.5); rollback rehearsed (INF-4.6). **Met 2026-12-16:** the promotion is rehearsed up to the merge (INF-4.4, #50);
the sync of `atlas-prod` follows when prod exists (Phase 9).

### Phases 5–8 — No planned infrastructure work

Closed 2026-12-23 without infrastructure work. Artifact storage for exports (Phase 7) is not needed: the backend
serves export data and rendering stays in the client, and the owner skipped the `atlas` export and extension
screens (Phases 7 and 8) on 2026-12-23.

### Phase 9 — Production

| ID | Item |
|---|---|
| INF-9.1 | Identity provider integrated (Entra External ID external tenant, self-service sign-up on branded hosted pages); no unauthenticated API route (only public SPA pages such as `/sign-in`, privacy and terms). **In progress 2026-12-23, test first:** sign-in app registration `atlas-web-test` in "Atlas Test" (confidential Web client; redirect URIs `https://test.myatlas.dev/api/auth/login/oauth2/code/oidc` and `https://test.myatlas.dev/` for sign-out), user flow `atlas-sign-up-sign-in-test` (email with password, display name; sign-up enabled after the owner decision 2026-12-23 that Atlas is a public app), company branding (privacy and terms links later, with the legal texts), no admin-created accounts; e2e user for the `atlas` test-stage suite (step 5); secret in Key Vault `atlas-web-client-secret` ([runbook §2.1](../runbooks/azure-environments.md#21-sign-up-and-sign-in-for-testmyatlasdev-inf-91)). Test objects created and checked in a browser by the owner (2026-12-24). 2026-12-27: test overlay with the BFF client (client ID, issuer, `oid` subject claim) and ExternalSecret `atlas-backend-oidc` ([runbook §2.3](../runbooks/azure-environments.md#23-turn-on-web-sign-in-on-test-inf-91-inf-910)). Client ID filled in and Key Vault secret confirmed by the owner (2026-12-27). Open: the remaining §2.3 steps on the VM, merge and the checks on test; prod tenant |
| INF-9.2 | `rg-atlas` (lock, budget 140 EUR), prod network and `vm-atlas-prod-gwc-001` (B2as_v2); bootstrap with the versions proven on test; AppProject and Application `atlas-prod` |
| INF-9.3 | `psql-atlas-prod-gwc-001` (B2s, 35-day PITR) with `atlas_prod` + login, `kv-atlas-prod-gwc-001`, public TLS, HSTS/redirect; budgets reviewed (test 72, prod 155 EUR after month 12) |
| INF-9.4 | Uptime check of prod `/healthz` |
| INF-9.5 | Migration PreSync Job with a separate DDL role (test first, then prod); backend migrate-only mode (ADR-0008) |
| INF-9.6 | Weekly `pg_dump` to Blob Cool; restore drill completed and timed; backup/restore runbook |
| INF-9.7 | Runbooks: secret rotation, teardown, cluster rebuild (rehearsed) |
| INF-9.8 | Threat model review; scans gating with a documented exception process |
| INF-9.9 | Cost cleanup automation; first prod promotion (digest-pinned, manual sync) |
| INF-9.10 | Public sign-up protection: Traefik rate limit on `/api/auth/**` (test, then prod; 2026-12-27: middleware `atlas-auth-rate-limit` in `apps/ingress/base`, 20 per minute per client address, Traefik Service `externalTrafficPolicy: Local`), sign-up count alert from the Entra sign-in logs; Graph app registration with `User.ReadWrite.All` for account deletion (with backend BE-9.1x; App Store and Google Play require in-app deletion), secret in Key Vault |
| INF-9.11 | Test NSG: TCP 80 and 443 from `Internet` (owner, 2026-12-23: no IP limit on any stage; runbook §2.2). Lets GitHub-hosted runners run the `atlas` test-stage e2e suite as the e2e user (runbook §2.1 step 5) once the BFF runs on test |

**Gate 9:** prod API reachable only through authentication (public: SPA pages such as `/sign-in`, privacy, terms, and Entra's sign-up page); a new user signs up on prod without an admin step; restore drill within RTO ≤ 4 h; first prod promotion done
from a test-verified digest.

### Phase 10 — Mobile release

| ID | Item |
|---|---|
| INF-10.1 | `mobile-validation.yml` (Android build/test; iOS build/test on macOS) — the `atlas` repo already runs a validation job; align or move |
| INF-10.2 | Protected `release` environment with required reviewer; App Store Connect API key and signing material stored there |
| INF-10.3 | `mobile-release.yml` (manual dispatch, TestFlight/App Store Connect upload, explicit release configuration) |

**Gate 10:** a reviewed manual release reaches TestFlight and the Play internal track.

### Phase 11 — Fine-tuning (no gate)

| ID | Item |
|---|---|
| INF-11.1 | Rendered-manifest diff on `atlas-infra` PRs (was INF-4.7; moved 2026-12-23) |

## 3. Cross-repository hand-offs

| Infra needs / delivers | From / to |
|---|---|
| ADR-0007 accepted (INF-2.0, 2026-11-27) | `atlas` F2-12 and backend BE-2.4 done |
| Shared scanner decision (INF-2.0) | aligns `atlas` F2-11 (Trivy) and backend BE-1.13 |
| GitHub App + bump PRs (INF-2.3) | done with `atlas` F2-12 and BE-2.4 |
| `atlas-test` live (INF-3.7) | first deployed backend + frontend; needs Gate 2 images |
| Test + e2e (INF-4.3…4.5) | needs backend Gate 3 and BE-4.5; closes `atlas` Gate 9 (F4-6 in test) |
| Prod identity (INF-9.1) | with backend Phase 9 BFF; lets `atlas` set `auth: true` |

**Critical path:** INF-1.10/1.11 → INF-2.0 (owner ADR review) → INF-2.1…2.3 → owner approval of Phase 3 →
INF-3.1 → INF-3.7 → INF-4.3 → INF-4.5 (test e2e, shared with backend BE-4.5 and `atlas` F4-6).

## 4. Decisions

Accepted: ADR-0001, ADR-0002 (GitOps, Argo CD, Kustomize, separate repo), ADR-0003 (k3s on an Azure VM; one VM per stage since
ADR-0011), ADR-0004 (PostgreSQL Flexible Server; prod B2s since ADR-0011, test in k3s since ADR-0012), ADR-0005 (ESO + Key Vault, 2026-12-02), ADR-0006 (nginx frontend container behind the same Ingress, 2026-12-23), ADR-0007 (GHCR, image publishing and
promotion; dev bump PRs auto-merge, 2026-11-27), ADR-0009 (Azure services and free tier), ADR-0010 (stages local, test, prod; 2026-11-30), ADR-0011 (separate test and prod Azure environments; 2026-11-30), ADR-0012 (self-managed PostgreSQL for test; 2026-12-02);
identity provider Microsoft Entra External ID (2026-11-12).

### 4.1 Open decisions to settle before the phase that needs them

| Decision | Recommended default | Needed by |
|---|---|---|
| Shared image scanner | Trivy (Apache-2.0); Grype as fallback | Gate 2 |
| GHCR package visibility | Public (checked 2026-12-02); no pull Secret | Gate 2 |
| ADR-0005 secrets | **Accepted 2026-12-02:** Key Vault + ESO; VM managed identity as fallback to workload identity | Phase 3 |
| ADR-0006 frontend hosting | **Accepted 2026-12-23:** nginx container behind the same Ingress | Phase 3 |
| Region and domain | Germany West Central; `myatlas.dev` (IONOS) with Azure DNS + DNS-01 | Phase 3 |
| Test access before Phase 9 (backend R-2) | **Decided 2026-12-03:** NSG IP allow-list plus the test-only confidential client `atlas-e2e-test` (client credentials, app role `Atlas.E2E` on `atlas-api-test`; `scripts/test-token.sh`); the secret stays on the owner's machine, so e2e against test runs from an allow-listed workstation, not GitHub | Phase 4 |
| ADR-0008 migration execution | Start-up Flyway until Phase 9; PreSync Job with a DDL role after | Phase 9 |

## 5. Risks

See PLAN-INFRASTRUCTURE-CICD § Risks for the full list. The ones that drive this order:

- **Cost overrun / forgotten resources:** budget first (INF-3.1), tagging, teardown runbook, cleanup automation in
  Phase 9.
- **Exposure before authentication:** allow-list test; prod only after Gate 9. Revised 2026-12-23: test opens
  (INF-9.11) because `/api/**` already requires authentication; public sign-up is covered by INF-9.10.
- **Single node per stage (ADR-0003, ADR-0011):** rehearsed rebuild; upgrades go to test first.
- **Test e2e needs auth (backend R-2):** decide the test access model before INF-4.5. 2026-12-03: the test external tenant and the API registration `atlas-api-test` exist and the backend validates its tokens; an e2e client registration (and frontend sign-in, Phase 9) is still open. 2026-12-03: decided — client `atlas-e2e-test` with client credentials (azure-environments.md §2 step 14, `scripts/test-token.sh`); the owner creates the registration. 2026-12-11: registration created; e2e green on test (INF-4.5).
- **Free year ends (month 13):** budget raised and reminder at month 12.
