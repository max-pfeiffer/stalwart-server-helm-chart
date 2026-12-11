# stalwart-server-helm-chart

A production-oriented Helm chart for the [Stalwart](https://stalw.art) mail and
collaboration server.

It is published as a signed OCI chart on GitHub Container Registry:

```bash
helm install stalwart oci://ghcr.io/max-pfeiffer/charts/stalwart \
  --version <version> --namespace mail --create-namespace
```

Versions are listed on the
[releases page](https://github.com/max-pfeiffer/stalwart-server-helm-chart/releases).

See [charts/stalwart/README.md](charts/stalwart/README.md) for configuration,
the production checklist and clustering.

## Development

```bash
helm lint charts/stalwart --strict
helm template test charts/stalwart -f charts/stalwart/ci/hardened-values.yaml
```

CI ([.github/workflows/lint-test.yaml](.github/workflows/lint-test.yaml)) runs
`helm lint` and the helm-unittest suites on Helm 3 and Helm 4
([.github/scripts/chart-checks.sh](.github/scripts/chart-checks.sh), also used
by the release), then kubeconform, `ct lint`, and `ct install` on a kind cluster
for every value file in `charts/stalwart/ci/`, including an install against a
real PostgreSQL.

## Releasing

Releases are automated with
[release-please](https://github.com/googleapis/release-please)
([.github/workflows/release.yaml](.github/workflows/release.yaml)):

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

CI runs lint and the unit tests on Helm 3 (bundled with Argo CD and Flux) and
Helm 4, and the install tests on a kind cluster. Require these checks for
`main` in the repository ruleset, so a release PR can't be merged red:
`Helm v3.22.2`, `Helm v4.3.2`, `lint-test` and `Conventional PR title`.

`appVersion` (the Stalwart version) is not touched by release-please; update it
together with the image tag in a `feat:` or `fix:` PR.

The release workflow needs a GitHub App (so CI runs on the release PR) with
*Contents* and *Pull requests* write access, installed on this repository,
and its credentials as the repository secrets `RELEASE_BOT_CLIENT_ID` and
`RELEASE_BOT_PRIVATE_KEY`.

## License

MIT
