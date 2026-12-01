# ADR-0010: Three stages — local, test and prod — with test and prod on one Azure setup

- Status: Accepted (2026-11-30); §3 "One Azure setup for test and prod" superseded by [ADR-0011](0011-separate-test-and-prod-environments.md) (2026-11-30): test and
  prod get separate Azure environments. The stages, promotion and demo-data rules stay valid.
- Date: 2026-11-30
- Deciders: Repository owner (@hsnrzv); platform engineering (implementation)

## Context

Until now the environment model had four environments: `local`, `dev`, `staging` and `prod`
([ADR-0002](0002-gitops-argocd-kustomize-separate-infra-repo.md), [ADR-0003](0003-kubernetes-platform.md)). `dev`
and `staging` ran as namespaces on the k3s VM and shared a non-prod PostgreSQL server with the databases `atlas_dev`
and `atlas_staging` ([ADR-0004](0004-database-hosting.md)). No Azure resource has been created yet.

On 2026-11-30 the owner decided to reduce infrastructure cost and operating effort:

- There are only **three stages**: **local**, **test** and **prod**.
- **local** runs on the developer machine and is used for development.
- **test** and **prod** are set up **together** on Azure.
- **Demo data exists only on the local stage**, in all three repositories. The frontend has no mock or sample data
  any more; it always calls the backend. The backend creates the demo data itself, and only with the `local` profile.

Facts:

- One person develops and uses the application. Separate `dev` and `staging` environments add a second set of
  pods, a second database and a second promotion step, but no extra safety for a single developer.
- A B1ms PostgreSQL Flexible Server costs 17.00 €/month. The free account's 750 hours per month cover exactly one
  server in the first 12 months ([ADR-0009](0009-azure-services-and-free-tier.md)).
- The backend (`atlas-microservices`) refuses to start when the development identity or demo data is enabled
  together with `test` or `prod` (or the retired `dev`/`staging` names).

## Decision

### 1. Stages

| Stage | Purpose | Runs on | Namespace | Database | Argo CD sync | Demo data |
|---|---|---|---|---|---|---|
| `local` | development | developer machine: `./mvnw spring-boot:run` + `npm start`, or the Docker stack `local/stack.sh up` | — | local PostgreSQL container | — | **yes**: one sample goal for the local user, created by the backend |
| `test` | integration of every `main` commit, E2E acceptance, release candidates | shared Azure setup (k3s VM) | `atlas-test` | database `atlas_test` | automated (prune + self-heal) | no |
| `prod` | user data | shared Azure setup (same k3s VM) | `atlas-prod` | database `atlas_prod` | manual | no |

- `environments/dev` became `environments/test`, and `environments/staging` was removed. `test` takes over the
  automated image bumps (`main-<sha>` + digest) of the former `dev`, and the acceptance role of the former `staging`.
- The backend's Spring profile is the stage name: `local`, `test` or `prod`.
- The local Docker stack (`local/compose.yaml`) runs the backend with the `local` profile, so the development
  identity and the demo data work there exactly as with `./mvnw spring-boot:run`.

### 2. Promotion

`main` merge → image `main-<sha>` → automated bump PR to `environments/test` (auto-merge) → Argo CD syncs
`atlas-test` → E2E and acceptance in test → release tag `X.Y.Z` on the tested digest → reviewed PR copying tag and
digest to `environments/prod` (CODEOWNERS) → manual sync of `atlas-prod`.

### 3. One Azure setup for test and prod

| Item | Choice |
|---|---|
| Subscription and resource group | one subscription, one resource group `rg-atlas` (tags `stage=shared`), a `CanNotDelete` lock |
| Cluster | one Standard_B2as_v2 VM with k3s and Argo CD; namespaces `atlas-test` and `atlas-prod` ([ADR-0003](0003-kubernetes-platform.md)) |
| PostgreSQL | **one** Flexible Server B1ms (PostgreSQL 18, private access) with two databases, `atlas_test` and `atlas_prod`, and two logins that can each connect only to their own database; PITR retention 35 days |
| Secrets | two Key Vaults, `kv-atlas-test` and `kv-atlas-prod` (practically free), read through External Secrets ([ADR-0005](0005-secrets-management.md)) |
| Network and DNS | one VNet, one NSG (80/443), one static public IP, one public DNS zone, one Private DNS zone |
| Hosts | `test.<domain>` and `<domain>` (placeholders `test.atlas.example.com`, `atlas.example.com`) |
| Identity | one Microsoft Entra External ID tenant; separate app registrations per stage, so a test token has a different audience than a prod token |
| Images | GHCR, unchanged ([ADR-0007](0007-image-publishing-and-promotion.md)) |

Until authentication exists (Phase 9), test must not be publicly reachable. Test and prod share one public IP, so the
NSG cannot tell them apart; the test Ingress therefore gets a Traefik IP allow-list (owner IPs) and prod is not
synced before the Phase 9 exit criteria are met.

## Consequences

- Cost: the second PostgreSQL server and the `staging` workloads disappear. Expected monthly cost (EUR, excluding
  VAT, prices from [ADR-0009](0009-azure-services-and-free-tier.md)): **≈ 61 € in year 1** (VM 56.65 + IP 3.29 +
  DNS 0.90; PostgreSQL and disk in the free quota) and **≈ 88 € after month 12** (+ PostgreSQL 17.00 + disk 10.08),
  instead of ≈ 78 € and ≈ 105 € with a separate prod server.
- Less memory pressure on the 8 GiB node: two application stages instead of three.
- One promotion step (test → prod) instead of two.
- **Accepted risk: test and prod share the PostgreSQL server.** A runaway test workload can use the server's CPU
  credits or connections, and maintenance and restore affect both. Mitigations: separate databases and logins
  (no access to the other database), connection limits per login, the test stage holds no real data, and a
  separate prod server (+17 €/month) remains the upgrade path. The ADR-0003 triggers for moving prod to its own VM
  apply here as well.
- Restore of one database uses PITR into a new server and a dump/restore of that database (a server-level PITR
  cannot restore a single database in place).
- Demo data can never reach a deployed stage: the backend refuses to start with it outside `local`, and the frontend
  contains none.
- ADR-0002, 0003, 0004, 0007, 0008 and 0009 still describe `dev` and `staging`; read them with this ADR. Where they
  differ, this ADR wins: `dev` and `staging` mean `test`, and "two PostgreSQL servers" means one server with
  `atlas_test` and `atlas_prod`.

## Alternatives considered

- **Keep `dev`, `staging` and `prod`.** Rejected by the owner: more cost and operating effort than one developer
  needs.
- **Two PostgreSQL servers (test, prod)** as in ADR-0004. Stronger isolation for +17 €/month; kept as the upgrade
  path.
- **Separate Azure subscription or VM for prod.** Stronger isolation, ≈ +82 €/month for the VM; rejected for cost
  (ADR-0003).
- **Demo data on test.** Rejected: test should behave like prod, and demo data on a shared database blurs which data
  is real.

## References

- [ADR-0003](0003-kubernetes-platform.md), [ADR-0004](0004-database-hosting.md), [ADR-0005](0005-secrets-management.md),
  [ADR-0007](0007-image-publishing-and-promotion.md), [ADR-0009](0009-azure-services-and-free-tier.md)
- `atlas-microservices` README (Configuration, `DemoDataSeeder`, `DevIdentityGuard`)
- `atlas` README (local development against the backend)
