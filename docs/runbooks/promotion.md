# Runbook: promote test → prod

- Purpose: run in prod exactly the image bytes that were accepted on test. A promotion is a PR in `atlas-infra` that
  copies `newTag` and `digest` of the backend and frontend from `environments/test/kustomization.yaml` into
  `environments/prod/kustomization.yaml`, followed by a manual sync of the Argo CD Application `atlas-prod`
  ([ADR-0007](../adr/0007-image-publishing-and-promotion.md) §5, [ADR-0010](../adr/0010-three-stages-local-test-prod.md)).
- Scope: the image pins of prod. Changes to prod manifests (resources, replicas, policies) go through ordinary PRs.
  Undoing a promotion is [rollback.md](rollback.md).
- Tools: [`scripts/promote.sh`](../../scripts/promote.sh) edits the prod overlay and prints a summary;
  [`.github/workflows/promote.yml`](../../.github/workflows/promote.yml) runs it and opens the PR.
- Last rehearsed: never. The workflow is rehearsed up to the PR (step 2) on its first run; the sync (step 4) when prod
  exists (Phase 9). `scripts/promote.sh` was tested locally on 2026-12-04 against GHCR and the current test pins.

## Prerequisites

- test is Synced and Healthy on the commit you promote, its last PostSync smoke test passed
  ([cluster-bootstrap.md](cluster-bootstrap.md) "Post-sync smoke test"), and the e2e suite is green against test
  (`npm run e2e:test-stage` in `atlas`, INF-4.5).
- No open bump PR is about to change test: the workflow reads test's pins on `main` at the time it runs.
- Database migrations between the image prod runs and the new one are backward compatible (expand/contract,
  [ADR-0008](../adr/0008-database-migration-execution.md)): the previous backend must still work on the new schema,
  otherwise a rollback is impossible. Check `git log` of `src/main/resources/db/migration` in `atlas-microservices`.
- Repository settings (once): Settings → Actions → General → Workflow permissions → **Allow GitHub Actions to create
  and approve pull requests**. Without it the workflow fails at `gh pr create`.
- For step 4: access to the prod cluster (SSH tunnel, [cluster-bootstrap.md](cluster-bootstrap.md) §4) and an Argo
  CD login. Prod does not exist before Phase 9; until then the procedure ends after step 3.

## 1. Choose what to promote

| Promote | Input `version` | Result in prod |
|---|---|---|
| test's images as they are | empty | `newTag: main-<sha>` + test's digest |
| a release | `X.Y.Z` | `newTag: X.Y.Z` + test's digest. The tag must already exist in GHCR and point at the same digest; the release workflow that adds it (`docker buildx imagetools create`, ADR-0007 §2) does not exist in the app repos yet |

Input `images` limits the promotion to some images, e.g. `atlas-backend`; empty promotes all prod images (backend and
frontend). Images test uses only for itself (PostgreSQL, curl) are never promoted.

## 2. Open the promotion PR

GitHub → `atlas-infra` → Actions → **promote** → Run workflow (branch `main`), or:

```sh
gh workflow run promote.yml -R hsnrzv/atlas-infra -f version=<X.Y.Z or empty> -f images=<names or empty>
gh run watch -R hsnrzv/atlas-infra "$(gh run list -R hsnrzv/atlas-infra -w promote.yml -L 1 --json databaseId -q '.[0].databaseId')"
```

The workflow:
1. runs `scripts/promote.sh`, which resolves every image first and changes nothing if one fails: test's digest must
   exist in GHCR, and the tag must resolve to that digest;
2. ends with a notice and no PR when prod already runs these images;
3. otherwise force-pushes branch `promote/prod`, opens or updates the PR `chore(prod): promote …` with a before/after
   table and a checklist, and dispatches `manifests-ci` on the branch (PRs opened with `GITHUB_TOKEN` start no
   workflows), so the required check "Render & validate manifests" reports on the PR.

Locally, the same without GitHub Actions:

```sh
git switch main && git pull
scripts/promote.sh [X.Y.Z]          # IMAGES=atlas-backend to limit; VERIFY_REGISTRY=0 only when offline
git diff environments/prod
REQUIRE_KUBECONFORM=1 scripts/validate.sh
git switch -c promote/prod-<date> && git commit -am "chore(prod): promote <what>" && gh pr create --fill
```

## 3. Review and merge

- The diff touches only `images:` in `environments/prod/kustomization.yaml`; every image has `newTag` and `digest`.
- The digests equal the ones in `environments/test/kustomization.yaml` on `main`.
- "Render & validate manifests" is green (prod images must be digest-pinned).
- Tick the checklist in the PR body, approve as CODEOWNER and squash-merge. Note the merge commit SHA: rollback
  reverts it.

Merging changes nothing in the cluster: `atlas-prod` has no automated sync and shows **OutOfSync**.

## 4. Sync prod

In the Argo CD UI (`kubectl -n argocd port-forward svc/argocd-server 8080:443` through the tunnel): Applications →
`atlas-prod` → **App Diff** (only the two Deployments' images change) → **Sync** → Synchronize. Do not tick Prune
or Force.

Without the UI, request the same sync with kubectl:

```sh
kubectl -n argocd patch application atlas-prod --type merge \
  -p '{"operation":{"initiatedBy":{"username":"<you>"},"sync":{"revision":"main"}}}'
kubectl -n argocd get application atlas-prod -w     # until Synced, Healthy
```

## 5. Verify

```sh
kubectl -n atlas-prod get deploy -o custom-columns='NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,READY:.status.readyReplicas'
kubectl -n atlas-prod rollout status deploy/atlas-backend --timeout=5m
kubectl -n atlas-prod rollout status deploy/atlas-frontend --timeout=2m
PUBLIC_URL=https://<prod host> sh apps/smoke-test/base/smoke-test.sh
```

- The images end in the promoted digests.
- The smoke test passes. prod has no PostSync smoke Job yet: the AppProject `atlas-prod` does not allow `batch/Job`
  and the prod overlay does not include `apps/smoke-test` (Phase 9, together with the migration Job of ADR-0008).
- The backend log shows Flyway at the expected schema version and no errors.

## Abort

- Before the merge: close the PR and delete the branch `promote/prod`. Nothing has changed.
- After the merge, before the sync: revert the merge commit through a PR ([rollback.md](rollback.md) §1); prod never
  ran the images.
- After the sync: [rollback.md](rollback.md).

## Log

| Date | From test commit | Images (tag) | PR | Synced by | Verification |
|---|---|---|---|---|---|
