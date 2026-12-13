# Stalwart Helm chart

A production-oriented Helm chart for [Stalwart](https://stalw.art), an all-in-one
mail and collaboration server (SMTP, IMAP, POP3, JMAP, ManageSieve, CalDAV,
CardDAV, WebDAV).

- **Chart version:** 0.4.0 <!-- x-release-please-version -->
- **App version:** v1.2.4
- **Kubernetes:** >= 1.27 (>= 1.30 for the `preStop` sleep, which is skipped
  on older clusters)
- **Helm:** >= 3.8 (OCI support) or Helm 4
- **Optional:** Prometheus Operator (ServiceMonitor), Gateway API CRDs, an
  external PostgreSQL/MySQL database

## How Stalwart v1 is configured

Stalwart v1 keeps nearly all configuration in its database: listeners, domains,
DKIM, TLS/ACME, spam filter, clustering, PROXY protocol trusted networks and so
on. You manage it in the WebUI or with `stalwart-cli`. The only file-based
configuration is `config.json`, which describes the **DataStore** (embedded
RocksDB, or an external PostgreSQL/MySQL database). The chart renders it from
the `dataStore` value.

So the chart handles the Kubernetes side (workload, storage, networking,
security, secrets). Everything else is set up in Stalwart after the first start.

## Installing

The chart is published as an OCI artifact on GitHub Container Registry and
signed with [cosign](https://docs.sigstore.dev/) (keyless, from the release
workflow). The commands in this README use these two variables:

```bash
CHART=oci://ghcr.io/max-pfeiffer/charts/stalwart
VERSION=0.4.0  # x-release-please-version

helm install stalwart "$CHART" --version "$VERSION" \
  --namespace mail --create-namespace \
  --set stalwart.publicUrl=https://mail.example.org
```

Pin `--version`: without it, every `helm upgrade` pulls the newest chart.
Releases and their changes are listed in [CHANGELOG.md](CHANGELOG.md) and on
the [GitHub releases page](https://github.com/max-pfeiffer/stalwart-server-helm-chart/releases).

Verify the signature before installing (optional):

```bash
cosign verify "ghcr.io/max-pfeiffer/charts/stalwart:$VERSION" \
  --certificate-identity https://github.com/max-pfeiffer/stalwart-server-helm-chart/.github/workflows/release.yaml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Argo CD and Flux can use the same OCI reference
(`ghcr.io/max-pfeiffer/charts`, chart `stalwart`). For Argo CD, read the
[GitOps](#gitops-argo-cd-helm-template) section first.

`stalwart.publicUrl` is the public base URL used for OAuth/OIDC, JMAP
discovery and passkeys. Then follow the printed notes:

1. Port-forward the internal HTTP Service and open the WebUI:
   ```bash
   kubectl -n mail port-forward svc/stalwart-http 8080:8080
   ```
2. Get the generated recovery admin credential (`username:password`):
   ```bash
   kubectl -n mail get secret stalwart \
     -o jsonpath='{.data.STALWART_RECOVERY_ADMIN}' | base64 -d; echo
   ```
3. Configure hostname, domains, DKIM and TLS (ACME), and create a permanent
   administrator.
4. Turn off the recovery admin, which has full access while it is set:
   ```bash
   helm upgrade stalwart "$CHART" --version "$VERSION" -n mail --reuse-values \
     --set recoveryAdmin.enabled=false
   ```

## What the chart does by default

| Area | Default | Why |
|------|---------|-----|
| Workload | `StatefulSet` (`Parallel`), 1 replica | Stable pod names = stable node-id leases. See [High availability](#high-availability) for why it's not a Deployment. |
| Image | pinned `v1.2.4`; `image.digest` is supported | Reproducible deploys; avoids the floating `latest`/`v1` tags. |
| Storage | Embedded RocksDB on a 20Gi PVC, `Retain` on delete and scale-down. With PostgreSQL/MySQL, no PVC (`persistence.enabled: auto`). | Mail is not deleted when the release is uninstalled. |
| Security | `restricted` Pod Security Standard: non-root UID 2000, read-only root FS, `drop: ALL` + `NET_BIND_SERVICE`, `RuntimeDefault` seccomp | Least privilege. `NET_BIND_SERVICE` is needed to bind ports below 1024 as non-root. |
| Service account | API token not mounted | Stalwart never talks to the Kubernetes API. |
| Service links | `enableServiceLinks: false` | Otherwise Kubernetes injects variables such as `STALWART_PORT`, which collide with Stalwart's `STALWART_*` variables. |
| Public Service | `LoadBalancer`, `externalTrafficPolicy: Local` | Mail runs over L4 TCP, and keeping the client IP is essential for SPF, DNSBL, rate limiting and auto-ban. |
| Admin/HTTP | separate internal `ClusterIP` Service on 8080 | The plain-HTTP listener (probes, metrics, Ingress backend, `port-forward` admin access) is never on the public load balancer. Note that Stalwart's own `https` port (443) *is* public by default and serves the WebUI too; see [Securing the admin interface](#securing-the-admin-interface). |
| Probes | startup (up to 5 min), liveness `/healthz/live`, readiness `/healthz/ready` on 8080 | Startup probe protects RocksDB recovery after an unclean shutdown. |
| Secrets | random 32-char recovery admin password, kept across upgrades; `existingSecret` supported | No default passwords. |
| Rollouts | checksum annotations on config and Secret | Config changes restart pods. |
| Availability | PDB (`maxUnavailable: 1`), soft pod anti-affinity, zone spread when >1 replica, `preStop` sleep + 60s grace period | No traffic to stopping pods; drains in-flight SMTP/IMAP sessions on shutdown. |
| Resources | requests 250m / 512Mi, memory limit 2Gi, no CPU limit | Avoids CPU throttling while still bounding memory. Tune for your load. |
| Guardrails | rendering fails for >1 replica on RocksDB/SQLite, or a local store without persistence | Prevents split-brain and data loss. |

## Ports

| Name | Port | Default listener in Stalwart | Enabled in chart |
|------|------|------------------------------|------------------|
| smtp | 25 | yes (STARTTLS) | yes |
| submissions | 465 | yes (implicit TLS) | yes |
| submission | 587 | **no** | no |
| imap | 143 | **no** | no |
| imaps | 993 | yes (implicit TLS) | yes |
| pop3 | 110 | **no** | no |
| pop3s | 995 | yes (implicit TLS) | yes |
| sieve | 4190 | yes (STARTTLS) | yes |
| https | 443 | yes (implicit TLS) | yes |
| http | 8080 | yes (plain) | internal Service only |

To serve 587/143/110, set `ports.<name>.enabled=true` and
`features.manageListeners=true` so the chart creates the listener (see
[Features](#enabling-and-disabling-features)), or add the NetworkListener in
the WebUI (Settings > Network > Listeners).

> Keep the default `http` listener on 8080. The probes, Ingress backend and
> metrics depend on it.

## Enabling and disabling features

### How Stalwart handles features

Stalwart v1 has no feature flags in files or environment variables. Every
setting is an object in the DataStore, changed through the management API:

| Feature | Stalwart object / field | Values |
|---------|-------------------------|--------|
| Protocols (SMTP, IMAP, POP3, ManageSieve, HTTP) | one `NetworkListener` per port | exists = enabled, deleted = disabled |
| Spam filter | `SpamSettings.enable` | boolean |
| Exchange (ActiveSync, EWS, Autodiscover) | `Exchange.enable` | boolean (default off) |
| Prometheus metrics | `Metrics.prometheus` | `{"@type":"Enabled", ...}` / `{"@type":"Disabled"}` |
| HSTS, client IP source | `Http.enableHsts`, `Http.clientIpSource`, `Http.forwardedHops` | |
| IMAP plaintext auth | `Imap.allowPlainTextAuth` | boolean |
| PROXY protocol | `SystemSettings.proxyTrustedNetworks` | set of CIDRs |
| SPF/DKIM/DMARC/ARC checks | `SenderAuth.*Verify` | expressions: `strict` / `relaxed` / `disable` |
| Logging/tracing | `Tracer` objects | `enable` boolean per tracer |

The supported way to manage these declaratively is `stalwart-cli apply` with
an NDJSON plan, followed by `Action/ReloadSettings`.

### How the chart does it

The chart renders the `features` values into such a plan. A
`post-install,post-upgrade` hook Job applies it:

1. With `certificates`, it waits until the certificate Secrets exist (see
   [Certificates from Secrets](#certificates-from-secrets)).
2. It waits until `/healthz/ready` succeeds.
3. It runs `stalwart-cli apply --file plan.ndjson` (image `stalwartlabs/cli`).
4. It runs `stalwart-cli create Action/ReloadSettings --json {}`, so no restart is needed.
5. With `certificates`, it runs `stalwart-cli create Action/ReloadTlsCertificates --json {}`,
   so new or changed certificates are loaded without a restart.

```yaml
features:
  spamFilter: true
  exchange: false               # ActiveSync / EWS / Autodiscover off
  hsts: true
  imapPlainTextAuth: false
  prometheusMetrics:
    enabled: true
    existingSecret: stalwart-metrics   # basic-auth password; ServiceMonitor is wired up
  http:
    clientIpSource: xForwardedFor      # behind an Ingress
  hostname: mail.example.org           # SystemSettings.defaultHostname
  defaultDomain: example.org           # created if missing, set as default
  proxyTrustedNetworks: [10.0.0.0/16]  # LB that sends the PROXY protocol
  manageListeners: true                # protocols follow ports.*.enabled
ports:
  submission: {enabled: true, containerPort: 587, servicePort: 587}   # enable 587
  pop3s:      {enabled: false, containerPort: 995, servicePort: 995}  # disable POP3
```

How the values behave:

- **Unmanaged by default.** Every toggle defaults to `null`/empty, which means
  the chart leaves that setting alone and changes made in the WebUI are kept.
  Once you set a value, it is enforced on every `helm upgrade`, and later WebUI
  edits to that setting are overwritten.
- **Protocols.** With `manageListeners: true`, each enabled port gets a
  listener and every other listener is deleted (a `reconcile` operation). The
  internal `http` listener on 8080 is always kept, because the probes, Ingress
  and metrics depend on it. One value then controls both the Kubernetes Service
  port and whether Stalwart listens.
- **SystemSettings is validated as a whole.** Stalwart rejects any change to
  it, such as `proxyTrustedNetworks`, until `defaultHostname` and
  `defaultDomainId` are set. On a fresh server, set `features.hostname` and
  `features.defaultDomain` (always together), or complete the WebUI setup
  first.
- **Everything else** (domains, DKIM, `SenderAuth`, tracers, webhooks, ...) goes
  into `configPlan.extraOperations` as raw plan operations. Use `upsert` or
  `update` to make them idempotent:
  ```yaml
  configPlan:
    extraOperations:
      - "@type": update
        object: SenderAuth
        value:
          dmarcVerify: {else: strict}
      - "@type": upsert
        object: Domain
        matchOn: [name]
        value:
          main: {name: example.org}
  ```
  The plan is stored in a Secret, so these operations may contain credentials.
- **Secrets from outside the values.** `extraOperations` are part of the Helm
  values, so with GitOps they end up in the repository. Operations with
  credentials that Stalwart can't read from an environment variable (e.g. a
  key inside a DNSBL zone expression) go into an existing Secret instead, as
  an NDJSON plan with one operation per line. `configPlan.extraPlanSecrets`
  applies each of them after the rendered plan, in order:
  ```yaml
  configPlan:
    extraPlanSecrets:
      - name: stalwart-dnsbl-plan   # e.g. rendered by External Secrets
        key: plan.ndjson            # default
  ```
  - **Separate runs.** Each plan is a separate `stalwart-cli apply`. A
    `#ref` resolves only within the same plan, so an extra plan can't refer
    to objects of the rendered plan (such as `#default-domain`) by `#ref`.
    A `reconcile` deletes every object of its type that is not in its own
    plan, also those created by another plan: don't manage one object type
    in two plans if one of them reconciles it (e.g. `NetworkListener` with
    `features.manageListeners`).
  - **Missing Secrets.** The Job waits until each Secret and key exists and
    logs which one it waits for (`kubectl logs job/<release>-stalwart-apply-config -c wait-for-plan-secrets`).
    It gives up after `configPlan.activeDeadlineSeconds` (900). Plain Helm
    waits at most `--timeout` (default 5m) for the hook.
  - **Changes.** The Job runs on every install and upgrade and then reads the
    current Secrets. A changed Secret alone does not run it: with External
    Secrets and GitOps, the Secret changes without a change in Git, so sync
    or upgrade again to apply it.

**Authentication.** By default the Job signs in with the chart-managed
recovery admin. For production, create an API key in the WebUI, which needs the
`authenticate` permission and the `sys*` permissions for the objects you
manage. Store it as `STALWART_TOKEN` in a Secret and set
`configPlan.auth.existingSecret`. You can then disable the recovery admin.

**Failures.** A failed plan fails the `helm install`/`upgrade`. Inspect it with
`kubectl logs job/<release>-stalwart-apply-config --all-containers`. Failed Jobs
are kept for `configPlan.ttlSecondsAfterFinished`.

## Production checklist

- **DNS records.** MX, A/AAAA for the mail hostname, SPF, DKIM, DMARC (and
  optionally MTA-STS, TLS-RPT, autoconfig/autodiscover). Stalwart lists the
  exact records per domain in the WebUI once the domain and DKIM keys exist.
- **Outbound port 25.** Many clouds block it by default. Ask your provider to
  unblock it, or configure a smarthost relay in Stalwart.
- **Reverse DNS.** Set the PTR record of the load balancer IP to your mail
  hostname, and make it match the SMTP greeting.
- **Client IP preservation.** Keep `externalTrafficPolicy: Local`. If your load
  balancer can't do that, enable the PROXY protocol on it (via
  `service.annotations`) and add the LB's network to Stalwart's *proxy trusted
  networks* (Settings > Network > General). Don't trust broader ranges than
  needed.
- **TLS.** Stalwart provisions certificates itself through ACME (TLS-ALPN-01
  on 443, or DNS-01). HTTP-01 needs port 80, which has no default listener.
  To use certificates issued in Kubernetes instead, e.g. by cert-manager, see
  [Certificates from Secrets](#certificates-from-secrets).
- **Ingress or Gateway API (optional).** Use `ingress.*` to serve the WebUI,
  JMAP and CalDAV/CardDAV through your ingress controller with cert-manager.
  The backend is the plain-HTTP listener. An Ingress can't carry the mail
  protocols; the [Gateway API](#gateway-api) can carry both.
- **Backups.** With RocksDB, snapshot the PVC (e.g. Velero/CSI snapshots).
  With PostgreSQL/MySQL, use the database's own backups, e.g. point-in-time
  recovery. The `Retain` policy alone is not a backup.
- **DNS resolver.** Spam filtering makes many DNS queries. Consider a dedicated
  caching resolver (`dnsConfig`), since public resolvers are often blocked by
  DNSBLs.
- **Recovery admin.** It bypasses two-factor authentication. Disable it once
  a permanent administrator and an API key for the config Job exist; see
  [Securing the admin interface](#securing-the-admin-interface).
- **Monitoring.** Enable the Prometheus endpoint
  (`features.prometheusMetrics.enabled=true`, or in the WebUI), then set
  `metrics.serviceMonitor.enabled=true`. With a password from
  `features.prometheusMetrics`, the ServiceMonitor gets basic auth
  automatically.
- **NetworkPolicy.** `networkPolicy.enabled=true` restricts 8080 to the release
  itself and the peers in `networkPolicy.httpFrom` (ingress controller,
  Prometheus). Egress is open by default, because a mail server must reach
  arbitrary hosts on port 25. With `allowAllEgress: false`, only DNS, SMTP,
  443 and the database port are allowed; a cluster also needs its in-memory
  store and coordinator (e.g. Redis 6379, NATS 4222, Kafka 9092) in
  `networkPolicy.extraEgress`, or the nodes can't coordinate.

## Certificates from Secrets

`certificates` mounts TLS Secrets (type `kubernetes.io/tls`, e.g. from
cert-manager) and registers each one as a Stalwart `Certificate` through the
config Job. The plan references the mounted files
(`{"@type": "File", "filePath": ...}`), so the private key never ends up in the
plan or in the DataStore.

```yaml
features:
  hostname: mail.example.org     # needed for a default certificate
  defaultDomain: example.org
certificates:
  - name: mail                   # mounted at /etc/stalwart/certs/mail
    secretName: mail-example-org-tls
    default: true                # SystemSettings.defaultCertificateId
podAnnotations:                  # restart on renewal, e.g. with Reloader
  secret.reloader.stakater.com/reload: mail-example-org-tls
```

- **Idempotent.** The Job matches the Certificate on its file reference, so
  every install and upgrade updates the same object instead of adding one.
- **Waiting for issuance.** The Secret is mounted with `optional: true` by
  default, so a certificate that is not issued yet does not keep Stalwart
  from starting. The config Job waits until all certificate files exist
  before applying. If it had to wait, it waits
  `configPlan.certificateSyncSeconds` (90) more, so the kubelet has synced the
  new Secret into the Stalwart pods too. The wait counts against
  `configPlan.activeDeadlineSeconds` (900) and Helm's `--timeout` (default
  5m), so raise `--timeout` on a first install whose certificate is not
  issued yet. Set `optional: false` to keep Stalwart from starting until the
  Secret exists.
- **Loading.** After applying, the Job runs `Action/ReloadTlsCertificates`, so
  a new or changed certificate is used without a restart.
- **Name length.** `name` is a DNS label of at most 51 characters, because the
  volume `certificate-<name>` must fit in 63.
- **Default certificate.** At most one entry can be `default: true`. It is used
  for connections without a matching SNI name and needs `features.hostname` and
  `features.defaultDomain`, because Stalwart validates SystemSettings as a
  whole.
- **Renewal.** Stalwart reads the files when it loads the certificates and does
  not watch them. Restart the pods after a renewal (e.g.
  [Reloader](https://github.com/stakater/Reloader) with the annotation above)
  or run `stalwart-cli create Action/ReloadTlsCertificates`.
- Disable Stalwart's own ACME for these names, or the two compete.

## Gateway API

The chart can expose Stalwart through the
[Kubernetes Gateway API](https://gateway-api.sigs.k8s.io/), the successor of
Ingress. Unlike Ingress, it also routes plain TCP, so one Gateway can carry the
mail protocols as well as the WebUI. Everything is off by default
(`gatewayApi.enabled=false`).

| Resource | API | Routes | Backend |
|----------|-----|--------|---------|
| `HTTPRoute` | `v1` (standard channel) | WebUI, JMAP, CalDAV/CardDAV, autodiscover; TLS terminated at the Gateway | `<release>-http:8080` |
| `TCPRoute` (one per port) | `v1alpha2` (experimental channel) | `smtp`, `submission(s)`, `imap(s)`, `pop3(s)`, `sieve`; TLS stays end-to-end with Stalwart's certificates | public Service |
| `TLSRoute` (one per port, optional) | experimental channel | implicit-TLS ports (`submissions`, `imaps`, `pop3s`, `https`) by SNI, passthrough | public Service |
| `Gateway` (optional) | `v1` | one listener per routed port, plus an HTTPS listener for the HTTPRoute | – |

Requirements:

- The Gateway API CRDs, and the **experimental** CRDs for TCPRoute/TLSRoute.
- A controller that supports the route kinds you use. TCPRoute is supported by
  Envoy Gateway, Istio, Cilium, Traefik, Kong and NGINX Gateway Fabric, among
  others. Check your controller's conformance report.
- The route API version is picked from what the cluster serves (`v1`, then
  `v1alpha3`, then `v1alpha2`). Override it with `tcpRoute.apiVersion` /
  `tlsRoute.apiVersion` if needed, e.g. with `helm template`.

### Attaching to an existing Gateway

Usually a platform team owns the Gateway. Point the routes at it, and give
its listeners the names of the mail ports (or map them with `listenerNames`).
The chart sets `sectionName` on every TCP/TLS route.

```yaml
service:
  type: ClusterIP            # the Gateway is the only entry point
gatewayApi:
  enabled: true
  parentRefs:
    - name: shared-gateway
      namespace: gateway-system
  listenerNames:
    smtp: mail-smtp          # Gateway listener for port 25
  httpRoute:
    hostnames: [mail.example.org]
    parentRefs:              # e.g. a different listener for HTTPS
      - name: shared-gateway
        namespace: gateway-system
        sectionName: https
```

The Gateway's listeners must allow routes from the release namespace
(`allowedRoutes.namespaces`).

### A dedicated Gateway

A mail server usually needs its own public IP (for the PTR record and IP
reputation), so a Gateway per release is often the better fit:

```yaml
service:
  type: ClusterIP
gatewayApi:
  enabled: true
  gateway:
    create: true
    gatewayClassName: eg
    annotations:
      cert-manager.io/cluster-issuer: letsencrypt   # issues web.certificateRefs
    web:
      hostname: mail.example.org
      certificateRefs:
        - name: mail-example-org-tls
  httpRoute:
    hostnames: [mail.example.org]
```

This creates listeners `web` (HTTPS 443, for the HTTPRoute) and `smtp`,
`submissions`, `imaps`, `pop3s`, `sieve`. Stalwart's own `https` port is not
routed by default, because the web listener uses 443.

### Client IPs and the PROXY protocol

A Gateway proxies connections, so Stalwart sees the proxy's address. SMTP
needs the real client IP for SPF, DNSBLs, rate limits and auto-ban. So:

1. Enable the PROXY protocol from the Gateway to the backend. This is
   implementation-specific, e.g. an Envoy Gateway `BackendTrafficPolicy` with
   `proxyProtocol.version: V2` targeting the TCPRoutes.
2. Set `features.proxyTrustedNetworks` to the proxy pods' CIDR (or configure
   the *proxy trusted networks* in the WebUI). Stalwart only accepts the PROXY
   header from these networks.
3. For the HTTPRoute, set `features.http.clientIpSource: xForwardedFor`.

Also keep the Gateway's own Service on `externalTrafficPolicy: Local`, usually
through `gateway.infrastructure` or the GatewayClass parameters.

### NetworkPolicy

With `networkPolicy.enabled=true`, add the Gateway proxy pods to
`networkPolicy.httpFrom` so the HTTPRoute can reach port 8080. If you restrict
`networkPolicy.mailFrom`, include them there as well.

## Data store

`dataStore.type` selects where Stalwart keeps its data:

| Type | Use it for | Volume |
|------|------------|--------|
| `rocksdb` (default) | Single node, simplest setup | PVC per pod |
| `postgresql` | Production with a managed or operator-run database; HA/clustering | none |
| `mysql` | Same, for MySQL/MariaDB | none |
| `custom` | Any other DataStore object (FoundationDB, SQLite), written raw | PVC if the type is local |

With PostgreSQL or MySQL, Stalwart also keeps blobs (message bodies) and the
full-text index in the same database by default, so a single database is
enough. For larger installations, move blobs to S3 in the WebUI later.

### External PostgreSQL

The database and user must already exist. Stalwart creates its tables on first
start.

```sql
CREATE USER stalwart WITH PASSWORD '...';
CREATE DATABASE stalwart OWNER stalwart;
```

```yaml
dataStore:
  type: postgresql
  postgresql:
    host: postgres.database.svc.cluster.local
    port: 5432
    database: stalwart
    username: stalwart
    existingSecret: stalwart-db        # Secret with the password
    existingSecretPasswordKey: password
    tls:
      enabled: true
      caSecret:
        name: postgres-ca              # Secret with ca.crt
```

What the chart does with this:

- It renders a `PostgreSql` DataStore into `config.json`. The password is never
  written into the ConfigMap. Stalwart reads it from the `STALWART_DB_PASSWORD`
  variable, which comes from `existingSecret` (or from the chart's own Secret if
  you set `password` instead).
- It adds a `wait-for-database` init container, so pods don't crash-loop while
  the database starts (`dataStore.waitForDatabase`).
- It skips the data PVC (`persistence.enabled: auto`).
- With `networkPolicy.allowAllEgress=false`, it opens egress to the database
  port.

**CloudNativePG** example. The operator creates the `<cluster>-app` Secret,
which has a `password` key, and a `<cluster>-ca` Secret:

```yaml
dataStore:
  type: postgresql
  postgresql:
    host: stalwart-db-rw.database.svc.cluster.local
    database: app
    username: app
    existingSecret: stalwart-db-app   # must be in the release namespace
    tls:
      enabled: true
      caSecret:
        name: stalwart-db-ca
```

**TLS options** (`dataStore.postgresql.tls`):
- `enabled`: connect with TLS.
- `caSecret`: verify the server certificate against your own CA.
- `verifyHostname: false`: verify the CA only (like `sslmode=verify-ca`).
- `clientCertSecret`: a `kubernetes.io/tls` Secret for client-certificate
  (mTLS) authentication.
- `allowInvalidCerts`: disable verification entirely. Avoid in production.

Other fields (`connectTimeout`, `responseTimeout`, `poolRecyclingMethod`, ...)
go into `extraConfig`. They are merged into the DataStore object as-is; see the
[DataStore reference](https://stalw.art/docs/ref/object/data-store/).

### External MySQL / MariaDB

Same as PostgreSQL, under `dataStore.mysql` (default port 3306). Stalwart's
MySQL driver does not support `verifyHostname: false`.

### Other stores

```yaml
dataStore:
  type: custom
  custom:
    "@type": FoundationDb
    # ... fields from the DataStore reference; mount the cluster file via
    # extraVolumes/extraVolumeMounts, secrets via extraEnvFrom
```

## High availability

### Architecture

A Stalwart cluster has no primary node and no quorum: *"any node can serve any
account over any protocol"*, and *"nodes hold no data of their own, apart from
caches"* ([cluster docs](https://stalw.art/docs/cluster/)). All state lives in
shared stores:

| Store | HA option | Notes |
|-------|-----------|-------|
| Data store | PostgreSQL / MySQL (with replication, e.g. CloudNativePG), FoundationDB | RocksDB/SQLite can't be shared. The chart refuses more than one replica with them. |
| Blob store | S3-compatible, or the data store (default) | Message bodies |
| Search store | the data store (default) or a search engine | |
| In-memory store | Redis or Stalwart Keep | Rate limits, locks, short-lived state |
| Coordinator | Keep, Redis, NATS, Kafka/Redpanda | Cluster events: cache invalidation, settings reloads. Peer-to-peer (Zenoh) is not in the official image. |

Two nodes are the minimum to survive the loss of one. Three let you lose one
node while another is down for maintenance. The outbound queue is in the data
store and its items are locked, so any node can deliver mail queued by a node
that failed.

### Why a StatefulSet, when the nodes are stateless?

The StatefulSet is not there for storage. In HA mode the chart creates no
volumes (`persistence.enabled: auto`). It is there for **stable node
identity**:

- **Node IDs:** each node leases a node ID (0–511) in the shared data store,
  keyed by its hostname (`STALWART_HOSTNAME`, set to the pod name). A
  StatefulSet pod keeps its name (`stalwart-0`, `stalwart-1`, ...) across
  restarts and rollouts, so it gets its own ID back. Deployment pods get a new
  random name on every rollout, take a fresh ID each time, and leave stale
  leases behind that can only be reused after one hour. A node that finds all
  512 IDs leased fails to start.
- **Monitoring:** stable names give stable per-node identities in Stalwart's
  cluster view, logs and metrics.
- **Upstream:** this is what Stalwart documents for Kubernetes: *"each group
  is a separate StatefulSet, installed as its own Helm release"*.

The StatefulSet is configured like a stateless workload:

- **`podManagementPolicy: Parallel`:** pods start and stop independently.
  With `OrderedReady`, a crash-looping `stalwart-0` would stop `stalwart-1`
  from being recreated.
- **Rolling updates** replace one pod at a time and wait for it to be Ready,
  plus `minReadySeconds`.
- **No PVCs.** That removes the StatefulSet's usual drawback: pods pinned to
  the zone where their volume lives.

### Recommended setup

```yaml
replicaCount: 3
podAntiAffinityPreset: hard        # never two nodes on one Kubernetes node
zoneSpread:
  whenUnsatisfiable: DoNotSchedule # strict zone spread (needs >= 3 zones)
priorityClassName: mail-critical   # optional
dataStore:
  type: postgresql
  postgresql:
    host: stalwart-db-rw.database.svc.cluster.local
    existingSecret: stalwart-db-app
    tls:
      enabled: true
      caSecret: {name: stalwart-db-ca}
features:
  hostname: mail.example.org
  defaultDomain: example.org
configPlan:
  auth:
    existingSecret: stalwart-cli   # API key (STALWART_TOKEN)
```

Bring a new cluster up in this order:

1. Install with `replicaCount: 1`.
2. Configure the in-memory store (Redis or Keep) and then the coordinator, in
   the WebUI or with `configPlan.extraOperations`. The in-memory store must
   exist before the coordinator.
3. Scale to 3.

Size PostgreSQL's `max_connections` for `replicas × poolMaxConnections`.
Keep node clocks synchronised (NTP), since leases and record IDs are
time-based.

What the chart provides for availability:

| Concern | Default |
|---------|---------|
| Spread | soft anti-affinity per Kubernetes node; zone spread when >1 replica (`zoneSpread`) |
| Voluntary disruptions | PDB `maxUnavailable: 1`, `unhealthyPodEvictionPolicy: AlwaysAllow` (a broken pod can't block node drains) |
| Rollouts | one pod at a time, `minReadySeconds: 10`, readiness `/healthz/ready` (503 while the data store is unavailable) |
| Graceful shutdown | `preStop` sleep 10s (endpoint removal reaches kube-proxy/LB first), then 60s grace for SMTP/IMAP sessions. IMAP/JMAP clients reconnect to another node; SMTP clients retry. |
| Client IP | `externalTrafficPolicy: Local` (only nodes running a pod receive traffic, and no SNAT), or the PROXY protocol |
| Load balancing | no session affinity needed (any node serves any account) |
| Scaling | optional HPA (`autoscaling.*`, conservative scale-down) |

### Role-split topologies

For larger installations, Stalwart recommends groups of nodes per kind of
work, defined as `ClusterRole` objects: `access` (IMAP/JMAP/HTTP and push),
`transfer` (SMTP in/out, task queue) and `background` (indexing, maintenance,
spam training). Install **one release per group** against the same database:

```bash
helm install mail-access     "$CHART" --version "$VERSION" -f common.yaml -f access.yaml      # stalwart.role=access
helm install mail-transfer   "$CHART" --version "$VERSION" -f common.yaml -f transfer.yaml    # stalwart.role=transfer
helm install mail-background "$CHART" --version "$VERSION" -f common.yaml -f background.yaml  # stalwart.role=background, service.enabled=false
```

Rules:

- **Define roles first.** The roles must exist in Stalwart before a release
  refers to them. A node whose role is missing logs an error and runs
  everything.
- **Mail delivery.** At least one group needs the `outboundMta` task, or mail
  is accepted but never delivered.
- **Single-node tasks.** `taskScheduler` and `spamClassifierTraining` should
  run on one node only (`background`, `replicaCount: 1`, no autoscaling).
- **Push shards.** `pushNotifications` needs exactly one node per push shard
  (`stalwart.pushShard`). The chart refuses autoscaling together with a push
  shard.
- **Shared settings.** Settings are global, not per release. Manage
  `features`/`configPlan` in **one** release only, and set
  `configPlan.enabled: false` in the others. This matters most for
  `features.manageListeners`: it deletes every listener that isn't enabled in
  *that* release, including listeners the other groups use.
- **Health checks.** Every group needs the plain HTTP listener (8080) for its
  probes.

### Caveats

- **Settings reload.** The config Job sends `Action/ReloadSettings` to one node
  through the Service. Other nodes pick up the change through the coordinator.
  Without a coordinator, restart the StatefulSet
  (`kubectl rollout restart statefulset/...`).
- **Immutable fields.** `podManagementPolicy` and `persistence` can't be
  changed on an existing StatefulSet. Changing them needs
  `kubectl delete statefulset --cascade=orphan` and a new `helm upgrade`.
- **ACME in a cluster.** Certificates and ACME settings are stored in the
  shared data store. The Stalwart docs don't specify which node renews them.
- **One restart on the first install.** With several replicas and an empty
  database, all nodes start at once (`Parallel`) and each creates Stalwart's
  tables. On PostgreSQL the losing nodes exit with:

  ```
  Startup failed: Failed to create tables: PostgreSQL error ...
  ERROR: duplicate key value violates unique constraint "pg_type_typname_nsp_index"
  ```

  Kubernetes restarts them, they find the tables in place and start normally.
  This is expected and harmless: it happens only on the very first start
  against an empty database, not on restarts, upgrades or scaling, and no
  data is affected. To avoid it, install with `replicaCount: 1` and scale up
  once the first pod is Ready. Don't switch to `OrderedReady` for this; it
  lets one crash-looping pod block the others.

## Secrets

For PostgreSQL/MySQL, use `dataStore.<type>.existingSecret`, as described
above. For a `custom` DataStore, never put credentials into `dataStore.custom`,
which is rendered into a ConfigMap. Reference them as
`{"@type": "EnvironmentVariable", "variableName": "..."}` and supply the
variable through one of these:

- `extraEnvFrom` with a Secret managed outside Helm (External Secrets, Sealed
  Secrets, SOPS). Recommended.
- `extraSecretEnv`, which the chart renders into its own Secret.

`extraEnv` and `extraSecretEnv` must not redefine variables the chart manages
(`STALWART_DB_PASSWORD`, `STALWART_RECOVERY_ADMIN`, `STALWART_ROLE`, ...);
rendering fails if they do. A database password set only through
`extraSecretEnv` would not even be used: the DataStore references
`STALWART_DB_PASSWORD` only when `password` or `existingSecret` is set.

The recovery admin can also come from an existing Secret
(`recoveryAdmin.existingSecret`), holding `username:password` under
`recoveryAdmin.existingSecretKey`.

### GitOps (Argo CD, `helm template`)

The generated recovery admin password is kept across upgrades by reading the
existing Secret with `lookup`. Argo CD renders charts with `helm template`,
where `lookup` returns nothing, so every sync would generate a new password
and restart the pods. With Argo CD (or any other `helm template` pipeline),
always provide the credential yourself:

```yaml
recoveryAdmin:
  existingSecret: stalwart-recovery-admin   # key STALWART_RECOVERY_ADMIN = "admin:<password>"
configPlan:
  auth:
    existingSecret: stalwart-cli            # key STALWART_TOKEN = API key
```

Flux's helm-controller installs with the Helm SDK against the cluster, so
`lookup` works there. Argo CD runs the config Job (a Helm hook) as a
`PostSync` hook.

## Securing the admin interface

Stalwart serves the WebUI and the management API on **every** HTTP listener,
including its own `https` listener on 443, which the default `LoadBalancer`
Service exposes to the internet. The chart can't separate the two, so:

1. **Disable the recovery admin** after the first setup. It has full access
   and bypasses two-factor authentication. Before that, create a permanent
   administrator with 2FA, and an API key for the config Job:

   ```bash
   kubectl -n mail create secret generic stalwart-cli --from-literal=STALWART_TOKEN=<api-key>
   helm upgrade stalwart "$CHART" --version "$VERSION" -n mail --reuse-values \
     --set recoveryAdmin.enabled=false --set configPlan.auth.existingSecret=stalwart-cli
   ```

2. **Decide who needs 443.** Webmail/JMAP clients, CalDAV/CardDAV and
   autodiscover need HTTPS from the internet; the admin pages usually don't.
   Options, from most to least restrictive:
   - `ports.https.enabled=false`, and serve HTTPS through an Ingress or
     HTTPRoute instead (`ingress.*` / `gatewayApi.httpRoute`), where your
     controller can restrict paths and source IPs.
   - Keep 443 and restrict it with `service.loadBalancerSourceRanges` (only if
     no public clients need it).
   - Keep 443 public and rely on strong credentials and 2FA for every
     administrator.

The install notes warn while the recovery admin is enabled and 443 is public.

## Recovery mode

If a bad configuration stops Stalwart from starting, run:

```bash
helm upgrade stalwart "$CHART" --version "$VERSION" -n mail --reuse-values \
  --set recoveryMode.enabled=true --set recoveryAdmin.enabled=true
```

Only the WebUI/management API runs, and no mail is handled. Fix the problem,
then upgrade again with `recoveryMode.enabled=false`.

## Upgrading

1. Read the [CHANGELOG](CHANGELOG.md) of every chart version in between, and
   the Stalwart release notes if `appVersion` changes.
2. Back up first (PVC snapshot or database backup); Stalwart may migrate its
   schema on start.
3. Upgrade with an explicit version and your values file:
   ```bash
   helm upgrade stalwart "$CHART" --version "$VERSION" -n mail -f values.yaml
   ```
   `--reuse-values` also works for small changes, but it doesn't pick up new
   defaults from the chart.
4. After a Stalwart upgrade that adds permissions, roll out once with
   `stalwart.updateRolePermissions=true`, then set it back to `false`.

`podManagementPolicy` and `persistence` can't be changed in place; see
[Caveats](#caveats).

## Uninstalling

```bash
helm uninstall stalwart -n mail
```

The data PVCs are kept (`Retain`). Delete them only when you no longer need
the mail:

```bash
kubectl -n mail delete pvc -l app.kubernetes.io/instance=stalwart
```

An external database is never touched by the chart.

## Values

See [`values.yaml`](values.yaml) for every option with comments. The main ones:

| Key | Default | Description |
|-----|---------|-------------|
| `image.tag` | `""` (appVersion) | Image tag |
| `image.digest` | `""` | Pin by digest (takes precedence over the tag) |
| `replicaCount` | `1` | Nodes. >1 requires PostgreSQL/MySQL/FoundationDB |
| `autoscaling.enabled` | `false` | HPA (shared data store only) |
| `podManagementPolicy` | `Parallel` | Immutable after install |
| `minReadySeconds` / `preStopSleepSeconds` | `10` / `10` | Rollout pacing and connection draining |
| `podAntiAffinityPreset` | `soft` | `soft`, `hard` or `""`; ignored when `affinity` is set |
| `zoneSpread.enabled` | `true` | Spread across zones when >1 replica |
| `service.enabled` | `true` | Public Service (disable for e.g. a background group) |
| `dataStore.type` | `rocksdb` | `rocksdb`, `postgresql`, `mysql`, `custom` |
| `dataStore.postgresql.host` / `.port` / `.database` / `.username` | `""` / `5432` / `stalwart` / `stalwart` | PostgreSQL connection |
| `dataStore.postgresql.existingSecret` / `.existingSecretPasswordKey` | `""` / `password` | Secret holding the DB password |
| `dataStore.postgresql.tls.*` | disabled | TLS, CA and client certificate |
| `dataStore.postgresql.extraConfig` | `{}` | Extra DataStore fields |
| `dataStore.mysql.*` | port `3306` | Same, for MySQL/MariaDB |
| `dataStore.custom` | `{}` | Raw DataStore object for `type: custom` |
| `dataStore.waitForDatabase.enabled` | `true` | Init container waiting for the DB port |
| `stalwart.publicUrl` | `""` | `STALWART_PUBLIC_URL` |
| `stalwart.hostnameFromPodName` | `true` | Set `STALWART_HOSTNAME` to the pod name |
| `stalwart.role` / `stalwart.pushShard` | `""` | Cluster role and push shard |
| `stalwart.updateRolePermissions` | `false` | Add new permissions to default roles (one rollout after an upgrade) |
| `recoveryAdmin.enabled` | `true` | Set `STALWART_RECOVERY_ADMIN` |
| `recoveryAdmin.password` | `""` (random) | Recovery admin password |
| `recoveryAdmin.existingSecret` | `""` | Use an existing Secret |
| `recoveryMode.enabled` | `false` | Start in recovery mode |
| `extraEnv` / `extraSecretEnv` / `extraEnvFrom` | empty | Additional environment |
| `ports.<name>.enabled` | see table above | Expose a protocol |
| `service.type` | `LoadBalancer` | Public Service type |
| `service.externalTrafficPolicy` | `Local` | Keep the client source IP |
| `service.annotations` | `{}` | Cloud LB / PROXY protocol annotations |
| `service.loadBalancerSourceRanges` | `[]` | Restrict source IPs at the load balancer |
| `ingress.enabled` | `false` | Ingress for HTTP services |
| `gatewayApi.enabled` | `false` | Gateway API resources (see [Gateway API](#gateway-api)) |
| `gatewayApi.parentRefs` | `[]` | Gateway(s) the routes attach to |
| `gatewayApi.listenerNames` | `{}` | Gateway listener name per mail port (default: port name) |
| `gatewayApi.gateway.create` | `false` | Create a Gateway for this release |
| `gatewayApi.httpRoute.enabled` | `true` | HTTPRoute to the HTTP Service |
| `gatewayApi.tcpRoute.enabled` / `.ports` | `true` / all mail ports except `https` | TCPRoutes for the mail ports |
| `gatewayApi.tlsRoute.enabled` / `.ports` | `false` / `[]` | TLSRoutes (SNI passthrough) |
| `features.spamFilter` / `.exchange` / `.hsts` / `.imapPlainTextAuth` | `null` (unmanaged) | Feature toggles |
| `features.prometheusMetrics.enabled` | `null` | Prometheus endpoint (+ basic auth) |
| `features.http.clientIpSource` / `.forwardedHops` | `""` | `peer`, `xForwardedFor`, `forwarded`; trusted proxy hops |
| `features.hostname` / `features.defaultDomain` | `""` | Server hostname and default domain (set together) |
| `features.proxyTrustedNetworks` | `[]` | PROXY protocol trusted CIDRs |
| `features.manageListeners` | `false` | Create/delete listeners from `ports.*.enabled` |
| `configPlan.enabled` | `true` | Run the config Job (only if the plan is not empty or `extraPlanSecrets` is set) |
| `configPlan.extraOperations` | `[]` | Raw `stalwart-cli apply` operations |
| `configPlan.extraPlanSecrets` | `[]` | Existing Secrets (`name`, `key` default `plan.ndjson`) with NDJSON plans, applied after the rendered plan |
| `configPlan.reloadSettings` | `true` | Reload settings after applying |
| `configPlan.auth.existingSecret` | `""` | Secret with `STALWART_TOKEN` for the Job |
| `configPlan.image.tag` | `2.0.1` | stalwart-cli image |
| `configPlan.certificateSyncSeconds` | `90` | Extra wait after the `certificates` Secrets appeared |
| `certificates` | `[]` | TLS Secrets to mount and register as Stalwart Certificates (see [Certificates from Secrets](#certificates-from-secrets)) |
| `persistence.enabled` | `auto` | PVC for local stores only; `true`/`false` to force |
| `persistence.size` | `20Gi` | PVC size |
| `persistence.retentionPolicy` | `Retain`/`Retain` | PVC retention |
| `resources` | 250m/512Mi req, 2Gi mem limit | Container resources |
| `podDisruptionBudget.enabled` | `true` | Create a PDB |
| `networkPolicy.enabled` | `false` | Create a NetworkPolicy |
| `networkPolicy.httpFrom` / `.mailFrom` | `[]` | Peers allowed on 8080 / on the public ports (empty: everyone) |
| `networkPolicy.allowAllEgress` / `.extraEgress` | `true` / `[]` | Open egress, or DNS/SMTP/443/DB plus extra rules |
| `metrics.serviceMonitor.enabled` | `false` | Prometheus Operator ServiceMonitor |

## Testing

After installing, check that Stalwart is ready through the HTTP Service:

```bash
helm test stalwart -n mail   # GET /healthz/ready
```

For chart development (lint, unit tests, CI), see the
[repository README](https://github.com/max-pfeiffer/stalwart-server-helm-chart#development).
