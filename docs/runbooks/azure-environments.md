# Runbook: create the Azure environments (test now, prod in Phase 9)

- Purpose: create the Azure resources of the `test` and `prod` stages as decided in
  [ADR-0011](../adr/0011-separate-test-and-prod-environments.md). Test uses the free quotas and prod uses paid sizes.
  The two stages share no network, server, vault or identity.
- Scope: Azure resources only. Installing k3s, Argo CD, External Secrets Operator and cert-manager on a VM is
  `cluster-bootstrap.md` (Phase 3).
- Last rehearsed: never. Progress of the first run: on 2026-12-01 both resource groups, VNets, NSGs and public IPs
  exist (test and prod). The prod network was created before Phase 9; only its public IP costs money (3.29 €/month).
  The subscription was upgraded to pay-as-you-go, the B-series vCPU quotas were raised (§1), and the test VM was
  created as Standard_B2ls_v2 because B2als_v2 was not offered. The Key Vault exists (§2 step 9). On 2026-12-02 the
  zones `myatlas.dev` and `test.myatlas.dev` were created and delegated (§3.1, §3.2), the name servers were switched
  at IONOS, the identity was checked from the VM (§4), and Let's Encrypt issued the test certificate. Flexible Server
  B1ms was not offered in any region, so test runs PostgreSQL in k3s ([ADR-0012](../adr/0012-self-managed-postgresql-for-test.md), step 8).
- Subnet names are the same in both VNets (`snet-atlas-vm`, `snet-atlas-psql`); the VNet name carries the stage. In
  the test VNet, `snet-atlas-psql` stays unused since ADR-0012 (it costs nothing).

## Prerequisites

- A Microsoft account for the Azure free account, plus a payment card for verification.
- The domain `myatlas.dev`, bought at IONOS. Prod serves `myatlas.dev`, test serves `test.myatlas.dev`.
  The registrar must let you set your own name servers.
- Your public IPv4 address, written below as `<owner-ip>`. Check it with `curl -4 ifconfig.me`. Add a second address
  if you work from two places.
- Azure CLI 2.60 or later (`az login`). Every step also works in the portal; the settings are what matters.

Names follow `<type>-atlas-<stage>-gwc-001` (`gwc` = Germany West Central). Key Vault and storage-account names are
global; if one is taken, change the suffix and use the new name everywhere.

## 1. Subscription (once)

1. Create the Azure **free account**. Upgrade to **pay-as-you-go** before the 30-day credit ends. The 12-month free
   services stay free after the upgrade.
2. Register the resource providers:

   ```sh
   for p in Microsoft.Compute Microsoft.Network Microsoft.DBforPostgreSQL Microsoft.KeyVault \
            Microsoft.ManagedIdentity Microsoft.OperationalInsights Microsoft.Storage; do
     az provider register --namespace "$p"
   done
   ```

3. Cost Management:
   - Create a **subscription budget** as a safety net over the two resource-group budgets: 40 € until prod exists
     (72 € after month 12), then 180 € (227 € after month 12). Set alerts at 50, 80 and 100 % of actual cost and at
     100 % of forecast cost, sent to your e-mail.
   - Turn on **anomaly alerts**.
   - Each month, check the free-services view (Subscriptions → Free services).
4. Defender for Cloud: keep **Foundational CSPM** (free). Do not enable paid Defender plans.
5. vCPU quotas: a new subscription can have a quota of **0** for the B-series families, and VM creation then fails
   with `QuotaExceeded`. In **Quotas → Compute**, region Germany West Central, request *Standard Basv2 Family vCPUs*
   = 4 (test B2als_v2 + prod B2as_v2), *Standard Bsv2 Family vCPUs* = 2 (test B2ls_v2) and, if lower,
   *Total Regional vCPUs* = 4. Small requests are usually approved within minutes.
6. PostgreSQL region access: if the create form says "Subscription … is not allowed to provision in 'Germany West
   Central'", open **Help + support → Create a support request**, issue type *Service and subscription limits
   (quotas)*, quota type *Azure Database for PostgreSQL Flexible Server*, and request **region access** for Germany
   West Central (Burstable, 2 vCores). The Basic support plan covers quota requests; approval can take up to a few
   business days. Do not pick another region: VNet integration needs the server in the VNet's region. Since
   ADR-0012 this matters for prod only (Phase 9).

## 2. Test environment (`rg-atlas-test`, now)

| # | Resource | Settings |
|---|---|---|
| 1 | Resource group `rg-atlas-test` | region Germany West Central; tags `project=atlas`, `stage=test`, `owner=<you>` |
| 2 | Budget `bud-atlas-test` (scope: the resource group) | 40 €/month (72 € after month 12); alerts at 50, 80 and 100 % actual and 100 % forecast |
| 3 | VNet `vnet-atlas-test-gwc-001` | address space `10.1.0.0/16`; subnet `snet-atlas-vm` `10.1.0.0/24`; subnet `snet-atlas-psql` `10.1.1.0/24` **delegated to `Microsoft.DBforPostgreSQL/flexibleServers`**; no peering |
| 4 | NSG `nsg-atlas-vm-test-gwc-001`, associated with `snet-atlas-vm` | inbound: allow TCP 443 and 80 from `<owner-ip>/32` (priority 100 and 110; **from `Internet` since INF-9.11**, §2.2); allow TCP 22 from `<owner-ip>/32` (120), or no SSH rule and use Run Command; nothing else (the default rules deny the rest) |
| 5 | Public IP `pip-atlas-vm-test-gwc-001` | SKU Standard, static, IPv4 |
| 6 | Managed identity `id-atlas-test-gwc-001` | user-assigned |
| 7 | VM `vm-atlas-test-gwc-001` | **Standard_B2ls_v2** (B2als_v2 was not offered to the subscription, ADR-0011 §2); Ubuntu Server 24.04 LTS x64 Gen2; Trusted launch with secure boot and vTPM; SSH key authentication (Ed25519); public inbound ports "None"; OS disk **Premium SSD P6 (64 GiB)**, the free disk quota; NIC in `snet-atlas-vm` with `pip-atlas-vm-test-gwc-001`; NIC NSG "None" (the subnet NSG applies); identity `id-atlas-test-gwc-001`; boot diagnostics with a managed storage account; auto-shutdown off |
| 8 | PostgreSQL | **No Azure resource** ([ADR-0012](../adr/0012-self-managed-postgresql-for-test.md)): PostgreSQL 18 runs as the StatefulSet `atlas-postgres` in the namespace `atlas-test` (`apps/postgres/base`), with a 5 GiB `local-path` volume on the VM disk. Test data is disposable. Only the Key Vault secret `atlas-postgres-password` is created by hand (below) |
| 9 | Key Vault `kv-atlas-test-gwc-001` | Standard; **Azure RBAC** permission model; soft delete 7 days; purge protection off (test can be torn down); networking: selected networks = the VNet subnet `snet-atlas-vm` (adds the service endpoint `Microsoft.KeyVault`; ESO's traffic leaves through the node) plus `<owner-ip>` for the portal and CLI; roles: you get *Key Vault Secrets Officer*, `id-atlas-test-gwc-001` gets *Key Vault Secrets User* |
| 10 | Public DNS: child zone `test.myatlas.dev` | create the parent zone first (§3.1); create this zone in `rg-atlas-test` and tick "This zone is a child of an existing zone already hosted in Azure DNS" (parent `myatlas.dev`), which writes the delegation (§3.2); `A` record `@` → `4.182.189.91` (`pip-atlas-vm-test-gwc-001`), TTL 1 hour; give `id-atlas-test-gwc-001` the role *DNS Zone Contributor* on **this zone only**, for cert-manager DNS-01 |
| 11 | Log Analytics `log-atlas-test-gwc-001` (optional) | daily cap 0.1 GB, retention 30 days |
| 12 | Lock (optional) | **not on `rg-atlas-test`**: a `CanNotDelete` lock is inherited by the record sets of a DNS zone in its scope and stops cert-manager from deleting its `_acme-challenge` TXT records (found 2026-12-02). Lock single resources instead, e.g. `pip-atlas-vm-test-gwc-001` (DNS points to its IP) |
| 13 | Entra External ID **external tenant** "Atlas Test" | Entra admin center → *Manage tenants* → *Create* → **External**; domain name must be globally unique (`<name>.onmicrosoft.com`); location Europe/Germany; subscription link to `rg-atlas-test` (free up to 50,000 MAU). Switch to the tenant, then *App registrations* → `atlas-api-test` (single tenant, no redirect URI) → *Expose an API*: Application ID URI `api://<client-id>`, scope `access_as_user` (admins only). The test overlay sets issuer `https://<tenant-id>.ciamlogin.com/<tenant-id>/v2.0` and audience `<client-id>` (backend ADR-0005, R-2). Prod gets its own tenant in Phase 9 |
| 14 | App registration `atlas-e2e-test` in "Atlas Test" (backend R-2) | Confidential client for e2e tests and the authenticated smoke check; no user sign-in. First, in `atlas-api-test`: *Manifest* → `"requestedAccessTokenVersion": 2` (v2 tokens carry the `ciamlogin.com/…/v2.0` issuer and the client ID as audience, which the backend expects); *App roles* → *Create*: display name `E2E test`, allowed member types **Applications**, value `Atlas.E2E`. Then *App registrations* → *New*: `atlas-e2e-test`, single tenant, no redirect URI; *API permissions* → *Add* → *APIs my organization uses* → `atlas-api-test` → *Application permissions* → `Atlas.E2E` → *Grant admin consent*; *Certificates & secrets* → client secret, expiry **90 days**. Keep the client ID and secret in your password manager only, never in GitHub (runners cannot reach test). Check: `scripts/test-token.sh` prints a token. The token's `sub` is the client's service principal, so every e2e run is the same Atlas user |
| 15 | Sign-up and sign-in in "Atlas Test" (INF-9.1): app registration `atlas-web-test`, user flow `atlas-sign-up-sign-in-test` with **self-service sign-up**, company branding | See [§2.1](#21-sign-up-and-sign-in-for-testmyatlasdev-inf-91) |

After step 9, create the only secret of the test database from your machine (your IP must be in the vault's
firewall). The ExternalSecrets in `environments/test/externalsecrets.yaml` turn it into the Secrets `atlas-postgres`
(PostgreSQL) and `atlas-backend-db` (backend: URL `jdbc:postgresql://atlas-postgres:5432/atlas`, user `atlas`):

```sh
az keyvault secret set --vault-name kv-atlas-test-gwc-001 --name atlas-postgres-password \
  --value "$(openssl rand -base64 33 | tr -d '/+=' | cut -c1-40)" --output none
az role assignment list --scope "$(az keyvault show -n kv-atlas-test-gwc-001 --query id -o tsv)" \
  --query "[].{who:principalName, role:roleDefinitionName}" -o table   # id-atlas-test-gwc-001: Key Vault Secrets User
```

After the Application synced, check on the VM:

```sh
kubectl -n atlas-test get secretstore,externalsecret      # Valid / SecretSynced, Ready True
kubectl -n atlas-test get pods,pvc                        # atlas-postgres-0 Running, PVC data-atlas-postgres-0 Bound
kubectl -n atlas-test exec atlas-postgres-0 -- psql -U atlas -d atlas -c '\dn'   # schema atlas after Flyway ran
```

Connect from your machine (IntelliJ, psql): the database has no public endpoint and its NetworkPolicy admits only the
backend, so tunnel a `kubectl port-forward` over SSH (port-forward enters the pod through the kubelet, not the pod
network). Keep the terminal open while connected; `15432` avoids a clash with the local compose database on `5432`:

```sh
ssh -i ~/.ssh/atlas-test -L 15432:127.0.0.1:15432 azureuser@4.182.189.91 \
  'sudo kubectl -n atlas-test port-forward svc/atlas-postgres 15432:5432'
# password (or read the Key Vault secret atlas-postgres-password):
ssh -i ~/.ssh/atlas-test azureuser@4.182.189.91 \
  "sudo kubectl -n atlas-test get secret atlas-postgres -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 -d"
```

Data source: host `localhost`, port `15432`, database `atlas`, user `atlas`, schema `atlas`. Flyway owns the schema: do not
change tables by hand.

Rotate the password: set a new value in Key Vault; ESO refreshes both Secrets within the hour (or annotate the
ExternalSecrets with `force-sync=$(date +%s)`). PostgreSQL reads `POSTGRES_PASSWORD` only when it initialises an empty
volume, so also change the role and restart the backend:

```sh
kubectl -n atlas-test exec -it atlas-postgres-0 -- psql -U atlas -d atlas -c '\password atlas'
kubectl -n atlas-test rollout restart deployment/atlas-backend
```

Reset the test data: `kubectl -n atlas-test delete statefulset atlas-postgres && kubectl -n atlas-test delete pvc
data-atlas-postgres-0`; Argo CD recreates the StatefulSet with an empty volume and Flyway recreates the schema.

Check the issuer of step 13 (the `issuer` value must equal the configured issuer URI exactly, Spring validates it):

```sh
curl -s https://<tenant-id>.ciamlogin.com/<tenant-id>/v2.0/.well-known/openid-configuration | jq -r .issuer,.jwks_uri
```

Get an e2e access token (step 14) and use it for the authenticated smoke check:

```sh
export ATLAS_E2E_CLIENT_ID=<client ID of atlas-e2e-test>      # secret: prompted, or ATLAS_E2E_CLIENT_SECRET
ATLAS_TOKEN="$(scripts/test-token.sh)"
PUBLIC_URL=https://test.myatlas.dev ATLAS_TOKEN="$ATLAS_TOKEN" apps/smoke-test/base/smoke-test.sh   # last check: 200
```

`AADSTS7000215` means a wrong or expired secret: create a new one (step 14) and delete the old one. A token whose
issuer is `sts.windows.net` means `atlas-api-test` still issues v1 tokens (manifest, step 14). Tokens live about an
hour; the secret expires after 90 days.

Cluster: run [cluster-bootstrap.md](cluster-bootstrap.md) on `vm-atlas-test-gwc-001`. It applies the test AppProject;
apply the test Application once the Key Vault secret `atlas-postgres-password` exists (the Application brings
the database, ESO objects and certificate). Apply **only** the test pair:

```sh
kubectl apply -f argocd/projects/atlas-test.yaml -f argocd/applications/atlas-test.yaml
```

### 2.1 Sign-up and sign-in for `test.myatlas.dev` (INF-9.1)

Atlas is a public app (web, App Store, Google Play; owner decision 2026-12-23, backend B-8 revised). Anyone can create
an account on Entra's hosted pages; no admin creates users.

- The web signs in through the backend (BFF, backend ADR-0005). The backend is a confidential OIDC client, its
  endpoints live under `/api/auth/**` so the Ingress routes them unchanged, and the browser receives only a session
  cookie. The SPA's public page `/sign-in` sends "Create account" to `/api/auth/signup` (which adds `prompt=create`)
  and "Sign in" to `/api/auth/login` (backend `docs/implementation/phase-9/bff-session.md` §2.9).
- The native apps (Phase 10) use the same user flow through the system browser, with their own public client
  registration.
- No IP limit on any stage (owner, 2026-12-23): test's 80 and 443 open to the Internet (§2.2), so anyone can sign up
  on test as on prod.
- Prod repeats this in its own tenant with `myatlas.dev` (§3.3 step 12).

Work in the Entra admin center, switched to "Atlas Test" (`69347185-eb0e-43dd-b420-a7a40d1b090c`):

1. *App registrations* → *New registration*: name `atlas-web-test`; *Accounts in this organizational directory
   only*; redirect URI platform **Web**, `https://test.myatlas.dev/api/auth/login/oauth2/code/oidc` (BFF callback).
   Then:
   - *Authentication*: add the second Web redirect URI `https://test.myatlas.dev/` (sign-out returns there; Entra
     accepts a `post_logout_redirect_uri` only if it is a registered redirect URI). No front-channel logout URL;
     implicit grant and hybrid flows both off; *Allow public client flows* **No**. No `localhost` URI: `local` uses
     the development identity (backend B-2), and every extra URI is another place an authorization code can go.
   - *API permissions*: remove Microsoft Graph `User.Read`; add Microsoft Graph delegated `openid` and `profile`;
     *Grant admin consent* (external users cannot consent themselves). Do not add `offline_access` or
     `access_as_user`: the BFF keeps no access or refresh token (backend BFF-2).
   - *Token configuration* → *Add optional claim* → token type **ID** → `login_hint`. The backend sends this claim back
     as `logout_hint` when the user signs out; without it Entra shows "Pick an account — Which account do you want to
     sign out of?" on every sign-out, and the user has to click before returning to the app. The claim is an opaque,
     Entra-made value, not the email address.
   - *Certificates & secrets*: client secret `bff`, expiry **180 days**. Put it straight into the test vault (your
     IP must be in the vault's firewall) and nowhere else; the backend reads it through ESO once the BFF exists:

     ```sh
     read -r -s -p 'client secret of atlas-web-test: ' SECRET && echo
     az keyvault secret set --vault-name kv-atlas-test-gwc-001 --name atlas-web-client-secret \
       --expires <expiry date of the secret, e.g. 2027-06-21T00:00:00Z> --value "$SECRET" --output none
     unset SECRET
     ```

2. *External Identities* → *User flows* → *New user flow*: name `atlas-sign-up-sign-in-test`; identity provider
   **Email with password** (backend BFF-12: no social login at launch, so App Store guideline 4.8 does not require
   Sign in with Apple); user attributes: **Display Name** only (*Show more*). The display name becomes the `name`
   claim that `/api/v1/me` returns; collect nothing else. Open the flow → *Applications* → *Add application* →
   `atlas-web-test` (an application can be linked to only one user flow; several applications can share one).
   Sign-up is allowed by default (`isSignUpAllowed: true`): do not disable it.
3. *Company branding* → *Default sign-in* → *Edit* (applies to the sign-up, sign-in and sign-out pages):
   - *Basics*: favicon, page background colour from the Atlas tokens (no background image).
   - *Sign-in form*: banner logo and square logos (light and dark), exported from the `atlas` brand masters in the
     sizes the page asks for; *Show self-service password reset* on.
   - *Footer*: leave the links off for now. The privacy, terms and imprint texts are a later production-readiness
     step (owner, 2026-12-23). Then set *Privacy & Cookies* → `https://<host>/privacy` and *Terms of Use* →
     `https://<host>/terms`.
4. *Users*: no account is created by an admin. You create your own account through the sign-up page like any other
   user.
5. **E2E user** (once, after the BFF runs on test). The `atlas` test-stage e2e suite runs in GitHub Actions and signs
   in through the real `/sign-in` page with this account (backend Phase 9 plan §6):
   - Sign up through the page like a user, with a mailbox you control (for example a `+e2e` alias), display name
     `Atlas E2E`. The alternative is *Users* → *New user* → *Create new external user* (sign-in method Email); that
     password is generated, so sign in once by hand and set your own.
   - No MFA and no Conditional Access policy for this account: the suite cannot answer a second factor.
   - In `atlas` → *Settings* → *Environments* → `test`, add the secrets `ATLAS_E2E_EMAIL` and `ATLAS_E2E_PASSWORD`.
     Nothing else stores them.
   - Smart lockout locks the account after repeated wrong passwords. The suite signs in once per run and does not
     retry. After a password change, update the secret first.
6. **No "Stay signed in?" prompt** (added 2026-12-29). By default Entra asks "Stay signed in?" after the password,
   before it returns to the app. Atlas does not need the question: the backend session decides how long a user stays
   signed in to Atlas (30 min idle, 12 h at most, backend BFF-3). Entra's own cookie only decides whether the next
   Atlas sign-in asks for the password again. *Entra ID* → *Users* → *User settings* → *Show keep user signed in* →
   **No** → *Save* (whole tenant; needs the Global Administrator role).
   - Effect: Entra keeps only a browser-session cookie (until the browser closes, at most 24 hours). A new Atlas
     sign-in on the same day does not ask for the password; after the browser restarts, it does. Sign-out ends the
     Entra session either way (`logout_hint`, §2.3 step 8).
   - If the external tenant does not show this setting, use Microsoft's alternative for External ID: a Conditional
     Access policy for all users and the app `atlas-web-test`, with the session control *Persistent browser
     session* → **Never persistent**.
   - Check: sign in through `https://test.myatlas.dev/sign-in` in a private window. After the password, the browser
     returns to Atlas without "Stay signed in?". The `atlas` e2e sign-in clicks "No" only if the prompt appears, so
     it passes with and without this step.

Check in a browser (from any address after §2.2, before that from an allow-listed one). This works before the
backend has the BFF:

```text
https://69347185-eb0e-43dd-b420-a7a40d1b090c.ciamlogin.com/69347185-eb0e-43dd-b420-a7a40d1b090c/oauth2/v2.0/authorize?client_id=<client ID of atlas-web-test>&response_type=code&scope=openid%20profile&redirect_uri=https%3A%2F%2Ftest.myatlas.dev%2Fapi%2Fauth%2Flogin%2Foauth2%2Fcode%2Foidc
```

- The sign-in page shows the Atlas branding, a "Forgot password?" link, and "No account? Create one".
- "Create one" asks for the email address, sends a one-time code, then asks for a password and the display name.
- The same URL with `&prompt=create` added should open the sign-up form directly. Note the result for backend BE-9.00;
  if it opens the sign-in form instead, the backend drops the parameter.
- After signing up or signing in, the browser lands on
  `https://test.myatlas.dev/api/auth/login/oauth2/code/oidc?code=…`, which answers `401` until the BFF exists. That
  `401` means the redirect URI and the account work. The code is single-use and expires within minutes.
- The same URL with another `redirect_uri` (e.g. `…%2Foidc-x`) shows `AADSTS50011` (redirect URI mismatch).
- *Users* in the tenant now lists the new account (created by sign-up, not by an admin).

Hand-off to the backend's Phase 9 BFF. The test overlay sets these values (`environments/test`, §2.3 turns them on):

| Setting | Value |
|---|---|
| Issuer | the resource server's issuer (`environments/test/kustomization.yaml`) |
| Client ID | Application (client) ID of `atlas-web-test` (not secret, like the audience) |
| Client secret | Key Vault `kv-atlas-test-gwc-001` / `atlas-web-client-secret` (ExternalSecret `atlas-backend-oidc`) |
| Scopes | `openid profile` (set by the backend; no API scope, no `offline_access`) |
| Subject claim | `ATLAS_SECURITY_SUBJECT_CLAIM=oid` (below) |
| Callback | `{baseUrl}/api/auth/login/oauth2/code/{registrationId}`, registration ID `oidc`, redirection endpoint base URI `/api/auth/login/oauth2/code/*` |
| Post-logout redirect | `{baseUrl}/` |

- TLS ends at the Ingress, so the backend must honour `X-Forwarded-Proto` and `X-Forwarded-Host`
  (`server.forward-headers-strategy`). Otherwise `{baseUrl}` becomes `http://…` and Entra answers `AADSTS50011`.
- Entra's `sub` is pairwise per application: for the same person, the ID token of `atlas-web-test` and the access
  tokens for `atlas-api-test` carry different `sub` values. The backend keys the owner on `oid` (backend BFF-1),
  which is the same for every application in the tenant, so web and native sign-ins resolve to the same owner.
- The client secret expires after 180 days: create a new one, update the vault secret, wait for ESO (at most an hour,
  or `kubectl -n atlas-test annotate externalsecret atlas-backend-oidc force-sync=$(date +%s) --overwrite`), restart
  the backend (`kubectl -n atlas-test rollout restart deployment atlas-backend`; it reads the secret only at start),
  then delete the old secret in Entra.
- Open sign-up needs rate limits on `/api/auth/**` at the Ingress: the Traefik `rateLimit` middleware
  `atlas-auth-rate-limit` on the Ingress `atlas-auth` (`apps/ingress/base`, INF-9.10), 20 requests per minute per
  client address.
- Account deletion (backend BE-9.1x, an App Store and Google Play requirement) deletes the Entra user through
  Microsoft Graph. That needs a separate app registration with the application permission `User.ReadWrite.All`, which
  is planned with that backend item, not now.

### 2.2 Open test to the Internet (INF-9.11)

Owner decision 2026-12-23: no IP limit on any stage. Opening test exposes nothing new:
- the Ingress routes only `/` (static SPA) and `/api`;
- `/api/**` answers `401` without a valid token or session;
- the OpenAPI document and the development identity are off outside `local`;
- SSH (22) and the Kubernetes API (6443) keep their restriction.

```sh
az network nsg rule list -g rg-atlas-test --nsg-name nsg-atlas-vm-test-gwc-001 \
  --query "[].{name:name, priority:priority, port:destinationPortRange, source:sourceAddressPrefix}" -o table
# For the rules with priority 100 (443) and 110 (80):
az network nsg rule update -g rg-atlas-test --nsg-name nsg-atlas-vm-test-gwc-001 --name <rule name> \
  --source-address-prefixes Internet --output none
```

Check from another network, for example a phone without Wi-Fi:
- `https://test.myatlas.dev` loads;
- `curl -s -o /dev/null -w '%{http_code}' https://test.myatlas.dev/api/v1/profile` prints `401`;
- `curl -s -o /dev/null -w '%{http_code}' https://test.myatlas.dev/v3/api-docs` does not print `200`;
- SSH to the VM still times out.

The Ingress rate limits on `/api/auth/**` (INF-9.10) come with the BFF (§2.3).

### 2.3 Turn on web sign-in on test (INF-9.1, INF-9.10)

The BFF configuration lives in `environments/test`. A new client ID starts as a `REPLACE-WITH-…` placeholder;
`scripts/validate.sh` fails until it is replaced, so a PR cannot merge unfinished. Argo CD syncs test automatically
after the merge, so do steps 1–5 first, in this order:

1. **Client ID.** Entra admin center ("Atlas Test") → *App registrations* → `atlas-web-test` → *Application (client)
   ID*. Replace the placeholder in `environments/test/kustomization.yaml` on the PR branch (not secret). For
   `atlas-web-test` this is `59052401-34ae-4ede-be58-332b284ad42b` (filled in 2026-12-27).
2. **Client secret.** It must exist, or the new backend pod stays in `CreateContainerConfigError` (the old pod keeps
   serving):

   ```sh
   az keyvault secret show --vault-name kv-atlas-test-gwc-001 --name atlas-web-client-secret \
     --query "{enabled:attributes.enabled, expires:attributes.expires}" -o table
   ```

3. **AppProject.** The PR adds the kind `traefik.io/Middleware`. Apply it on the VM before the merge
   ([cluster-bootstrap.md, "Change the AppProject"](cluster-bootstrap.md#change-the-appproject)):

   ```sh
   cd atlas-infra   # the bootstrap clone is shallow and single-branch, so fetch the PR branch explicitly
   git fetch --depth 1 origin <pr-branch> && git switch --detach FETCH_HEAD
   sudo kubectl apply -f argocd/projects/atlas-test.yaml
   ```

4. **Client address at Traefik.** In the same checkout, re-run the bootstrap: `sudo STAGE=test ./bootstrap/install.sh`
   (safe to repeat; it restarts k3s, the pods keep running). It adds the HelmChartConfig that sets the Traefik Service
   to `externalTrafficPolicy: Local`; without it Traefik sees an internal address for every client, and the rate limit
   becomes one limit shared by everyone. 80 and 443 can drop for a few seconds while ServiceLB restarts its pod. Then
   `git switch main`.

   ```sh
   sudo kubectl -n kube-system get svc traefik -o jsonpath='{.spec.externalTrafficPolicy}'; echo   # Local
   ```

5. **E2E owner.** The backend now keys owners on `oid` instead of `sub` (backend BFF-1). For the app-only token of
   `atlas-e2e-test` both should be the service principal's object ID; check it, because otherwise the e2e user's
   existing test data belongs to a different owner after the switch:

   ```sh
   scripts/test-token.sh | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null | grep -oE '"(oid|sub)":"[^"]*"'
   ```

   Equal values: nothing to do. Different: after the switch the e2e client is a new, empty owner; the suite creates
   its own data, and the old owner's rows stay unused.
6. **Merge**, then watch the sync (`sudo kubectl -n argocd get application atlas-test`: Synced, Healthy; the
   PostSync smoke test passes).
7. **Backend image.** The BFF needs a backend image from `main` at or after backend PR #46. The backend's
   `backend-container` workflow publishes it and opens the bump PR here (`chore/bump-backend-test`, auto-merge). The
   order of 6 and 7 does not matter: an older image ignores the new settings, and the new image without them starts
   with sign-in off (`/api/auth/login` answers `404`).
8. **Sign-out without account picker** (added 2026-12-28; done in §2.1 for a new registration). Entra admin center
   ("Atlas Test") → *App registrations* → `atlas-web-test` → *Token configuration* → *Add optional claim* → **ID** →
   `login_hint` → *Add*. If *Token configuration* does not offer it in the external tenant, use *Manifest* instead:
   set `"optionalClaims": {"idToken": [{"name": "login_hint", "source": null, "essential": false,
   "additionalProperties": []}]}` (keep `accessToken` and `saml2Token` as they are) → *Save*. Nothing changes in this
   repository. The backend sends `logout_hint` from backend PR #47 on; the claim reaches only ID tokens issued after
   this step, so sign in again before you check. If Entra does not issue the claim at all, nothing breaks: sign-out
   keeps the picker, and the e2e teardown picks the account (`atlas` PR #58).

Check, once both are deployed:

- `curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' https://test.myatlas.dev/api/auth/login` prints
  `302 https://test.myatlas.dev/api/auth/oauth2/authorization/oidc`;
- in a private browser window, `https://test.myatlas.dev/api/auth/login` opens the branded Entra page with
  `client_id=<atlas-web-test>`, `code_challenge_method=S256` and
  `redirect_uri=https://test.myatlas.dev/api/auth/login/oauth2/code/oidc` in the address bar. After signing in you
  land on `https://test.myatlas.dev/`, and `https://test.myatlas.dev/api/v1/me` shows your display name.
  `AADSTS50011` means the backend built an `http://` redirect URI (forwarded headers); `AADSTS7000215` a wrong
  client secret;
- `https://test.myatlas.dev/api/auth/signup` opens the sign-up form directly (`prompt=create`);
- rate limit: `for i in $(seq 30); do curl -s -o /dev/null -w '%{http_code}\n'
  https://test.myatlas.dev/api/auth/login; done | sort | uniq -c` shows about twenty `302` and the rest `429`. At the
  same time `/api/auth/login` still answers `302` from another network (phone without Wi-Fi): the limit is per
  client. After a minute your own address gets `302` again;
- `npm run e2e:test-stage` in `atlas` (bearer) still passes;
- after step 8: sign in, then *Sign out* in the account menu returns to `https://test.myatlas.dev/sign-in` without
  "Pick an account". The response of `POST /api/auth/logout` (browser DevTools → *Network*) has `logout_hint=` in
  `logoutUrl`. In the `atlas` workflow `e2e-test-stage.yml`, the sign-out test has no `entra-account-picker`
  annotation.

The rest of Gate 9.1 (sign-up from the SPA's `/sign-in` page, sign-out, `auth: true`) follows with the `atlas`
frontend (F9-4…F9-6) and the backend's BE-9.08 check.

## 3. Prod environment (`rg-atlas`)

### 3.1 Now: DNS only

Create `rg-atlas` (tags `project=atlas`, `stage=prod`, `owner=<you>`) and only the **public DNS zone `myatlas.dev`** in
it (DNS zones → Create; the zone has no region). Add these record sets:

| Name | Type | TTL | Value |
|---|---|---|---|
| `@` | A | 1 hour | `98.67.249.75` (`pip-atlas-vm-prod-gwc-001`) |
| `@` | CAA | 1 hour | `0 issue "letsencrypt.org"` (only Let's Encrypt may issue certificates for the domain) |

Before you switch the name servers, copy every other record that the registrar shows today (MX, TXT, CNAME), or
mail and verifications stop working. Do not copy `www`: the certificate covers only `myatlas.dev`, and `.dev` is on
the HSTS preload list, so browsers would show a certificate error. A `www` redirect is a Phase 9 item.

At the registrar (IONOS: Domains & SSL → `myatlas.dev` → Nameserver → use your own name servers), replace the name
servers with the four from the zone's Overview page (`ns1-xx.azure-dns.com`, `.net`, `.org`, `.info`; without the
trailing dot). The records at IONOS are no longer used after that. The change takes minutes to a few hours.
Check that the page then says custom name servers, not "IONOS Nameserver (Standardeinstellung)" (the default), and
that the registry has them: `dig +norec NS myatlas.dev @ns-tld1.charlestonroadregistry.com` lists `azure-dns`.
On 2026-12-02 public resolvers followed within an hour.

### 3.2 Now: delegate the test zone

Create the zone `test.myatlas.dev` with the child-zone option (§2 step 10); Azure then writes the `NS` record set
`test` in `myatlas.dev`. Without the option, create that record set by hand with the four name servers of
`test.myatlas.dev`. Then check the delegation:

```sh
dig +short NS myatlas.dev           # the four Azure name servers of the parent zone
dig +short NS test.myatlas.dev      # the child zone's name servers (different from the parent's)
dig +short myatlas.dev              # 98.67.249.75
dig +short test.myatlas.dev         # 4.182.189.91
dig +short CAA myatlas.dev          # 0 issue "letsencrypt.org"
```

### 3.3 Phase 9: everything else

Create these resources only when Phase 9 starts, because prod is not synced before. The table lists only what
differs from the test steps; everything else is the same with `prod` in the name.

| # | Resource | Prod settings |
|---|---|---|
| 1 | Locks | **`CanNotDelete` on each prod resource** (required): VM, public IP, PostgreSQL, Key Vault, storage account. Not on `rg-atlas` and not on the zone `myatlas.dev`: a `CanNotDelete` lock is inherited by the record sets of a DNS zone in its scope and stops cert-manager from deleting its `_acme-challenge` TXT records (found 2026-12-02), and the test teardown deletes the `test` NS record |
| 2 | Budget `bud-atlas-prod` | 140 €/month (155 € after month 12) |
| 3 | VNet `vnet-atlas-prod-gwc-001` | `10.0.0.0/16`; subnets `snet-atlas-vm` `10.0.0.0/24` and `snet-atlas-psql` `10.0.1.0/24` (delegated); **no peering with test** |
| 4 | NSG `nsg-atlas-vm-prod-gwc-001` | TCP 80 and 443 from `Internet` (no IP limit on any stage, owner 2026-12-23; `/api/**` requires authentication); SSH as for test |
| 5 | Public IP `pip-atlas-vm-prod-gwc-001` | Standard, static; `A` record `@` in `myatlas.dev` (§3.1) |
| 6 | Managed identity `id-atlas-prod-gwc-001` | user-assigned; *Key Vault Secrets User* on the prod vault and *DNS Zone Contributor* on `myatlas.dev` only |
| 7 | VM `vm-atlas-prod-gwc-001` | **Standard_B2as_v2** (2 vCPU, 8 GiB); Premium SSD P6; otherwise as for test |
| 8 | PostgreSQL `psql-atlas-prod-gwc-001` | **Burstable B2s** (2 vCore, 4 GiB); 32 GiB, auto-grow on; backup retention **35 days**; private DNS zone `atlas-prod.private.postgres.database.azure.com`, linked to the prod VNet only; database and login `atlas_prod` |
| 9 | Key Vault `kv-atlas-prod-gwc-001` | **purge protection on**; soft delete 90 days |
| 10 | Storage account `statlasprodgwc001` | StorageV2, LRS, Cool tier, no public blob access; container `pg-dumps` for the weekly `pg_dump` |
| 11 | Log Analytics `log-atlas-prod-gwc-001` | daily cap 0.15 GB |
| 12 | Microsoft Entra External ID | one external tenant for **prod** and one for **test**, each with its own app registration; self-service sign-up enabled, branded pages (privacy and terms links once the legal texts exist; as §2.1 with `myatlas.dev`, without the e2e user) |

Cluster: run `cluster-bootstrap.md` on `vm-atlas-prod-gwc-001` with the versions proven on test, then:

```sh
kubectl apply -f argocd/projects/atlas-prod.yaml -f argocd/applications/atlas-prod.yaml
```

## 4. Verification

- `az resource list -g rg-atlas-test -o table` lists only test resources, and the same holds for `rg-atlas`.
- `https://test.myatlas.dev` answers from any network (INF-9.11); SSH to the VM answers only from `<owner-ip>`.
- From the test VM, the prod PostgreSQL host does not resolve and is not reachable. Run the same check in reverse.
- `id-atlas-test-gwc-001` cannot read `kv-atlas-prod-gwc-001`:
  `az role assignment list --assignee <test-identity-principal-id> --all -o table`.
- The identity is attached and scoped to its own zone. On the VM, without the Azure CLI:

  ```sh
  SUB=$(curl -s -H Metadata:true "http://169.254.169.254/metadata/instance/compute/subscriptionId?api-version=2021-02-01&format=text")
  ID=/subscriptions/$SUB/resourceGroups/rg-atlas-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-atlas-test-gwc-001
  TOKEN=$(curl -s -H Metadata:true "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://management.azure.com/&msi_res_id=$ID" | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')
  ZONES=https://management.azure.com/subscriptions/$SUB/resourceGroups
  curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "$ZONES/rg-atlas-test/providers/Microsoft.Network/dnsZones/test.myatlas.dev?api-version=2018-05-01"   # 200
  curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" "$ZONES/rg-atlas/providers/Microsoft.Network/dnsZones/myatlas.dev?api-version=2018-05-01"        # 403
  ```

  The token response also contains the identity's `client_id`, which `bootstrap/install.sh` reads for the ClusterIssuer. Checked on 2026-12-02,
  including from a pod (pods reach IMDS through the node).
- Each Argo CD shows exactly one Application.
- Each budget shows its stage's resources; the free-services view shows B1ms hours and the P6 disks consumed.

## 5. Rollback and teardown

- Test: `az group delete --name rg-atlas-test` (remove the resource locks first). Afterwards, purge the soft-deleted vault
  (`az keyvault purge --name kv-atlas-test-gwc-001`) and delete the `test` NS record in `myatlas.dev`.
- Pause test: deallocate the VM (`az vm deallocate`). The in-cluster database keeps its data on the OS disk.
- Prod is never torn down with a single command: the resource locks block it, and its data needs a final dump first.
