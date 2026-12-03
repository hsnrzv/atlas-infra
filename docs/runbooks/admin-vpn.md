# Runbook: admin VPN (WireGuard on the stage VM)

- Purpose: reach a stage's cluster from the owner's machine (Argo CD UI, `kubectl`, PostgreSQL in IntelliJ, SSH)
  through one VPN connection instead of an SSH tunnel and a `kubectl port-forward` per session
  ([ADR-0013](../adr/0013-admin-vpn-wireguard-on-the-vm.md)).
- Scope: test now (`vm-atlas-test-gwc-001`, VPN range `10.200.0.0/24`); prod in Phase 9 (`10.201.0.0/24`).
- Script: [`bootstrap/wireguard.sh`](../../bootstrap/wireguard.sh).
- Last rehearsed: 2026-12-03 on test (server set up; a WireGuard client in a network namespace on the VM reached CoreDNS,
  Argo CD, the API server and, with the PostgreSQL policy, the database; the backend stayed blocked). Mac client:
  first connection pending.

## What a connected client reaches

| Target | Address | Allowed by |
|---|---|---|
| VM (SSH, k3s API server) | `10.1.0.4` (`:22`, `:6443`) | host; the API still needs the kubeconfig credential |
| CoreDNS | `10.43.0.10` | no policy in `kube-system` |
| Argo CD UI | `https://argocd-server.argocd.svc.cluster.local` | Argo CD's own `argocd-server` NetworkPolicy (open); Argo CD login |
| PostgreSQL (test) | `atlas-postgres.atlas-test.svc.cluster.local:5432` | `environments/test/postgres/networkpolicy-vpn-patch.yaml`; password |
| backend, frontend | — | **blocked** (`default-deny-ingress`; only Traefik may connect). Use `https://test.myatlas.dev` |

The client routes only `10.200.0.1/32`, `10.1.0.4/32`, `10.42.0.0/16` (pods) and `10.43.0.0/16` (services) through
the tunnel; all other traffic, including `https://test.myatlas.dev`, goes the normal way. Test and prod use the same
k3s ranges, so connect to one stage at a time.

## Prerequisites

- The stage VM bootstrapped ([cluster-bootstrap.md](cluster-bootstrap.md)) and SSH access for the first setup.
- macOS: the **WireGuard** app (Mac App Store, by WireGuard Development Team). Not the Azure VPN Client: that one needs
  an Azure VPN Gateway (ADR-0013).

## 1. NSG rule (Azure portal, once)

`nsg-atlas-vm-test-gwc-001` → *Inbound security rules* → *Add*: source *IP Addresses* `<owner-ip>/32`, destination
*Any*, service *Custom*, destination port `51820`, protocol **UDP**, action *Allow*, priority `130`, name
`Allow-WireGuard-Owner`. When your public IP changes, update this rule together with the others (SSH, 80, 443).

## 2. Server (on the VM, once; re-running is safe)

```sh
cd ~/atlas-infra && git pull
sudo STAGE=test ./bootstrap/wireguard.sh
```

It installs `wireguard-tools`, creates the server key in `/etc/wireguard` (it never leaves the VM) and starts
`wg-quick@wg0` on UDP 51820 (enabled at boot).

## 3. Client (per device)

1. WireGuard app → *+* → **Add Empty Tunnel…**, name `atlas-test`. The app generates the key pair; copy the
   **public key** shown under the name. The private key stays on the Mac.
2. On the VM, register the device (a short name per device, e.g. `mac`):

   ```sh
   sudo STAGE=test ./bootstrap/wireguard.sh add-peer mac '<public-key>'
   ```

3. The script prints `[Interface] Address …` and a `[Peer]` section. In the app, keep the generated
   `PrivateKey = …` line and replace everything else with the printed lines. Save, then **Activate**.

## 4. Cluster DNS on the Mac (once)

macOS sends only `*.cluster.local` to CoreDNS; everything else keeps using your normal DNS:

```sh
sudo mkdir -p /etc/resolver
printf 'nameserver 10.43.0.10\n' | sudo tee /etc/resolver/cluster.local
```

Check with `dscacheutil -q host -a name argocd-server.argocd.svc.cluster.local` (not `dig`, which bypasses
`/etc/resolver`). Browsers with their own DNS-over-HTTPS (Firefox) may ignore it: use Safari or Chrome, or the
service IP (`kubectl -n argocd get svc argocd-server`).

## 5. Use it

```sh
# kubectl without a tunnel (once): point the kubeconfig at the VM's private address (in the certificate's SANs).
kubectl --kubeconfig ~/.kube/atlas-test.yaml config set-cluster default --server=https://10.1.0.4:6443
KUBECONFIG=~/.kube/atlas-test.yaml kubectl get nodes

ssh -i ~/.ssh/atlas-test azureuser@10.1.0.4     # SSH over the VPN
```

- Argo CD: `https://argocd-server.argocd.svc.cluster.local` (self-signed certificate, as before with port-forward).
- IntelliJ → Database → *+* → PostgreSQL: host `atlas-postgres.atlas-test.svc.cluster.local`, port `5432`, database
  `atlas`, user `atlas`, password from Key Vault `atlas-postgres-password` (or
  `kubectl -n atlas-test get secret atlas-postgres -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 -d`). Flyway owns the
  schema: read, do not change tables by hand.

## Verification

```sh
sudo wg show                                    # on the VM: peer listed, "latest handshake" a few seconds ago
ping -c1 10.200.0.1                             # on the Mac, tunnel active
nc -z atlas-postgres.atlas-test.svc.cluster.local 5432
curl -sk -o /dev/null -w '%{http_code}\n' https://argocd-server.argocd.svc.cluster.local   # 200
```

No handshake: check the NSG rule (UDP, current public IP), `systemctl status wg-quick@wg0` on the VM, and that the
app's `Endpoint` resolves to the VM's public IP.

## Peers: list, remove, lost device

```sh
sudo STAGE=test ./bootstrap/wireguard.sh list
sudo STAGE=test ./bootstrap/wireguard.sh remove-peer mac      # takes effect immediately
```

Lost or replaced device: remove its peer; add the new device with its own key. Replacing a peer with the same name
keeps its tunnel address.

## Rollback

```sh
sudo systemctl disable --now wg-quick@wg0
sudo rm -rf /etc/wireguard /etc/sysctl.d/90-atlas-wireguard.conf && sudo apt-get remove -y wireguard-tools
```

Then delete the NSG rule `Allow-WireGuard-Owner`. The PostgreSQL policy patch admits only the VPN range, so it is
harmless without the VPN; remove it in a PR if the VPN is dropped for good. A rebuilt VM gets a new server key: run §2,
then §3 for every device.
