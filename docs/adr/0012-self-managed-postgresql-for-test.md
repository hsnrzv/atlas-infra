# ADR-0012: Self-managed PostgreSQL in k3s for the test stage

- Status: Accepted (2026-12-02)
- Date: 2026-12-02
- Deciders: Repository owner (@hsnrzv); platform engineering (manifests and review)
- Amends: [ADR-0004](0004-database-hosting.md) decision 3 ("no `apps/postgres/`") and
  [ADR-0011](0011-separate-test-and-prod-environments.md) (test row "PostgreSQL Flexible Server B1ms", private DNS
  zone and subnet `snet-atlas-psql` for test). Prod is unchanged: Azure Database for PostgreSQL Flexible Server.

## Context

ADR-0011 planned `psql-atlas-test-gwc-001` (Flexible Server, Burstable B1ms, 32 GiB, free quota). On 2026-12-02 the
owner found that no Azure region offered Burstable B1ms with 32 GiB storage (performance tier P4, auto-grow off) to
the subscription, so the test server could not be created. The test VM `vm-atlas-test-gwc-001` (B2ls_v2, 2 vCPU,
4 GiB, P6 64 GiB OS disk) runs k3s with Argo CD, cert-manager, ESO, the frontend and the backend; about 1.9 GiB of
memory was free after the bootstrap. Test data is synthetic and disposable: the `test` profile has no demo data and
Flyway creates the schema on start ([ADR-0010](0010-three-stages-local-test-prod.md)).

## Decision

1. **Test runs PostgreSQL 18 as a StatefulSet in its own namespace** (`apps/postgres/base`, included only by
   `environments/test`):
   - image `postgres:18.7-alpine` pinned by digest (same version as `local/compose.yaml`);
   - one replica, uid/gid 70, Pod Security Standard `restricted` (read-only root file system, no capabilities);
   - a 5 GiB `local-path` volume on the VM's OS disk, mounted at `/var/lib/postgresql`;
   - small settings for the shared 4 GiB node: `max_connections=30`, `shared_buffers=64MB`, memory request 192 MiB,
     limit 512 MiB;
   - Service `atlas-postgres`; NetworkPolicies allow only the backend pods in, nothing out; the backend's database
     egress is narrowed to the PostgreSQL pods in the test overlay.
2. **Credentials come from Key Vault through ESO** ([ADR-0005](0005-secrets-management.md)): one Key Vault secret
   `atlas-postgres-password` in `kv-atlas-test-gwc-001` feeds the Secrets `atlas-postgres` (PostgreSQL) and
   `atlas-backend-db` (backend, JDBC URL `jdbc:postgresql://atlas-postgres:5432/atlas`, user `atlas`). The
   `SecretStore` uses the VM's managed identity without committing its ID. The SecretStore and ExternalSecrets are
   part of the `atlas-test` Application for now; the separate `atlas-<env>-secrets` Application of ADR-0005 follows
   with the migration Job ([ADR-0008](0008-database-migration-execution.md)), which is the first thing that needs
   secrets before the main sync.
3. **Prod keeps the managed server** (`psql-atlas-prod-gwc-001`, ADR-0004 and ADR-0011). `environments/prod` never
   includes `apps/postgres/base`.
4. **No backup for test.** The data is lost when the VM, its disk or the PVC is deleted; a rebuilt node starts with an
   empty database. A manual `pg_dump` before risky changes is optional.

## Consequences

- Test costs 0 € for the database instead of the free quota (which could not be used anyway); no private DNS zone and
  no delegated subnet are needed for test. `snet-atlas-psql` in the test VNet stays unused (it costs nothing).
- The test node is no longer stateless ([ADR-0003](0003-kubernetes-platform.md)): a rebuild loses test data, and a
  disk-full or OOM on the node affects the database too. Monitor memory (`kubectl top`), and keep the volume small.
- Test no longer exercises TLS to PostgreSQL, the private-access network path or the managed-server login model
  (non-superuser admin). Those are first tested on prod in Phase 9; the prod runbook keeps those steps.
- PostgreSQL applies `POSTGRES_PASSWORD` only when it initialises an empty volume. Rotating the Key Vault value also
  needs `ALTER ROLE atlas PASSWORD ...` inside the pod, then a backend restart
  ([runbook](../runbooks/azure-environments.md)).
- Minor image updates are a digest bump; a major upgrade (19) needs dump and restore, or simply a fresh volume on test.
- The AppProject `atlas-test` whitelists `apps/StatefulSet` and `external-secrets.io` `SecretStore`/`ExternalSecret`.

## Alternatives considered

- **Flexible Server in another region.** B1ms was not offered in any region, and VNet integration needs the server in
  the VNet's region.
- **A larger Flexible Server SKU for test** (B2s, 56.13 €/month). Breaks the "free tier for test" rule of ADR-0011.
- **CloudNativePG operator.** Better for durable data (backups to Blob, failover), but an operator plus its CRDs and
  memory on a 4 GiB node for disposable test data is not worth it.
- **PostgreSQL directly on the VM (apt).** Outside GitOps, needs host configuration management, and the k3s pod
  network would have to reach the host.
- **An ESO password generator instead of Key Vault.** No manual step, but a regenerated password no longer matches the
  initialised volume, and the value would exist only in the cluster.

## References

- [ADR-0004](0004-database-hosting.md), [ADR-0005](0005-secrets-management.md), [ADR-0011](0011-separate-test-and-prod-environments.md)
- Docker Official Image `postgres`, PostgreSQL 18 `PGDATA` layout: https://hub.docker.com/_/postgres (accessed 2026-12-02)
- External Secrets Operator, Azure Key Vault provider: https://external-secrets.io/latest/provider/azure-key-vault/ (accessed 2026-12-02)
- k3s local-path provisioner: https://docs.k3s.io/storage (accessed 2026-12-02)
