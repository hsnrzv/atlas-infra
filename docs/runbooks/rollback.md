# Runbook: roll back a deployment

- Purpose: put a stage back on the images it ran before a bad promotion (prod) or bump (test), through Git, within
  15 minutes ([PLAN](../plan/PLAN-INFRASTRUCTURE-CICD.md) Phase 4 exit criterion), and rehearse it in test.
- Rule ([ADR-0007](../adr/0007-image-publishing-and-promotion.md) §6): rollback = **revert the PR that changed the
  image pins**, then sync. Git stays the source of truth; do not edit Deployments with `kubectl` and do not use the
  Argo CD "History and Rollback" button (it is disabled for `atlas-test`, which syncs automatically, and leaves
  `atlas-prod` OutOfSync against `main`).
- Scope: application images. Prod manifest changes are reverted the same way. Data is not rolled back here
  (point-in-time restore is `backup-restore.md`, Phase 9).
- Last rehearsed: 2026-12-11 on test (§3), two runs: the rollback (revert of #42) took 23 min because `gh` is not
  installed on the VM; the restore (revert of #43) from the workstation took 1 min 24 s. See the log.

## When to roll back and when to roll forward

| Situation | Action |
|---|---|
| New image is broken (errors, failed smoke test, wrong behaviour) and its migrations were expand-only | **Roll back** (§1 prod, §2 test) |
| A migration itself is faulty (wrong data, failed or partial DDL) | **Roll forward** with a fix migration in a new image; the previous image cannot repair the schema |
| A migration contracted the schema (dropped or renamed what the previous image uses) | **Roll forward**; this breaks ADR-0008 (expand/contract) and must be caught in review before promotion |
| Data was lost or corrupted | Stop writes, then point-in-time restore (`backup-restore.md`, Phase 9) as the last resort: it loses every write after the restore point |

Flyway never runs down-migrations. An older backend starts on a newer schema because Flyway ignores applied migrations
it does not know (`ignoreMigrationPatterns` default `*:future`), and Hibernate (`ddl-auto: validate`) accepts extra
tables and columns. The older code must only not depend on what the newer migrations changed, which is what
expand/contract guarantees.

## Prerequisites

- `gh` logged in with write access to `hsnrzv/atlas-infra` **on your workstation** (it is not installed on the VMs),
  and CODEOWNERS approval rights (`@hsnrzv`). Check `gh auth status` before you start the clock.
- Cluster access: `kubectl` through the SSH tunnel ([cluster-bootstrap.md](cluster-bootstrap.md) §4), or an SSH
  session on the VM, where every `kubectl` below needs `sudo` (the k3s kubeconfig is root-only). Keep a workstation
  shell (for `gh`) and a cluster shell open side by side.
- The previous image still exists in GHCR. Referenced images are never deleted within 90 days (ADR-0007 §6).
- Pause merges to `atlas-infra` `main` that touch the same stage (bump PRs auto-merge in test: disable auto-merge on
  open bump PRs, or let them land before you start).

## 1. Prod: revert the promotion

1. Find the promotion PR: `gh pr list -R hsnrzv/atlas-infra --state merged --search "promote in:title" -L 5`.
2. Revert it and merge the revert after "Render & validate manifests" is green:

   ```sh
   gh pr revert <number> -R hsnrzv/atlas-infra --title "revert(prod): <reason>"
   gh pr view <revert-number> -R hsnrzv/atlas-infra --json files,statusCheckRollup
   gh pr merge <revert-number> -R hsnrzv/atlas-infra --squash
   ```

   Or locally: `git revert <merge-commit>` on a branch, push, `gh pr create`. The diff must restore the previous
   `newTag` and `digest` only; prod still requires a digest (`validate.sh`).
3. Sync `atlas-prod` by hand as in [promotion.md](promotion.md) §4 and verify as in §5 there: the Deployments show the
   previous digests, the rollouts finish, the smoke test passes.

If the merged promotion was never synced, the revert alone is enough; sync anyway so the Application is Synced on the
new `main`.

## 2. Test: revert the bump

Bump PRs are titled `chore(test): bump atlas-<image> to main-<sha>`. Revert the newest one of the broken image:

```sh
gh pr list -R hsnrzv/atlas-infra --state merged --search "bump atlas-backend in:title" -L 3
gh pr revert <number> -R hsnrzv/atlas-infra --title "revert(test): <reason>"
gh pr merge <revert-number> -R hsnrzv/atlas-infra --squash    # after the required check is green
```

`atlas-test` syncs by itself (polling interval up to 3 minutes; Refresh in the UI is faster). The sync ends with the
PostSync smoke Job; a failing Job fails the sync. The next bump of that image replaces the pin again, so fix the
cause in the app repo (or revert the commit there) before the next merge to its `main`.

## 3. Drill in test

Goal: measure from "decision to roll back" to "previous image serves and the smoke test passed", target ≤ 15 minutes,
and prove that the previous backend starts against the current schema.

Choose the newest bump PR of the backend whose previous image is still in GHCR; check the pins first:

```sh
gh pr diff <number> -R hsnrzv/atlas-infra       # previous and new newTag + digest
```

Prefer a bump whose images differ only in docs or build files: the drill then exercises the mechanics without
changing behaviour. The 2026-12-11 drill reverted #42 (`main-c1049a0dc31e` → `main-a7436f0f11bb`; docs-only backend
changes, no migrations). Revert the PR from your workstation, never from the VM.

1. Note the start time `T0` and the current state:

   ```sh
   kubectl -n atlas-test get deploy atlas-backend -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
   kubectl -n argocd get application atlas-test -o jsonpath='{.status.sync.revision} {.status.health.status}'; echo
   ```

2. Roll back as in §2 (revert, wait for the check, merge).
3. Watch the rollout and the hook:

   ```sh
   kubectl -n argocd annotate application atlas-test argocd.argoproj.io/refresh=normal --overwrite  # skip polling
   kubectl -n argocd get application atlas-test -w            # Synced on the revert commit, Healthy
   kubectl -n atlas-test rollout status deploy/atlas-backend --timeout=5m
   kubectl -n atlas-test get deploy atlas-backend -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
   kubectl -n atlas-test logs job/atlas-smoke-test | tail -5   # all checks passed
   kubectl -n atlas-test logs deploy/atlas-backend | grep -i flyway
   ```

   The image ends in the previous digest; the Job log ends without failures; Flyway reports the schema as up to date
   (no migration attempted) and neither Flyway nor Hibernate reports a validation error.
4. Note the end time `T1`. Optionally confirm from an allow-listed machine:
   `PUBLIC_URL=https://test.myatlas.dev sh apps/smoke-test/base/smoke-test.sh` and
   `npm run e2e:test-stage` in `atlas`.
5. Restore: revert the revert PR (`gh pr revert <revert-number>`), merge it, and check that test is back on the
   current digest and the smoke Job passed again.
6. Add a row to the log below with `T1 − T0`. If it took longer than 15 minutes, note where the time went (check,
   review, Argo CD polling, rollout, hook) and open an issue.

## Abort

- Before merging the revert: close the revert PR.
- If the previous image does not become Ready (crash loop, Flyway validation error): roll forward instead. Revert the
  revert to return to the current image, then fix it in the app repo. In prod, sync again after the merge.

## Log

| Date | Stage | Reverted PR | From → to | T1 − T0 | By | Notes |
|---|---|---|---|---|---|---|
| 2026-12-11 | test | #42 (revert #43) | backend `main-c1049a0dc31e` (`3ba84419…4b5f`) → `main-a7436f0f11bb` (`79fa302b…4b18`) | 23 min (14:22:31 → 14:45:29 UTC) — **target missed** | @hsnrzv | 15 min to open the revert PR (`gh` missing on the VM; opened from the workstation at 14:37:36); check + merge 4 min (14:41:32); with the refresh annotation the old backend started 40 s after the merge; Flyway validated 12 migrations, schema `atlas` at version 11 up to date, no migration; no Hibernate validation error; smoke Job passed. Revert PR to verified ≈ 8 min. Restore (revert of #43) pending, to be timed as the second run |
| 2026-12-11 | test | #43 (revert #44), restore after the first run | backend `main-a7436f0f11bb` (`79fa302b…4b18`) → `main-c1049a0dc31e` (`3ba84419…4b5f`) | 1 min 24 s (14:51:04 → 14:52:28 UTC) — **met** | Copilot for @hsnrzv | `gh` on the workstation, `sudo kubectl` over SSH: PR opened 14:51:07; required check green 14:51:40; merged 14:51:44; with the refresh annotation the Deployment had the new image 14:51:50; rollout complete 14:52:14; new PostSync smoke Job (created 14:52:14) passed 14:52:27; Flyway validated 12 migrations, schema up to date; Synced/Healthy on `9459fe3`; external smoke test passed |
