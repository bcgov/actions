#!/usr/bin/env bash
# Download a pinned arbitre binary and lint the workspace. Missing binary is fatal.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

version="${ARBITRE_VERSION:-v3.3.0}"
# SHA-256 of that release's linux_amd64 tarball, from its checksums.txt. Renovate bumps
# both lines together (renovate.json). The tag can move; the asset checksum cannot.
expected_sha256="56bae65c472f5ab3ce72501dbd3d8fa335a78d7f2148f01c1de57de71f437c76"
config="${LINT_CONFIG:?LINT_CONFIG is required}"
lint_mode="${LINT_MODE:-strict}"
case "$lint_mode" in
  strict|warn) ;;
  off) echo "Workflow lint disabled (lint: off)."; exit 0 ;;
  *) echo "::error title=pr-validate lint mode::Unknown lint mode '${lint_mode}' (expected strict, warn, or off)"; exit 1 ;;
esac
workspace="${LINT_WORKSPACE:-${GITHUB_WORKSPACE:-.}}"

if [[ ! -f "$config" ]]; then
  echo "::error title=arbitre config missing::${config}"
  exit 1
fi

# ubuntu-24.04 runners only. Other OS/arch combinations fail instead of skipping the lint.
os="$(uname -s)"
arch="$(uname -m)"
if [[ "$os" != "Linux" || "$arch" != "x86_64" ]]; then
  echo "::error title=arbitre unsupported runner::Linux x86_64 is required (got ${os}/${arch})"
  exit 1
fi

version_num="${version#v}"
url="https://github.com/jdx/arbitre/releases/download/${version}/arbitre_${version_num}_linux_amd64.tar.gz"
bindir="$(mktemp -d)"
archive="$(mktemp)"
trap 'rm -rf "$bindir" "$archive"' EXIT

if ! curl -fsSL "$url" -o "$archive"; then
  echo "::error title=arbitre download failed::Failed to download arbitre ${version}"
  exit 1
fi

if ! printf '%s  %s\n' "$expected_sha256" "$archive" | sha256sum --check --status; then
  echo "::error title=arbitre checksum failed::Checksum mismatch for arbitre ${version}"
  exit 1
fi

if ! tar -xzf "$archive" -C "$bindir" arbitre; then
  echo "::error title=arbitre extract failed::Failed to extract arbitre ${version}"
  exit 1
fi

bin="${bindir}/arbitre"
if [[ ! -x "$bin" ]]; then
  echo "::error title=arbitre missing::arbitre binary not found after download"
  exit 1
fi

cd "$workspace"

# dotglob: hidden files such as .github/workflows/.reusable.yml are workflows too.
shopt -s nullglob dotglob
workflow_files=(.github/workflows/*.yml .github/workflows/*.yaml)
if (( ${#workflow_files[@]} == 0 )); then
  echo "::error title=arbitre workflows missing::No workflow files found in ${workspace}/.github/workflows"
  exit 1
fi
# Pass paths explicitly: without operands arbitre needs a Git checkout and also
# checks composite actions and dependabot.yml, which this step does not promise.
out="${RUNNER_TEMP:-/tmp}/pr-validate-lint-out"
status=0
# Unknown runs-on labels are ignored: a wrong label fails the job at runtime.
# Apart from that rule, every rule of the correctness profile stays on.
"$bin" --no-hints --config-file "$config" --ignore unknown-runner-label "${workflow_files[@]}" | tee "$out" || status=$?

# Shared list inputs (triggers, packages, tags, keep_digests) take one item per
# line or a single value. The linter cannot check input formats, so flag other
# formats passed to bcgov/actions* with the same parser the actions use.
if ! node "${here}/list-inputs.js" "${workflow_files[@]}"; then
  status=1
fi
if [[ "$lint_mode" == "warn" && "$status" -ne 0 ]]; then
  echo "::warning title=pr-validate lint::Workflow lint findings above are warnings only (lint: warn)."
  exit 0
fi
exit "$status"
