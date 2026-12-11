# stalwart-server-helm-chart

A production-oriented Helm chart for the [Stalwart](https://stalw.art) mail and
collaboration server (SMTP, IMAP, POP3, JMAP, ManageSieve, CalDAV, CardDAV,
WebDAV).

- Single node on embedded RocksDB, or a multi-node cluster on PostgreSQL/MySQL
- `restricted` Pod Security Standard, no default passwords, client IP
  preservation for SMTP
- Optional Ingress, Gateway API (HTTP and TCP routes), NetworkPolicy,
  ServiceMonitor, HPA
- Declarative Stalwart settings (listeners, spam filter, ...) through a
  `stalwart-cli apply` hook Job

## Installing

Requires Kubernetes >= 1.27 and Helm >= 3.8 (OCI support) or Helm 4. The chart
is published as a cosign-signed OCI artifact on GitHub Container Registry:

```bash
helm install stalwart oci://ghcr.io/max-pfeiffer/charts/stalwart \
  --version <version> --namespace mail --create-namespace \
  --set stalwart.publicUrl=https://mail.example.org
```

Versions are listed on the
[releases page](https://github.com/max-pfeiffer/stalwart-server-helm-chart/releases).
The [chart README](charts/stalwart/README.md) covers the first setup,
configuration, the production checklist, high availability, upgrading and
signature verification.

## Development

```bash
helm plugin install https://github.com/helm-unittest/helm-unittest.git  # once; add --verify=false on Helm 4
.github/scripts/chart-checks.sh charts/stalwart   # helm lint (all ci/ values) + unit tests
helm template test charts/stalwart -f charts/stalwart/ci/hardened-values.yaml
```

Unit tests live in `charts/stalwart/tests/`; each file in `charts/stalwart/ci/`
is a values set that CI lints, validates and installs.

CI ([lint-test.yaml](.github/workflows/lint-test.yaml)) runs on every pull
request and push to `main`:

- `helm lint` and the helm-unittest suites on Helm 3 (bundled with Argo CD and
  Flux) and Helm 4, via [chart-checks.sh](.github/scripts/chart-checks.sh);
- kubeconform, `ct lint`, and `ct install` on a kind cluster for every
  `ci/` values file, including Gateway API CRDs and a real PostgreSQL.

## Releasing

Releases are automated with
[release-please](https://github.com/googleapis/release-please)
([release.yaml](.github/workflows/release.yaml)):

1. Pull requests are squash-merged, and their titles must follow
   [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`,
   `fix:`, `docs:`, ...); CI checks this. Only changes under `charts/stalwart/`
   count for a release.
2. release-please keeps a release PR open that bumps `version` in
   `Chart.yaml`, the version in the chart README and `CHANGELOG.md`. Before
   1.0, `feat` bumps the minor version and everything else the patch version.
3. Merging the release PR tags the release. The publish job then, on the
   tagged commit:
   - runs lint and the unit tests again with Helm 3, which packages the chart;
   - pushes it to `oci://ghcr.io/max-pfeiffer/charts/stalwart`, unless that
     version already exists (a re-run never overwrites a published version);
   - signs it with cosign (keyless);
   - pulls it back and checks the digest, `helm template` and the documented
     `cosign verify` command.

`appVersion` (the Stalwart version) is not touched by release-please; update it
together with the version in the chart README in a `feat:` or `fix:` PR.

Repository setup:

- Require these checks for `main` in the repository ruleset, so a release PR
  can't be merged red: `Helm v3.22.2`, `Helm v4.3.2`, `lint-test` and
  `Conventional PR title`. The first two are the Helm versions in the CI
  matrix; update the ruleset when you bump them.
- A GitHub App (so CI runs on the release PR) with *Contents* and *Pull
  requests* write access, installed on this repository, and its credentials as
  the repository secrets `RELEASE_BOT_CLIENT_ID` and `RELEASE_BOT_PRIVATE_KEY`.
