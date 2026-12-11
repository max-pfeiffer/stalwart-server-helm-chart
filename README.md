# stalwart-server-helm-chart

A production-oriented Helm chart for the [Stalwart](https://stalw.art) mail and
collaboration server.

```bash
helm install stalwart ./charts/stalwart --namespace mail --create-namespace
```

See [charts/stalwart/README.md](charts/stalwart/README.md) for configuration,
the production checklist and clustering.

## Development

```bash
helm lint charts/stalwart --strict
helm template test charts/stalwart -f charts/stalwart/ci/hardened-values.yaml
```

CI ([.github/workflows/lint-test.yaml](.github/workflows/lint-test.yaml)) runs
kubeconform, `ct lint`, and `ct install` on a kind cluster for every value file
in `charts/stalwart/ci/`, including an install against a real PostgreSQL.

## License

MIT
