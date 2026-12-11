# Runbooks

Operational procedures for IKIGAI ATLAS. A runbook is written when the thing it operates exists, and it is rehearsed
before it is relied on: Phase 9 requires a tested restore procedure and documented deployment and rollback (§18).

| Runbook | Status | Phase | Covers |
|---|---|---|---|
| [local-development.md](local-development.md) | available | 1 | local stage: full-stack run with `local/stack.sh` and demo data, port conflicts, database reset, troubleshooting |
| [azure-environments.md](azure-environments.md) | available | 3 (test), 9 (prod) | Azure resources per stage ([ADR-0011](../adr/0011-separate-test-and-prod-environments.md)): subscription and budgets, `rg-atlas-test` and `rg-atlas`, VNet, NSG, public IP, VM, PostgreSQL, Key Vault, DNS delegation; isolation checks and teardown |
| [cluster-bootstrap.md](cluster-bootstrap.md) | rehearsed on test 2026-12-02 | 3 | on a VM created by `azure-environments.md`: install pinned k3s, Argo CD, External Secrets Operator and cert-manager; apply that stage's AppProject and Application; change the AppProject; read the post-sync smoke test; rebuild a lost node (the node is stateless). Rehearsed before prod. |
| [rollback.md](rollback.md) | rehearsed on test 2026-12-11 (1 min 24 s from the workstation; target ≤ 15 min) | 4 | when to roll back or forward; revert the promotion PR and sync prod by hand; revert a bump in test; drill in test with timing (≤ 15 min) and log |
| [promotion.md](promotion.md) | available, not rehearsed (prod from Phase 9) | 4 | promote test's tags and digests to prod with the `promote` workflow or `scripts/promote.sh`, review, manual sync of `atlas-prod`, verification |
| `backup-restore.md` | TODO | 9 | PostgreSQL point-in-time restore into a disposable server, logical dump restore from Blob, timing the RTO, quarterly drill log |
| `secret-rotation.md` | TODO | 9 | rotate database and OIDC credentials in Key Vault, ESO refresh, rolling restart, verification |
| `teardown.md` | TODO | 3 | pause (deallocate VM, stop PostgreSQL) and full teardown (`az group delete`), plus checking for leftovers: soft-deleted Key Vaults, disks, IPs, budgets |
| `incident-basics.md` | TODO | 9 | where logs are, health endpoints, Argo CD status, who to contact, how to declare and close an incident |

Runbook conventions:
- purpose and scope;
- prerequisites and access needed;
- exact commands, with placeholders in `<angle brackets>` and never real secrets;
- verification steps;
- rollback or abort steps;
- the date it was last rehearsed.

Related: [PLAN-INFRASTRUCTURE-CICD.md](../plan/PLAN-INFRASTRUCTURE-CICD.md), [ADRs](../adr/README.md).
