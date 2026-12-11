# Stalwart Helm chart

A production-oriented Helm chart for [Stalwart](https://stalw.art), an all-in-one
mail and collaboration server (SMTP, IMAP, POP3, JMAP, ManageSieve, CalDAV,
CardDAV, WebDAV).

- **Chart version:** 0.1.0
- **App version:** v1.2.4
- **Kubernetes:** >= 1.27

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

```bash
helm install stalwart ./charts/stalwart \
  --namespace mail --create-namespace \
  --set stalwart.publicUrl=https://mail.example.org
```

Then follow the printed notes:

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
   helm upgrade stalwart ./charts/stalwart -n mail --reuse-values \
     --set recoveryAdmin.enabled=false
   ```

## What the chart does by default

| Area | Default | Why |
|------|---------|-----|
| Workload | `StatefulSet`, 1 replica | Stable pod names (node hostnames) and a PVC per pod. |
| Image | pinned `v1.2.4`; `image.digest` is supported | Reproducible deploys; avoids the floating `latest`/`v1` tags. |
| Storage | Embedded RocksDB on a 20Gi PVC, `Retain` on delete and scale-down. With PostgreSQL/MySQL, no PVC (`persistence.enabled: auto`). | Mail is not deleted when the release is uninstalled. |
| Security | `restricted` Pod Security Standard: non-root UID 2000, read-only root FS, `drop: ALL` + `NET_BIND_SERVICE`, `RuntimeDefault` seccomp | Least privilege. `NET_BIND_SERVICE` is needed to bind ports below 1024 as non-root. |
| Service account | API token not mounted | Stalwart never talks to the Kubernetes API. |
| Service links | `enableServiceLinks: false` | Otherwise Kubernetes injects variables such as `STALWART_PORT`, which collide with Stalwart's `STALWART_*` variables. |
| Public Service | `LoadBalancer`, `externalTrafficPolicy: Local` | Mail runs over L4 TCP, and keeping the client IP is essential for SPF, DNSBL, rate limiting and auto-ban. |
| Admin/HTTP | separate internal `ClusterIP` Service on 8080 | The plain-HTTP listener (WebUI, probes, metrics, Ingress backend) is never on the public load balancer. |
| Probes | startup (up to 5 min), liveness `/healthz/live`, readiness `/healthz/ready` on 8080 | Startup probe protects RocksDB recovery after an unclean shutdown. |
| Secrets | random 32-char recovery admin password, kept across upgrades; `existingSecret` supported | No default passwords. |
| Rollouts | checksum annotations on config and Secret | Config changes restart pods. |
| Availability | PDB (`maxUnavailable: 1`), soft pod anti-affinity, 60s grace period | Drains in-flight SMTP/IMAP sessions on shutdown. |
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

To serve 587/143/110, first add a NetworkListener in Stalwart
(Settings > Network > Listeners), then set `ports.<name>.enabled=true`.

> Keep the default `http` listener on 8080. The probes, Ingress backend and
> metrics depend on it.

## Production checklist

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
- **Ingress (optional).** Use `ingress.*` to serve the WebUI, JMAP and
  CalDAV/CardDAV through your ingress controller with cert-manager. The backend
  is the plain-HTTP listener. The mail protocols always go through the L4
  Service.
- **Backups.** With RocksDB, snapshot the PVC (e.g. Velero/CSI snapshots).
  With PostgreSQL/MySQL, use the database's own backups, e.g. point-in-time
  recovery. The `Retain` policy alone is not a backup.
- **DNS resolver.** Spam filtering makes many DNS queries. Consider a dedicated
  caching resolver (`dnsConfig`), since public resolvers are often blocked by
  DNSBLs.
- **Recovery admin.** Disable it once a permanent administrator exists.
- **Monitoring.** Enable Prometheus metrics in Stalwart, then set
  `metrics.serviceMonitor.enabled=true`.
- **NetworkPolicy.** `networkPolicy.enabled=true` restricts 8080 to the release
  itself and the peers in `networkPolicy.httpFrom` (ingress controller,
  Prometheus). Egress is open by default, because a mail server must reach
  arbitrary hosts on port 25.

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

### Clustering

For high availability, run several nodes against the shared database:

```yaml
replicaCount: 3
podAntiAffinityPreset: hard
dataStore:
  type: postgresql
  postgresql:
    host: postgres.database.svc.cluster.local
    existingSecret: stalwart-db
```

Start with one replica. Once it is running, configure an in-memory store
(Redis or Stalwart Keep) and the cluster coordinator in the WebUI, and
optionally an S3 blob store. Then scale up. Size the database's
`max_connections` for `replicas × poolMaxConnections`.

Notes:

- Each node takes a node ID (0–511) from a lease in the shared store, keyed by
  its hostname. The chart sets `STALWART_HOSTNAME` to the pod name, which is
  unique and stable in a StatefulSet.
- Node clocks must be synchronised (NTP).
- For dedicated roles (e.g. separate SMTP-in and JMAP nodes), install one
  release per role and set `stalwart.role` and `stalwart.pushShard`.

## Secrets

For PostgreSQL/MySQL, use `dataStore.<type>.existingSecret`, as described
above. For a `custom` DataStore, never put credentials into `dataStore.custom`,
which is rendered into a ConfigMap. Reference them as
`{"@type": "EnvironmentVariable", "variableName": "..."}` and supply the
variable through one of these:

- `extraEnvFrom` with a Secret managed outside Helm (External Secrets, Sealed
  Secrets, SOPS). Recommended.
- `extraSecretEnv`, which the chart renders into its own Secret.

The recovery admin can also come from an existing Secret
(`recoveryAdmin.existingSecret`), holding `username:password` under
`recoveryAdmin.existingSecretKey`.

## Recovery mode

If a bad configuration stops Stalwart from starting, run:

```bash
helm upgrade stalwart ./charts/stalwart -n mail --reuse-values \
  --set recoveryMode.enabled=true --set recoveryAdmin.enabled=true
```

Only the WebUI/management API runs, and no mail is handled. Fix the problem,
then upgrade again with `recoveryMode.enabled=false`.

## Values

See [`values.yaml`](values.yaml) for every option with comments. The main ones:

| Key | Default | Description |
|-----|---------|-------------|
| `image.tag` | `""` (appVersion) | Image tag |
| `image.digest` | `""` | Pin by digest (takes precedence over the tag) |
| `replicaCount` | `1` | Nodes. >1 requires PostgreSQL/MySQL/FoundationDB |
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
| `recoveryAdmin.enabled` | `true` | Set `STALWART_RECOVERY_ADMIN` |
| `recoveryAdmin.password` | `""` (random) | Recovery admin password |
| `recoveryAdmin.existingSecret` | `""` | Use an existing Secret |
| `recoveryMode.enabled` | `false` | Start in recovery mode |
| `extraEnv` / `extraSecretEnv` / `extraEnvFrom` | empty | Additional environment |
| `ports.<name>.enabled` | see table above | Expose a protocol |
| `service.type` | `LoadBalancer` | Public Service type |
| `service.externalTrafficPolicy` | `Local` | Keep the client source IP |
| `service.annotations` | `{}` | Cloud LB / PROXY protocol annotations |
| `ingress.enabled` | `false` | Ingress for HTTP services |
| `persistence.enabled` | `auto` | PVC for local stores only; `true`/`false` to force |
| `persistence.size` | `20Gi` | PVC size |
| `persistence.retentionPolicy` | `Retain`/`Retain` | PVC retention |
| `resources` | 250m/512Mi req, 2Gi mem limit | Container resources |
| `podDisruptionBudget.enabled` | `true` | Create a PDB |
| `networkPolicy.enabled` | `false` | Create a NetworkPolicy |
| `metrics.serviceMonitor.enabled` | `false` | Prometheus Operator ServiceMonitor |

## Testing

```bash
helm lint charts/stalwart --strict
helm test stalwart -n mail   # checks /healthz/ready through the HTTP Service
```
