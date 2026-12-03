# ADR-0013: Admin VPN with WireGuard on the stage VM

- Status: Accepted (2026-12-03)
- Date: 2026-12-03
- Deciders: Repository owner (@hsnrzv); platform engineering (script and review)
- Related: [ADR-0011](0011-separate-test-and-prod-environments.md) (one VM, NSG and public IP per stage),
  [ADR-0012](0012-self-managed-postgresql-for-test.md) (PostgreSQL in k3s for test)

## Context

The cluster's admin surfaces are private: the k3s API server, the Argo CD UI and the test database have no public
endpoint, and NetworkPolicies admit only the workloads that need them. Until now every session needed an SSH tunnel
for the API server plus a `kubectl port-forward` per service (Argo CD, PostgreSQL). The owner asked for one connection
that gives IntelliJ and the browser direct access.

Options considered (prices are list prices, checked 2026-12-03):

| Option | Cost | Notes |
|---|---|---|
| Azure VPN Gateway (point-to-site, Azure VPN Client) | ≈ 130 €/month (VpnGw1); the Basic SKU does not support the Azure VPN Client | more than three times the test budget (40 €/month) |
| Azure Bastion | Basic ≈ 130 €/month; the free Developer SKU offers browser SSH/RDP only, no tunnels to other ports | does not give IntelliJ or the browser a network path |
| Tailscale subnet router on the VM | free personal plan | no inbound port, survives IP changes; a third-party coordination service holds the device list |
| **WireGuard on the VM** | 0 € (kernel module present, ≈ 5 MB memory) | one inbound UDP port allow-listed to the owner's IP, like SSH today |

## Decision

1. **Each stage VM runs a WireGuard server** (`wg-quick@wg0`, UDP 51820), set up and managed by
   `bootstrap/wireguard.sh` (`setup`, `add-peer`, `remove-peer`, `list`). The server key stays on the VM; clients
   generate their own key pair and only their public key is registered. Ranges: test `10.200.0.0/24`, prod
   `10.201.0.0/24`.
2. **The NSG admits UDP 51820 only from the owner's public IP**, like the SSH and HTTPS rules (ADR-0011).
3. **Clients route only the VM, the pod and the service ranges** (`10.1.0.4/32`, `10.42.0.0/16`, `10.43.0.0/16`, plus
   the server's tunnel address); no default route. macOS resolves `*.cluster.local` through CoreDNS with
   `/etc/resolver/cluster.local`.
4. **NetworkPolicies stay the gate.** kube-router evaluates them before flannel masquerades forwarded traffic, so a pod
   sees the peer's tunnel address. Test adds one rule admitting `10.200.0.0/24` to PostgreSQL
   (`environments/test/postgres/networkpolicy-vpn-patch.yaml`); the backend and frontend stay reachable only through
   the ingress. Argo CD's own policy already admits its UI; its login still applies.
5. Prod gets the same server in Phase 9. Reaching the managed PostgreSQL (in the VNet, not the cluster) through the VPN
   is decided then (routing from `wg0` into the delegated subnet, or none).

## Consequences

- One connection replaces the SSH tunnel and every port-forward; the public SSH rule can later be removed in favour of
  SSH over the VPN (`10.1.0.4`).
- A VPN peer is on the cluster network: protection inside it relies on the NetworkPolicies, the kubeconfig credential,
  the Argo CD login and the database password. Peers are revocable at once with `remove-peer`.
- The owner's changing public IP must be updated in one more NSG rule. If that becomes a burden, Tailscale is the
  fallback (no inbound port).
- Test and prod share the k3s address ranges, so a client connects to one stage at a time.
- A rebuilt VM gets a new server key; every device re-registers ([runbooks/admin-vpn.md](../runbooks/admin-vpn.md)).
- Verified 2026-12-03 on test with a WireGuard client in a network namespace on the VM: CoreDNS, Argo CD (`200`), the
  API server (`401` without credentials) and PostgreSQL reachable; PostgreSQL blocked without the policy rule; the
  backend blocked.
