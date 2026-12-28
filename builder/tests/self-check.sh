#!/usr/bin/env bash
# Offline checks for builder image targeting (fork/push contract).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../context.sh
source "${SCRIPT_DIR}/../context.sh"

passed=0
failed=0

assert_eq() {
  local actual="$1" expected="$2" name="$3"
  if [ "$actual" = "$expected" ]; then
    echo "ok  $name"
    passed=$((passed + 1))
  else
    echo "FAIL  $name"
    echo "  expected: '$expected'"
    echo "  actual:   '$actual'"
    failed=$((failed + 1))
  fi
}

assert_empty() {
  local actual="$1" name="$2"
  assert_eq "$actual" "" "$name"
}

assert_contains() {
  local haystack="$1" needle="$2" name="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "ok  $name"
    passed=$((passed + 1))
  else
    echo "FAIL  $name"
    echo "  expected to contain: '$needle'"
    echo "  actual: '$haystack'"
    failed=$((failed + 1))
  fi
}

assert_eq "$(image_path_for backend bcgov/actions actions)" "bcgov/actions/backend" \
  "multi-package image path"
assert_eq "$(image_path_for actions bcgov/actions actions)" "bcgov/actions" \
  "single-package image path when package matches repo name"
assert_eq "$(image_path_for Backend BcGov/Actions Actions)" "bcgov/actions/backend" \
  "image path is lowercased"

assert_eq "$(source_sha abcdef githubsha)" "abcdef" "source_sha prefers PR head"
assert_eq "$(source_sha '' githubsha)" "githubsha" "source_sha falls back to github.sha"

assert_eq "$(apply_revision_label $'org.opencontainers.image.revision=merge\norg.opencontainers.image.title=app\n' headsha)" $'org.opencontainers.image.title=app\norg.opencontainers.image.revision=headsha' "apply_revision_label replaces merge SHA"
assert_eq "$(apply_revision_label '' headsha)" "org.opencontainers.image.revision=headsha" "apply_revision_label sets revision when labels empty"
assert_eq "$(apply_revision_label $'org.opencontainers.image.title=app\n' '')" "org.opencontainers.image.title=app" "apply_revision_label leaves labels when sha empty"

assert_eq "$(merge_sha_tag $'123\n' abcdef)" $'123\nabcdef' "merge_sha_tag appends SHA"
assert_eq "$(merge_sha_tag $'abcdef\n123\n' abcdef)" $'abcdef\n123' "merge_sha_tag does not duplicate SHA"
assert_eq "$(merge_sha_tag '' abcdef)" "abcdef" "merge_sha_tag works when tags are empty (push)"
assert_eq "$(merge_sha_tag $'PR-123\n' ABCDEF)" $'pr-123\nabcdef' "merge_sha_tag lowercases"

assert_eq "$(publish_repository push bcgov/actions '')" "bcgov/actions" "push publishes to workflow repo"
assert_eq "$(publish_repository pull_request bcgov/actions bcgov/actions)" "bcgov/actions" "same-repo PR publishes to workflow repo"
assert_eq "$(publish_repository pull_request bcgov/actions fork/actions)" "fork/actions" "fork PR targets fork GHCR"
assert_eq "$(publish_repository push fork/actions '')" "fork/actions" "fork push targets fork GHCR"

can_push_packages push bcgov/actions '' && assert_eq "$?" "0" "push can publish"
can_push_packages pull_request bcgov/actions bcgov/actions && assert_eq "$?" "0" "same-repo PR can publish"
if can_push_packages pull_request bcgov/actions fork/actions; then
  echo "FAIL  fork PR cannot publish"
  failed=$((failed + 1))
else
  echo "ok  fork PR cannot publish"
  passed=$((passed + 1))
fi

assert_empty "$(refuse_reason push bcgov/actions '')" "push is allowed"
assert_empty "$(refuse_reason pull_request bcgov/actions fork/actions)" "fork pull_request is allowed"
assert_empty "$(refuse_reason pull_request bcgov/actions bcgov/actions)" "same-repo PR is allowed"
assert_empty "$(refuse_reason workflow_dispatch bcgov/actions '')" "workflow_dispatch is allowed"

fork_prt="$(refuse_reason pull_request_target bcgov/actions fork/actions)"
assert_contains "$fork_prt" "refuses pull_request_target" "fork pull_request_target is refused"
assert_contains "$fork_prt" "checks out PR head" "pull_request_target message uses correct verb"
assert_contains "$fork_prt" "pull_request workflow instead" "pull_request_target message steers to pull_request"
assert_contains "$fork_prt" "builder/README.md#fork-builds" "pull_request_target message links to docs"

assert_empty "$(refuse_reason pull_request_target bcgov/actions bcgov/actions)" \
  "same-repo pull_request_target is allowed"

msg="$(fork_visibility_message)"
assert_contains "$msg" "Images built from forks require" "visibility message states the requirement"
assert_contains "$msg" "package visibility to public" "visibility message names the fix"
assert_contains "$msg" "builder/README.md#fork-builds" "visibility message links to docs"

pr_msg="$(fork_pr_publish_message bcgov/actions/backend abcdef)"
assert_contains "$pr_msg" "Fork pull_request cannot push" "fork PR notice explains read-only"
assert_contains "$pr_msg" "ghcr.io/bcgov/actions/backend:abcdef" "fork PR notice names the image"
assert_contains "$pr_msg" "push to your fork" "fork PR notice points to fork push"

assert_eq "$(is_fork_repository true && echo yes || echo no)" "yes" "is_fork_repository true"
assert_eq "$(is_fork_repository false && echo yes || echo no)" "no" "is_fork_repository false"

assert_eq "$(ghcr_package backend '')" "backend" "empty architecture keeps the package"
assert_eq "$(ghcr_package backend amd64)" "backend" "amd64 keeps the package"
assert_eq "$(ghcr_package Backend AMD64)" "backend" "amd64 package is lowercased"
assert_eq "$(ghcr_package backend arm64)" "backend-arm64" "arm64 publishes a separate package"
assert_eq "$(ghcr_package Backend ARM64)" "backend-arm64" "arm64 package is lowercased"
assert_eq "$(image_path_for "$(ghcr_package actions '')" bcgov/actions actions)" "bcgov/actions" "empty architecture keeps a single-package repo path"
assert_eq "$(image_path_for "$(ghcr_package actions arm64)" bcgov/actions actions)" "bcgov/actions/actions-arm64" "arm64 single-package repo publishes under a suffixed name"
assert_eq "$(ghcr_package backend 'linux/arm64' >/dev/null && echo ok || echo rejected)" "rejected" "ghcr_package rejects a platform list"
assert_eq "$(runner_matches '' X64 && echo yes || echo no)" "yes" "empty architecture accepts an Intel runner"
assert_eq "$(runner_matches amd64 X64 && echo yes || echo no)" "yes" "amd64 accepts an Intel runner"
assert_eq "$(runner_matches arm64 ARM64 && echo yes || echo no)" "yes" "arm64 accepts an ARM64 runner"
assert_eq "$(runner_matches arm64 aarch64 && echo yes || echo no)" "yes" "arm64 accepts an aarch64 runner"
assert_eq "$(runner_matches '' ARM64 && echo yes || echo no)" "no" "empty architecture rejects an ARM runner"
assert_eq "$(runner_matches amd64 ARM64 && echo yes || echo no)" "no" "amd64 rejects an ARM runner"
assert_eq "$(runner_matches arm64 X64 && echo yes || echo no)" "no" "arm64 rejects an Intel runner"

SHARED_INPUTS="${SCRIPT_DIR}/../../shared/inputs.js"
if command -v node >/dev/null 2>&1; then
  assert_eq "$(INPUT_STRICT='' node "$SHARED_INPUTS" bool strict true)" "true" "shared strict defaults empty to true"
  assert_eq "$(INPUT_STRICT='FALSE' node "$SHARED_INPUTS" bool strict true)" "false" "shared strict accepts FALSE"
  assert_eq "$(INPUT_STRICT=' true ' node "$SHARED_INPUTS" bool strict true)" "true" "shared strict accepts trimmed true"
  for bad_strict in maybe 1 yes $'true\nfalse'; do
    assert_eq "$(INPUT_STRICT="$bad_strict" node "$SHARED_INPUTS" bool strict true >/dev/null 2>&1 && echo ok || echo rejected)" \
      "rejected" "shared strict rejects '${bad_strict//$'\n'/\\n}'"
  done
else
  echo "SKIP  shared/inputs.js checks (node not installed)"
fi

run_sc() {
  # $1=name $2=strict $3=sbom_status $4=sbom_reason $5=upload $6=can_attest $7=attest $8=expected_rc
  local summary_file rc=0 out
  summary_file="$(mktemp)"
  out="$(evaluate_supply_chain "$2" "$3" "$4" "$5" "$6" "$7" "ghcr.io/bcgov/app@sha256:abc" "$summary_file")" || rc=$?
  assert_eq "$rc" "$8" "$1 (exit)"
  SC_OUT="$out"
  SC_SUMMARY="$(cat "$summary_file")"
  rm -f "$summary_file"
}

run_sc "supply chain ok (non-strict)" false ok "" success true success 0
assert_empty "$SC_OUT" "supply chain ok emits no annotation"
assert_empty "$SC_SUMMARY" "supply chain ok writes no alert summary"

run_sc "supply chain ok (strict)" true ok "" success true success 0
assert_empty "$SC_OUT" "supply chain strict ok emits no annotation"

run_sc "inaccessible image (non-strict)" false inaccessible "docker manifest inspect failed" skipped true success 0
assert_contains "$SC_OUT" "::warning title=builder:sbom-missing::[builder:sbom-missing]" "inaccessible non-strict warns"
assert_contains "$SC_SUMMARY" "SBOM missing" "inaccessible summary names missing SBOM"
assert_contains "$SC_SUMMARY" 'strict: "true"' "non-strict summary mentions strict mode"

run_sc "inaccessible image (strict)" true inaccessible "docker manifest inspect failed" skipped true success 1
assert_contains "$SC_OUT" "::error title=builder:sbom-missing::[builder:sbom-missing]" "inaccessible strict errors"
assert_contains "$SC_SUMMARY" "[!CAUTION]" "strict summary uses CAUTION alert"
assert_contains "$SC_SUMMARY" "Preferred fix:" "strict summary points to preferred fix"
assert_contains "$SC_SUMMARY" 'strict: "false"' "strict summary mentions temporary opt-out"

run_sc "syft install failed (non-strict)" false syft_install_failed "exit 6: dns" skipped true success 0
assert_contains "$SC_OUT" "::warning title=builder:sbom-missing::[builder:sbom-missing]" "syft install failure non-strict warns"

run_sc "syft install failed (strict)" true syft_install_failed "exit 6: dns" skipped true success 1
assert_contains "$SC_OUT" "Syft installation failed (exit 6: dns)" "syft install failure details reported"

run_sc "syft scan failed (non-strict)" false syft_failed "exit 1: bad image" skipped true success 0
assert_contains "$SC_OUT" "::warning title=builder:sbom-missing::[builder:sbom-missing]" "syft failure non-strict warns"
assert_contains "$SC_OUT" "Syft scan failed (exit 1: bad image)" "syft failure reason included"

run_sc "syft scan failed (strict)" true syft_failed "exit 1: bad image" skipped true success 1
assert_contains "$SC_OUT" "::error title=builder:sbom-missing::[builder:sbom-missing]" "syft failure strict errors"

run_sc "unexpected empty sbom_status (strict)" true "" "" skipped true success 1
assert_contains "$SC_OUT" "::error title=builder:sbom-missing::[builder:sbom-missing]" "empty sbom_status strict errors"

run_sc "upload failed (non-strict)" false ok "" failure true success 0
assert_contains "$SC_OUT" "::warning title=builder:sbom-upload-failed::[builder:sbom-upload-failed]" "upload failure non-strict warns"

run_sc "upload failed (strict)" true ok "" failure true success 1
assert_contains "$SC_OUT" "::error title=builder:sbom-upload-failed::[builder:sbom-upload-failed]" "upload failure strict errors"

run_sc "upload skipped (non-strict)" false ok "" skipped true success 0
assert_contains "$SC_OUT" "::warning title=builder:sbom-upload-failed::[builder:sbom-upload-failed]" "upload skipped non-strict warns"

run_sc "upload skipped (strict)" true ok "" skipped true success 1
assert_contains "$SC_OUT" "::error title=builder:sbom-upload-failed::[builder:sbom-upload-failed]" "upload skipped strict errors"

run_sc "missing attestation permissions (non-strict)" false ok "" success false skipped 0
assert_contains "$SC_OUT" "::warning title=builder:attestation-skipped::[builder:attestation-skipped]" "missing perms non-strict warns"
assert_contains "$SC_SUMMARY" "contents: read" "missing perms summary includes contents: read"
assert_contains "$SC_SUMMARY" "id-token: write" "missing perms summary includes id-token: write"
assert_contains "$SC_SUMMARY" "attestations: write" "missing perms summary includes attestations: write"

run_sc "missing attestation permissions (strict)" true ok "" success false skipped 1
assert_contains "$SC_OUT" "::error title=builder:attestation-skipped::[builder:attestation-skipped]" "missing perms strict errors"

run_sc "attestation failed (non-strict)" false ok "" success true failure 0
assert_contains "$SC_OUT" "::warning title=builder:attestation-failed::[builder:attestation-failed]" "attestation failure non-strict warns"

run_sc "attestation failed (strict)" true ok "" success true failure 1
assert_contains "$SC_OUT" "::error title=builder:attestation-failed::[builder:attestation-failed]" "attestation failure strict errors"
assert_contains "$SC_SUMMARY" "attestations: write" "attestation failure summary includes permissions block"

run_sc "attestation skipped unexpectedly (non-strict)" false ok "" success true skipped 0
assert_contains "$SC_OUT" "::warning title=builder:attestation-failed::[builder:attestation-failed]" "attestation skipped non-strict warns"

run_sc "attestation skipped unexpectedly (strict)" true ok "" success true skipped 1
assert_contains "$SC_OUT" "::error title=builder:attestation-failed::[builder:attestation-failed]" "attestation skipped strict errors"

run_sc "combined sbom and attestation failure (strict)" true syft_failed "exit 1" skipped false skipped 1
assert_contains "$SC_OUT" "[builder:sbom-missing]" "combined failure reports sbom"
assert_contains "$SC_OUT" "[builder:attestation-skipped]" "combined failure reports attestation"
assert_eq "$(grep -c '^### SBOM and Attestation Status$' <<< "$SC_SUMMARY")" "1" "combined failure writes one summary block"

run_sc "sanitizes workflow-command and markdown injection" true syft_failed $'bad\n::error::injected%0A`tick`' skipped true success 1
assert_eq "$(printf '%s\n' "$SC_OUT" | wc -l)" "1" "sanitized annotation stays single-line"
assert_contains "$SC_OUT" "%250A" "percent escapes are neutralized in annotations"
if [[ "$SC_SUMMARY" == *'`tick`'* ]]; then
  echo "FAIL  backticks neutralized in summary"
  failed=$((failed + 1))
else
  echo "ok  backticks neutralized in summary"
  passed=$((passed + 1))
fi

echo ""
echo "Passed: ${passed}, Failed: ${failed}"
[ "$failed" -eq 0 ]
