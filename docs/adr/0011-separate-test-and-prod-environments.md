# ADR-0011: Separate Azure environments for test and prod — free tier for test, paid sizes for prod

- Status: Accepted (2026-11-30); test VM size amended 2026-12-01 (§2); test database amended 2026-12-02 by
  [ADR-0012](0012-self-managed-postgresql-for-test.md): PostgreSQL in k3s instead of `psql-atlas-test-gwc-001`, no
  private DNS zone for test; exposure amended 2026-12-23 (owner): no IP limit on any stage, 80/443 from the Internet
  on test and prod (§ NSG row)
- Date: 2026-11-30
- Deciders: Repository owner (@hsnrzv); platform engineering (sizing and review)
- Supersedes: [ADR-0010](0010-three-stages-local-test-prod.md) §3 "One Azure setup for test and prod" and its
  "test and prod share the PostgreSQL server" risk. The stages, promotion and demo-data rules of ADR-0010 stay.

## Context

ADR-0010 put test and prod on one Azure setup: one k3s VM with two namespaces and one PostgreSQL server with two
databases. On 2026-11-30 the owner proposed to **isolate prod from test** and to follow one pattern: **test uses the
free tier, prod uses paid sizes**:

- two resource groups, `rg-atlas-test` and `rg-atlas` (prod);
- per stage its own NSG, public IP and VNet (`nsg-atlas-vm-<stage>-gwc-001`, `pip-atlas-vm-<stage>-gwc-001`,
  `vnet-atlas-<stage>-gwc-001`);
- test on a free 12-month Linux VM (750 h/month of B1s, B2ats v2 or B2pts v2), prod on a Standard_B2as_v2 VM with a
  P6 disk;
- test on the free PostgreSQL Flexible Server quota, prod on a larger paid server.

Facts (prices: Azure Retail Prices API, `germanywestcentral`, EUR excluding VAT, retrieved 2026-11-30, 730 h/month):

| Size | vCPU / RAM | EUR/month | Free 12-month quota |
|---|---|---|---|
| VM Standard_B2ats_v2 (B1s and B2pts_v2 are alike) | 2 / **1 GiB** | 7.08 | yes, 750 h |
| VM Standard_B2als_v2 | 2 / 4 GiB | 28.32 | no |
| VM Standard_B2ls_v2 (Intel; retrieved 2026-12-01) | 2 / 4 GiB | 31.97 | no |
| VM Standard_B2as_v2 | 2 / 8 GiB | 56.65 | no |
| PostgreSQL Flexible Server B1ms + 32 GiB storage | 1 / 2 GiB | 13.07 + 3.94 = 17.00 | yes, 750 h + 32 GB storage + 32 GB backup |
| PostgreSQL Flexible Server B2s + 32 GiB storage | 2 / 4 GiB | 52.19 + 3.94 = 56.13 | no |
| PostgreSQL Flexible Server B2ms + 32 GiB storage | 2 / 8 GiB | 104.32 + 3.94 = 108.26 | no |
| PostgreSQL General Purpose D2ds_v5 + 32 GiB (zone-redundant HA doubles compute) | 2 / 8 GiB | 138.92 + 3.94 = 142.86 | no |
| Premium SSD P6 (64 GiB) | — | 10.08 | yes, 2 disks |
| Standard static public IPv4 | — | 3.29 | no |
| Azure DNS zone (public or private) | — | 0.45 + queries | no |

- **The free VMs have 1 GiB RAM.** k3s documents 2 GB as the server minimum, and Argo CD, External Secrets
  Operator, cert-manager, Traefik and the Spring Boot backend (limit 1 GiB in `environments/test`) need about
  2.5 GiB together. This was already the reason ADR-0009 did not use the free VMs.
- The free quotas belong to the free-account subscription and cover **one** instance each (one VM, one PostgreSQL
  server, two P6 disks).
- Prod is not synced before the Phase 9 exit criteria are met (ADR-0010), so prod resources created earlier only
  cost money.

## Decision

### 1. Two isolated environments in one subscription

Test and prod share nothing except the subscription, the domain, GitHub (repositories, GHCR images) and this
repository. Both stay in the **free-account subscription**, because the 12-month quotas apply only there; isolation
comes from separate resource groups, networks, identities, vaults and RBAC scopes.

| Item | test (`rg-atlas-test`) | prod (`rg-atlas`) |
|---|---|---|
| Resource group, tags | `rg-atlas-test`, `project=atlas`, `stage=test`, `owner=<you>`; `CanNotDelete` lock optional | `rg-atlas`, `stage=prod`; **`CanNotDelete` locks** on the prod resources, not on the group (amended 2026-12-02: a group lock also locks the record sets of the DNS zone `myatlas.dev`, which cert-manager must delete) |
| VNet (no peering between them) | `vnet-atlas-test-gwc-001` `10.1.0.0/16` | `vnet-atlas-prod-gwc-001` `10.0.0.0/16` |
| Subnets | `snet-atlas-vm` `10.1.0.0/24`; `snet-atlas-psql` `10.1.1.0/24` (delegated to `Microsoft.DBforPostgreSQL/flexibleServers`) | `snet-atlas-vm` `10.0.0.0/24`; `snet-atlas-psql` `10.0.1.0/24` (delegated) |
| NSG on the VM subnet | `nsg-atlas-vm-test-gwc-001`: 80/443 ~~only from the owner's IPs until Phase 9~~ from the Internet since INF-9.11 (amended 2026-12-23; `/api/**` requires authentication); SSH only from the owner's IP (or none; use Run Command) | `nsg-atlas-vm-prod-gwc-001`: 80/443 from the Internet; SSH as for test |
| Public IP (Standard, static) | `pip-atlas-vm-test-gwc-001` | `pip-atlas-vm-prod-gwc-001` |
| VM (Ubuntu 24.04 LTS, Premium SSD P6 OS disk, user-assigned managed identity `id-atlas-<stage>-gwc-001`, [ADR-0005](0005-secrets-management.md)) | `vm-atlas-test-gwc-001`, **Standard_B2ls_v2** (2 vCPU, 4 GiB): smallest size offered to the subscription that runs the same k3s stack (§2) | `vm-atlas-prod-gwc-001`, **Standard_B2as_v2** (2 vCPU, 8 GiB) |
| Cluster | k3s, Argo CD, External Secrets Operator, cert-manager; AppProject `atlas-test` and Application `atlas-test` only | the same stack, pinned to the versions proven on test; AppProject `atlas-prod` and Application `atlas-prod` only |
| PostgreSQL Flexible Server (PostgreSQL 18, private access, not public) | `psql-atlas-test-gwc-001`, **B1ms on the free quota**, 32 GiB, backup retention 7 days, database `atlas_test` | `psql-atlas-prod-gwc-001`, **B2s** (2 vCore, 4 GiB), 32 GiB, PITR **35 days**, database `atlas_prod` |
| Private DNS zone for PostgreSQL | `atlas-test.private.postgres.database.azure.com`, linked to the test VNet only | `atlas-prod.private.postgres.database.azure.com`, linked to the prod VNet only |
| Key Vault (RBAC mode) | `kv-atlas-test-gwc-001`; only the test VM identity has *Key Vault Secrets User* | `kv-atlas-prod-gwc-001`, purge protection on; only the prod VM identity reads it |
| Public DNS | child zone `test.myatlas.dev`, delegated from the prod zone by NS records; cert-manager on test has *DNS Zone Contributor* on this zone only | zone `myatlas.dev`; cert-manager on prod has *DNS Zone Contributor* on it |
| Sign-in (Phase 9) | Entra External ID tenant for test | its own Entra External ID tenant for prod |
| Logs | Log Analytics `log-atlas-test-gwc-001`, daily cap 0.1 GB | `log-atlas-prod-gwc-001`, daily cap 0.15 GB (the 5 GB/month free amount is shared by the billing account) |
| Backups beyond PITR | none: test holds no real data and is rebuilt from Git | storage account `statlasprodgwc001` (Cool tier), weekly `pg_dump` (Phase 9) |
| Budget (estimate + 20 %) | 40 € in year 1, 72 € after month 12 | 140 € in year 1, 155 € after month 12 |

`gwc` is Germany West Central. Key Vault and storage-account names are global; add a suffix if they are taken.

### 2. Test VM: Standard_B2ls_v2, not the free B2ats v2

The pattern "free for test" applies everywhere except the VM. On 1 GiB the test stage could only run as Docker
Compose without Kubernetes, which would test the images but not what prod runs: the Kustomize overlays, Pod Security,
NetworkPolicies, probes, External Secrets, cert-manager and Argo CD. Promotion would then deploy an untested
deployment path to prod. The smallest burstable size that runs the same stack is B2als_v2 (28.32 €/month), but the
portal did not offer it to this subscription on 2026-12-01. The test VM therefore uses **Standard_B2ls_v2** (Intel,
2 vCPU, 4 GiB, 31.97 €/month): the same x64 architecture as prod and the same memory, for 3.65 €/month more. A
resize to B2als_v2 stays possible once it is offered (it needs the Basv2 vCPU quota, runbook §1).

### 3. Prod database: B2s

B2s doubles the vCores and RAM of B1ms for 56.13 €/month. Zone-redundant high availability needs General Purpose
(≈ 282 €/month with HA); that is the upgrade path once an availability target requires it. B1ms (17.00 €/month) is
the fallback if cost matters more than headroom.

### 4. GitOps

- Each VM runs its own k3s cluster with its own Argo CD. The test cluster gets only
  `argocd/projects/atlas-test.yaml` and `argocd/applications/atlas-test.yaml`; the prod cluster gets only the `prod`
  pair. Each AppProject allows only its own namespace, so the test Argo CD cannot deploy into prod, and the reverse is
  also blocked.
- `environments/test` and `environments/prod` are unchanged. Promotion is unchanged: bump PR to `environments/test`
  (automated sync on the test cluster), then a reviewed PR to `environments/prod` (manual sync on the prod cluster).
- Upgrades of k3s, Argo CD, ESO and cert-manager go to the test cluster first; prod follows with the same pinned
  versions. This gives every platform upgrade a rehearsal.

### 5. Timing

- Create `rg-atlas-test` and its resources now (Phase 3/4).
- Create `rg-atlas` (prod) only when Phase 9 starts, because prod is not synced before. Exception: the prod public DNS
  zone `myatlas.dev`, needed to delegate `test.myatlas.dev`. It costs 0.45 €/month.

## Consequences

Expected monthly cost (EUR, excluding VAT and the domain registration):

| Line item | test, year 1 | test, after month 12 | prod, year 1 | prod, after month 12 |
|---|---|---|---|---|
| VM | 31.97 (B2ls_v2) | 31.97 | 56.65 (B2as_v2) | 56.65 |
| OS disk P6 | 0.00 (free quota) | 10.08 | 0.00 (second free P6, if created in year 1) | 10.08 |
| Public IPv4 | 3.29 | 3.29 | 3.29 | 3.29 |
| PostgreSQL | 0.00 (B1ms, free quota) | 17.00 | 56.13 (B2s) | 56.13 |
| DNS: public zone + private zone | 0.90 | 0.90 | 0.90 | 0.90 |
| Key Vault, Log Analytics, Blob, bandwidth, External ID | ≈ 0 | < 0.50 | ≈ 0 | < 0.50 |
| **Total** | **≈ 36** | **≈ 64** | **≈ 117** | **≈ 127** |

- **Until Phase 9 only test exists: ≈ 36 €/month in year 1 and ≈ 64 € after it**, which is less than ADR-0010's shared setup
  (≈ 61 / ≈ 88 €), because no 8 GiB VM is needed for test alone.
- With prod: ≈ 153 €/month in year 1 and ≈ 191 € after it, instead of ≈ 61 / ≈ 88 €. The extra cost buys a prod
  that test cannot starve or reach: separate node, database server, network, secrets, DNS rights and identity tenant.
- The accepted risk of ADR-0010 (shared node and PostgreSQL server) is gone. The test ResourceQuota and the prod
  PriorityClass are no longer needed to protect prod.
- Two clusters to patch and upgrade instead of one. Test-first upgrades turn this into a rehearsal.
- Test's NSG admits only the owner's IPs, so GitHub-hosted runners cannot reach test. E2E against test runs from the
  owner's machine or a runner inside the test VNet until Phase 9. Amended 2026-12-23: test opens to the Internet
  (INF-9.11), and the e2e suite moves to GitHub-hosted runners.
- Cheaper prod options remain: prod database B1ms (−39.13 €/month), prod VM B2als_v2 (−28.33 €/month, measured
  memory permitting).
- After month 12, test can move to a Standard SSD E6 OS disk (4.31 instead of 10.08 €/month) and can be deallocated
  when idle.

## Alternatives considered

- **Test on the free B2ats v2 (1 GiB) with k3s:** below the k3s server minimum; Argo CD alone would not fit. Rejected.
- **Test on the free B2ats v2 with Docker Compose** (≈ 0 € in year 1, 7.08 €/month after): rejected because test would
  no longer exercise the prod deployment path (§2), and the bump workflows of both application repositories would
  have to write a Compose file instead of `environments/test`. The owner can revisit this if cost outweighs parity.
- **Argo CD on the prod cluster also managing a free test VM:** couples test deployments to prod and still exceeds
  1 GiB on the test node. Rejected.
- **Separate subscriptions for test and prod:** a stronger boundary (policies, budgets, RBAC), but the free quotas
  apply only to the free-account subscription. Revisit once the free year has ended.
- **Keep ADR-0010's shared setup:** cheapest with prod (≈ 61 / ≈ 88 €), but prod shares a node and a database server
  with test. Rejected by the owner in favour of isolation.

## References

- [ADR-0003](0003-kubernetes-platform.md), [ADR-0004](0004-database-hosting.md), [ADR-0005](0005-secrets-management.md),
  [ADR-0009](0009-azure-services-and-free-tier.md), [ADR-0010](0010-three-stages-local-test-prod.md)
- Step-by-step setup: [runbooks/azure-environments.md](../runbooks/azure-environments.md)
- Azure Retail Prices API: https://prices.azure.com/api/retail/prices
- Azure free services: https://azure.microsoft.com/pricing/free-services
- k3s requirements: https://docs.k3s.io/installation/requirements
