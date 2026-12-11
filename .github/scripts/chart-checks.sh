#!/usr/bin/env bash
# Static chart checks shared by CI (Helm 3 and 4) and the release job:
# helm lint with the default values and every ci/ values file, then the
# helm-unittest suites. Usage: .github/scripts/chart-checks.sh [chart-dir]
set -euo pipefail

chart="${1:-charts/stalwart}"
unittest_version="v1.3.0"

echo "::group::helm version"
helm version
echo "::endgroup::"

echo "::group::helm lint"
helm lint --strict "$chart"
for values in "$chart"/ci/*.yaml; do
  helm lint --strict "$chart" -f "$values"
done
echo "::endgroup::"

echo "::group::helm-unittest $unittest_version"
if ! helm plugin list | grep -q '^unittest'; then
  # Helm 4 verifies plugin signatures by default; the helm-unittest source is
  # a git repository, which can't be verified. Helm 3 has no --verify flag.
  verify=()
  if helm plugin install --help | grep -q -- "--verify"; then verify=(--verify=false); fi
  helm plugin install https://github.com/helm-unittest/helm-unittest.git \
    --version "$unittest_version" ${verify[@]+"${verify[@]}"}
fi
helm unittest --strict "$chart"
echo "::endgroup::"
