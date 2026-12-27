# Runbook: bootstrap a stage cluster (k3s, Argo CD, cert-manager, External Secrets Operator)

- Purpose: turn the VM of a stage into a k3s cluster with pinned versions of Argo CD, cert-manager and the External
  Secrets Operator (ESO), and connect it to Git with that stage's AppProject. The same procedure rebuilds a lost node:
  the node is stateless ([ADR-0003](../adr/0003-kubernetes-platform.md) §3).
- Scope: everything on the VM. The Azure resources are [azure-environments.md](azure-environments.md); the
  SecretStore and ExternalSecrets are roadmap item INF-3.5. The Let's Encrypt ClusterIssuer (INF-3.6) is created by
  the script, because its Azure subscription and client IDs are read on the VM and not committed.
- Script: [`bootstrap/install.sh`](../../bootstrap/install.sh). The pinned versions are at its top.
- Last rehearsed: 2026-12-02 on test (§1–§4; first run, see the log). Prod: never.

## Prerequisites

- The stage's VM from [azure-environments.md](azure-environments.md) step 7 (test) or §3.3 (prod), with its
  user-assigned managed identity `id-atlas-<stage>-gwc-001` attached and *DNS Zone Contributor* on the stage's zone
  (the script reads the identity's client ID from IMDS and stops if it is missing).
- SSH to the VM: your IP is allowed on port 22 by the subnet NSG, and you have the private key
  (`ssh -i ~/.ssh/atlas-test azureuser@<vm-ip>`).
- On your machine: `kubectl` (any recent version).

The Kubernetes API (port 6443) is never opened in the NSG. You reach it through an SSH tunnel (§4).

## 1. Prepare the VM

```sh
ssh -i ~/.ssh/atlas-<stage> azureuser@<vm-ip>
sudo apt-get update && sudo apt-get -y full-upgrade
[ -f /var/run/reboot-required ] && sudo reboot
```

Ubuntu installs security updates automatically (`unattended-upgrades`). Reboots are manual: check
`/var/run/reboot-required` weekly and reboot; k3s and all workloads start again on their own.

## 2. Run the bootstrap

```sh
git clone --depth 1 https://github.com/hsnrzv/atlas-infra.git
cd atlas-infra
sudo STAGE=<stage> ./bootstrap/install.sh     # STAGE=test or STAGE=prod
```

The script takes about 3–10 minutes (3 on the first test run). It:
1. writes `/etc/rancher/k3s/config.yaml` (node name, kubeconfig readable by root only, encrypted Secrets at rest);
2. installs the pinned k3s with its bundled Traefik, ServiceLB, metrics-server and NetworkPolicy controller;
3. puts `HelmChart` manifests for cert-manager and ESO into `/var/lib/rancher/k3s/server/manifests/`, where the k3s
   helm-controller installs them, and a `HelmChartConfig` that sets the bundled Traefik's Service to
   `externalTrafficPolicy: Local`, so Traefik sees the client address (the rate limit on `/api/auth/**` counts per
   client; ServiceLB would otherwise forward through the cluster IP and hide it);
4. installs Argo CD from its pinned `install.yaml` and scales the unused Dex, notifications and ApplicationSet
   controllers to 0;
5. waits for every rollout;
6. creates the ClusterIssuer `letsencrypt`: Let's Encrypt, DNS-01 on the stage's Azure DNS zone (`test.myatlas.dev`
   or `myatlas.dev`), authenticated as the VM's identity. The subscription, resource group and client ID come from
   the VM's instance metadata (IMDS), so they are not in this public repository. A ClusterIssuer, because
   cert-manager accepts managed identity credentials only for ClusterIssuers by default;
7. applies **only** `argocd/projects/atlas-<stage>.yaml`.

Re-running it is safe; it converges to the pinned versions.

## 3. Verify on the VM

```sh
sudo kubectl get nodes -o wide                    # one node, Ready, the pinned version
sudo kubectl get pods -A                          # all Running or Completed
sudo kubectl -n kube-system get helmcharts        # traefik, cert-manager, external-secrets
sudo kubectl -n kube-system get svc traefik -o jsonpath='{.spec.externalTrafficPolicy}'; echo   # Local
sudo kubectl -n argocd get appprojects            # default and atlas-<stage>
sudo kubectl top node && free -m                  # note memory use; record it in the log below
```

## 4. Access from your machine

```sh
ssh -i ~/.ssh/atlas-<stage> azureuser@<vm-ip> sudo cat /etc/rancher/k3s/k3s.yaml > ~/.kube/atlas-<stage>.yaml
chmod 600 ~/.kube/atlas-<stage>.yaml
ssh -i ~/.ssh/atlas-<stage> -f -N -o ExitOnForwardFailure=yes -L 6443:127.0.0.1:6443 azureuser@<vm-ip>   # tunnel
export KUBECONFIG=~/.kube/atlas-<stage>.yaml
kubectl get nodes
```

`-f` puts the tunnel in the background only once the forward works (with `&`, `kubectl` can start too early and get
"connection refused"). The kubeconfig points to `127.0.0.1:6443`. Close the tunnel with
`kill $(lsof -ti tcp:6443 -sTCP:LISTEN)`.

The kubeconfig is a cluster-admin credential: keep it out of Git (`.gitignore` excludes kubeconfigs) and do not
share it. Use one tunnel at a time, because test and prod both listen on local port 6443.

Argo CD UI:

```sh
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

Open `https://localhost:8080` and accept the self-signed certificate. Log in as `admin`, change the password
(User Info → Update password), store it in your password manager, then delete the initial secret:
`kubectl -n argocd delete secret argocd-initial-admin-secret`.

## 5. Connect the stage (after the Key Vault secrets exist)

The backend needs the Secret `atlas-backend-db` (INF-3.4, INF-3.5), which ESO creates from Key Vault. On test the
Application also brings PostgreSQL (`atlas-postgres`, [ADR-0012](../adr/0012-self-managed-postgresql-for-test.md));
create the Key Vault secret `atlas-postgres-password` first ([azure-environments.md](azure-environments.md) §2). The Ingress certificate `atlas-tls` is requested on the
first sync: the Ingress annotation `cert-manager.io/cluster-issuer: letsencrypt` points at the ClusterIssuer from §2. On test you may apply the Application before
the database exists, to check TLS and the frontend early; the backend then waits in `CreateContainerConfigError`
until the Secret appears. Apply the Application:

```sh
kubectl apply -f argocd/applications/atlas-<stage>.yaml
kubectl -n argocd get application atlas-<stage>    # Synced, Healthy
```

Check the certificate (DNS-01 takes 1–3 minutes):

```sh
kubectl get clusterissuer letsencrypt                         # Ready
kubectl -n atlas-<stage> get certificate,challenges            # Certificate atlas-tls Ready
curl -sI https://test.myatlas.dev | head -1                     # from an allow-listed IP; no certificate error
```

## Change the AppProject

Argo CD does not manage the AppProject: the cluster has the copy applied by §2. A PR that adds a resource kind to
`argocd/projects/atlas-<stage>.yaml` (for example `batch/Job` for the smoke test, INF-4.3) must be applied **before**
it is merged; otherwise the sync of the new kind fails with "resource … is not permitted in project".

```sh
git switch <pr-branch>
kubectl apply -f argocd/projects/atlas-<stage>.yaml
kubectl -n argocd get appproject atlas-<stage> -o jsonpath='{.spec.namespaceResourceWhitelist}'; echo
```

Adding a kind is harmless while the Application does not render it yet. If the PR is abandoned, apply the file from
`main` again.

If the PR was merged first, every sync of the stage fails as a whole (nothing new is applied, the running pods stay)
and Argo CD stops retrying that commit. Apply the file from `main`, then request a sync:

```sh
sudo kubectl apply -f argocd/projects/atlas-<stage>.yaml          # on the VM; kubectl through the tunnel needs no sudo
sudo kubectl -n argocd patch application atlas-<stage> --type merge \
  -p '{"operation":{"initiatedBy":{"username":"<you>"},"sync":{"revision":"main"}}}'
sudo kubectl -n argocd get application atlas-<stage>               # Synced, Healthy
```

## Post-sync smoke test (test)

Every sync of `atlas-test` ends with the PostSync hook Job `atlas-smoke-test` (`apps/smoke-test/base`). A failing Job
fails the sync: the Application shows "Sync failed" and Argo CD retries. The last Job and its log stay until the next
sync:

```sh
kubectl -n atlas-test get job atlas-smoke-test
kubectl -n atlas-test logs job/atlas-smoke-test
```

The same checks run from an allow-listed workstation (without the in-cluster Service checks):

```sh
PUBLIC_URL=https://test.myatlas.dev sh apps/smoke-test/base/smoke-test.sh
```

## Upgrades

1. Change the pins at the top of `bootstrap/install.sh` in a PR; read the release notes of each component.
2. After the merge, run §2 again on **test** and verify §3.
3. Run it on prod with the same commit (ADR-0011 §4).

k3s supports upgrading one minor version at a time; go through each minor in turn.

## Rebuild a lost node

1. Delete and recreate the VM with the same settings ([azure-environments.md](azure-environments.md) step 7). The
   public IP, identity and Key Vault survive, because they are separate resources; so does the prod database. The
   **test database lives on the VM disk** (ADR-0012): a rebuilt test node starts with an empty database.
2. Run §1–§5. Argo CD syncs the stage from Git; ESO reads the secrets again; cert-manager issues a new certificate.
   Let's Encrypt allows 5 duplicate certificates per week, so avoid repeated rebuilds in one week.
3. Record the time it took in the log below (target ≤ 2 hours, [PLAN](../plan/PLAN-INFRASTRUCTURE-CICD.md)).

## Abort or remove

`sudo /usr/local/bin/k3s-uninstall.sh` removes k3s and everything in the cluster. Then run §2 again.

## Log

| Date | Stage | Action | Duration | Memory used after bootstrap | Notes |
|---|---|---|---|---|---|
| 2026-12-02 | test | first bootstrap on `vm-atlas-test-gwc-001` (B2ls_v2, Ubuntu 24.04.5, kernel 7.0.0-1020-azure) | ≈ 3 min | 1972 MiB of 3855 MiB (1882 MiB available), CPU 3 % idle | all pods Running or Completed at the first run; AppProject `atlas-test` created; node Ready on k3s v1.37.2+k3s1; §4 tunnel and Argo CD login worked, admin password changed, initial secret deleted. The app's limits (backend 1 GiB, frontend 64 MiB) fit; a backend rollout with `maxSurge: 1` briefly runs two backends, so watch for OOM kills on the first syncs |
| 2026-12-02 | test | re-run for the ClusterIssuer (INF-3.6) | | | the first test Issuer had the subscription and client IDs committed and, being namespaced, could not use the managed identity; the script now creates a ClusterIssuer from IMDS. Server-side dry run on test passed (zone `test.myatlas.dev`, `rg-atlas-test`) |
| 2026-12-02 | test | ClusterIssuer re-run and first Application sync (§5) | ≈ 1 min to a certificate | | ClusterIssuer Ready; `atlas-tls` issued by Let's Encrypt (DNS-01) for `test.myatlas.dev`; frontend Running; backend in `CreateContainerConfigError` until `atlas-backend-db` exists, as expected |
| 2026-12-03 | test | Key Vault secret + sync of PostgreSQL and ExternalSecrets (§5, ADR-0012) | ≈ 1 min | | ExternalSecrets `SecretSynced`; `atlas-postgres-0` Running, PVC Bound; backend connects, Flyway validates; backend start-up then stops without a JWT issuer (R-2) |
| 2026-12-03 | test | JWT issuer/audience (Entra External ID tenant "Atlas Test") + NetworkPolicy check with temporary pods | ≈ 3 min to backend Ready | ≈ 1.3 GiB available; backend 276 MiB, postgres 54 MiB | Application Synced/Healthy; frontend `200`, `/api` `401`; egress/ingress policies enforced (see roadmap INF-3.7) |
| 2026-12-03 | test | AppProject `atlas-test` + `batch/Job` applied after INF-4.3 was merged (§ Change the AppProject), manual sync | ≈ 2 min | | sync had stopped on the not-permitted Job; after the apply and a sync: Synced, Healthy; first PostSync `atlas-smoke-test` passed all 5 checks (Services, Ingress + TLS + CSP, `/api` 401, forged token 401) |
