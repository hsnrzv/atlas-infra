#!/usr/bin/env bash
# Bootstrap one stage's k3s cluster on its Azure VM (docs/runbooks/cluster-bootstrap.md).
#
#   sudo STAGE=test ./bootstrap/install.sh
#
# Installs pinned versions of k3s (with its bundled Traefik), Argo CD, cert-manager and the External Secrets
# Operator, then applies only this stage's AppProject. The Application is applied separately once the database,
# secrets and TLS exist. Re-running the script is safe: every step converges to the pinned state.
set -euo pipefail

# Pinned versions. Upgrade test first, then prod with the same values (ADR-0011 §4).
K3S_VERSION="v1.37.2+k3s1"
ARGOCD_VERSION="v3.6.3"
CERT_MANAGER_CHART_VERSION="v1.21.3"
ESO_CHART_VERSION="2.15.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STAGE="${STAGE:-}"
K3S_CONFIG=/etc/rancher/k3s/config.yaml
K3S_MANIFESTS=/var/lib/rancher/k3s/server/manifests
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

log() { printf '\n==> %s\n' "$*"; }
die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# Waits until a namespaced object exists; the API server and HelmChart installs become ready asynchronously.
wait_for() {
  local namespace="$1" kind="$2" name="$3" seconds="${4:-300}"
  local waited=0
  until kubectl -n "$namespace" get "$kind" "$name" >/dev/null 2>&1; do
    ((waited >= seconds)) && die "timed out waiting for $kind/$name in $namespace"
    sleep 5
    waited=$((waited + 5))
  done
}

[[ "$(id -u)" -eq 0 ]] || die "run as root (sudo)"
[[ "$STAGE" == "test" || "$STAGE" == "prod" ]] || die "set STAGE=test or STAGE=prod"
[[ -f "$ROOT_DIR/argocd/projects/atlas-$STAGE.yaml" ]] || die "run from an atlas-infra checkout"

log "k3s $K3S_VERSION"
mkdir -p /etc/rancher/k3s
cat >"$K3S_CONFIG" <<EOF
# Written by atlas-infra bootstrap/install.sh; change it there, not here.
node-name: vm-atlas-${STAGE}-gwc-001
write-kubeconfig-mode: "0600"
secrets-encryption: true
EOF
installed_version="$(k3s --version 2>/dev/null | awk 'NR == 1 {print $3}' || true)"
if [[ "$installed_version" != "$K3S_VERSION" ]]; then
  curl -fsSL "https://raw.githubusercontent.com/k3s-io/k3s/${K3S_VERSION}/install.sh" |
    INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_EXEC="server" sh -
else
  systemctl restart k3s
fi
wait_for default serviceaccount default
kubectl wait --for=condition=Ready node --all --timeout=300s

log "cert-manager $CERT_MANAGER_CHART_VERSION and External Secrets Operator $ESO_CHART_VERSION (k3s HelmChart)"
# k3s applies every file in this directory at start-up and on change; its helm-controller installs the charts.
mkdir -p "$K3S_MANIFESTS"
cat >"$K3S_MANIFESTS/atlas-cert-manager.yaml" <<EOF
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: cert-manager
  namespace: kube-system
spec:
  repo: https://charts.jetstack.io
  chart: cert-manager
  version: ${CERT_MANAGER_CHART_VERSION}
  targetNamespace: cert-manager
  createNamespace: true
  valuesContent: |-
    crds:
      enabled: true
      keep: true
EOF
cat >"$K3S_MANIFESTS/atlas-external-secrets.yaml" <<EOF
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: external-secrets
  namespace: kube-system
spec:
  repo: https://charts.external-secrets.io
  chart: external-secrets
  version: ${ESO_CHART_VERSION}
  targetNamespace: external-secrets
  createNamespace: true
  valuesContent: |-
    installCRDs: true
EOF

log "Argo CD $ARGOCD_VERSION"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
# Not used: SSO (Dex), notifications and ApplicationSets. Scaling them to 0 saves memory on the 4 GiB test node.
kubectl -n argocd scale deployment argocd-dex-server argocd-notifications-controller \
  argocd-applicationset-controller --replicas=0

log "waiting for rollouts"
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=600s
for deployment in argocd-server argocd-repo-server argocd-redis; do
  kubectl -n argocd rollout status "deployment/$deployment" --timeout=600s
done
for deployment in cert-manager cert-manager-webhook cert-manager-cainjector; do
  wait_for cert-manager deployment "$deployment" 600
  kubectl -n cert-manager rollout status "deployment/$deployment" --timeout=600s
done
for deployment in external-secrets external-secrets-webhook external-secrets-cert-controller; do
  wait_for external-secrets deployment "$deployment" 600
  kubectl -n external-secrets rollout status "deployment/$deployment" --timeout=600s
done

log "AppProject atlas-$STAGE (the Application follows in the runbook)"
kubectl apply -f "$ROOT_DIR/argocd/projects/atlas-$STAGE.yaml"

log "done"
kubectl get nodes -o wide
printf '\nArgo CD initial admin password:\n  sudo k3s kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath=%s | base64 -d\n' \
  "'{.data.password}'"
