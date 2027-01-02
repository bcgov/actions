#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=../fork-notice.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/fork-notice.sh"

passed=0
failed=0

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "ok  $label"
    passed=$((passed + 1))
  else
    echo "FAIL  $label"
    failed=$((failed + 1))
  fi
}

msg="$(fork_pr_warning)"
assert_contains "$msg" "read-only tokens" "warning mentions read-only tokens"
assert_contains "$msg" "README.md#fork-pull-requests" "warning links to fork docs"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(cd "$root/.." && pwd)"
lint="$root/lint-workflows.sh"
config="$root/arbitre.yaml"

set +e
ARBITRE_VERSION=v0.0.0-missing LINT_CONFIG="$config" bash "$lint" >/tmp/pr-validate-missing-bin.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q "arbitre download failed" /tmp/pr-validate-missing-bin.txt; then
  echo "ok  missing arbitre binary fails the step"
  passed=$((passed + 1))
else
  echo "FAIL  missing arbitre binary fails the step"
  failed=$((failed + 1))
fi

fixture="$(mktemp -d)"
mkdir -p "$fixture/.github/workflows"
cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: ok
on: push
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: $/pr-validate
EOF

set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" bash "$lint" >/tmp/pr-validate-dollar.txt 2>&1
status=$?
set -e
if [[ "$status" -eq 0 ]]; then
  echo "ok  self-repo $/ reference stays green"
  passed=$((passed + 1))
else
  echo "FAIL  self-repo $/ reference stays green"
  cat /tmp/pr-validate-dollar.txt
  failed=$((failed + 1))
fi

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: broken
on: push
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - run: echo ${{ github.evnet }}
EOF

set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" bash "$lint" >/tmp/pr-validate-syntax.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q "evnet" /tmp/pr-validate-syntax.txt; then
  echo "ok  invalid workflow expression fails the step"
  passed=$((passed + 1))
else
  echo "FAIL  invalid workflow expression fails the step"
  cat /tmp/pr-validate-syntax.txt
  failed=$((failed + 1))
fi

mv "$fixture/.github/workflows/ok.yml" "$fixture/.github/workflows/.hidden.yml"
set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" bash "$lint" >/tmp/pr-validate-hidden.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q "evnet" /tmp/pr-validate-hidden.txt; then
  echo "ok  hidden workflow file is linted"
  passed=$((passed + 1))
else
  echo "FAIL  hidden workflow file is linted"
  cat /tmp/pr-validate-hidden.txt
  failed=$((failed + 1))
fi
rm "$fixture/.github/workflows/.hidden.yml"

set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$repo" bash "$lint" >/tmp/pr-validate-repo.txt 2>&1
status=$?
set -e
if [[ "$status" -eq 0 ]]; then
  echo "ok  this repo's workflows stay green"
  passed=$((passed + 1))
else
  echo "FAIL  this repo's workflows stay green"
  cat /tmp/pr-validate-repo.txt
  failed=$((failed + 1))
fi

# Unknown runs-on labels are not checked. Other lint errors still fail.
lint_fixture() { # expected-status label
  local expected="$1" label="$2" status
  set +e
  LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" RUNNER_TEMP="$fixture" bash "$lint" >/tmp/pr-validate-labels.txt 2>&1
  status=$?
  set -e
  if { [[ "$expected" == pass ]] && [[ "$status" -eq 0 ]]; } ||
    { [[ "$expected" == fail ]] && [[ "$status" -ne 0 ]]; }; then
    echo "ok  $label"
    passed=$((passed + 1))
  else
    echo "FAIL  $label"
    cat /tmp/pr-validate-labels.txt
    failed=$((failed + 1))
  fi
}

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: labels
on: push
jobs:
  amd64:
    runs-on: ubuntu-26.04
    steps:
      - uses: $/pr-validate
  arm64:
    runs-on: ubuntu-26.04-arm
    steps:
      - run: echo ok
EOF
lint_fixture pass "ubuntu-26.04 and ubuntu-26.04-arm pass without a runner label list"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: labels
on: push
jobs:
  custom:
    runs-on: this-label-does-not-exist
    steps:
      - run: echo ok
  azure:
    runs-on: bcgov-azure-lz-live-github-managed-runner
    steps:
      - run: echo ok
EOF
lint_fixture pass "unknown runner labels do not fail the lint"

# GitHub syntax that rhysd/actionlint 1.7.12 rejected, so the old linter needed ignores:
# concurrency.queue, the $/ reusable workflow call and the gh aw job keys below.
# No ignores now, so a misspelled key still fails.
cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: queue
on: push
concurrency:
  group: deploy
  cancel-in-progress: false
  queue: max
jobs:
  test:
    runs-on: ubuntu-26.04
    steps:
      - run: echo ok
EOF
lint_fixture pass "concurrency queue: max passes"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: queue-job
on: push
jobs:
  test:
    runs-on: ubuntu-26.04
    concurrency:
      group: deploy
      queue: max
    steps:
      - run: echo ok
EOF
lint_fixture pass "job-level concurrency queue: max passes"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: queue-typo
on: push
concurrency:
  group: deploy
  queues: max
jobs:
  test:
    runs-on: ubuntu-26.04
    steps:
      - run: echo ok
EOF
lint_fixture fail "a misspelled concurrency key still fails"

# Written by gh aw v1.4.8 (MinionTech/vexilon): job.workflow_ref, job.workflow_sha, cache-mode.
cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: gh-aw
on: push
jobs:
  agent:
    runs-on: ubuntu-26.04
    cache-mode: read
    steps:
      - env:
          WORKFLOW_REF: ${{ job.workflow_ref }}
          WORKFLOW_SHA: ${{ job.workflow_sha }}
        run: echo "$WORKFLOW_REF $WORKFLOW_SHA"
  call:
    uses: $/.github/workflows/reusable.yml
EOF
lint_fixture pass "gh aw job keys and a \$/ reusable workflow call pass"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: gh-aw-typo
on: push
jobs:
  agent:
    runs-on: ubuntu-26.04
    cache-mod: read
    steps:
      - run: echo ok
EOF
lint_fixture fail "a misspelled job key still fails"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: gh-aw-typo
on: push
jobs:
  agent:
    runs-on: ubuntu-26.04
    steps:
      - run: echo "${{ job.workflow_rev }}"
EOF
lint_fixture fail "a misspelled job property still fails"

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: labels
on: push
jobs:
  custom:
    runs-on: this-label-does-not-exist
    steps:
      - run: echo ${{ github.evnet }}
EOF
set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" RUNNER_TEMP="$fixture" bash "$lint" >/tmp/pr-validate-labels.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q "evnet" /tmp/pr-validate-labels.txt && ! grep -q "is unknown" /tmp/pr-validate-labels.txt; then
  echo "ok  a real lint error still fails when the workflow also has an unknown runner label"
  passed=$((passed + 1))
else
  echo "FAIL  a real lint error still fails when the workflow also has an unknown runner label"
  cat /tmp/pr-validate-labels.txt
  failed=$((failed + 1))
fi

# Shared list inputs for bcgov/actions* callers: old formats fail, one per line passes.
list_fail() { # label input-line(s)
  local label="$1" body="$2" status
  printf 'name: lists\non: push\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - uses: bcgov/actions/image-tracker@v0.11.0\n        with:\n%s\n' "$body" > "$fixture/.github/workflows/ok.yml"
  set +e
  LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" RUNNER_TEMP="$fixture" bash "$lint" >/tmp/pr-validate-lists.txt 2>&1
  status=$?
  set -e
  if [[ "$status" -ne 0 ]] && grep -q 'list format' /tmp/pr-validate-lists.txt; then
    echo "ok  $label"
    passed=$((passed + 1))
  else
    echo "FAIL  $label"
    cat /tmp/pr-validate-lists.txt
    failed=$((failed + 1))
  fi
}
list_fail "comma-separated triggers fail" "          triggers: backend/, frontend/"
list_fail "space-separated triggers fail" "          triggers: 'backend/ frontend/'"
list_fail "bash-array triggers fail" "          triggers: ('backend/' 'frontend/')"
list_fail "JSON triggers fail" '          triggers: "[\"backend/\", \"frontend/\"]"'
list_fail "bracket list in a block fails" "          triggers: |
            [backend/, frontend/]"
list_fail "folded block (>) triggers fail" "          triggers: >
            backend/
            frontend/"
list_fail "space-separated packages fail" "          packages: api frontend # comment"
list_fail "space-separated package fails" '          package: "api frontend"'
list_fail "comma-separated tags fail" "          tags: latest,prod"
list_fail "space-separated keep_digests fail" "          keep_digests: sha256:aaa sha256:bbb"
list_fail "space-separated components fail" "          components: backend frontend"
list_fail "comma-separated hosts fail" "          hosts: a.example.com,b.example.com"
list_fail "space-separated cleanup_name fails" "          cleanup_name: app db"
list_fail "comma-separated remove_pvc fails" "          remove_pvc: data,logs"
# cert-expiry strips '# comments' from each hosts line before reading the list.
cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: lists
on: push
jobs:
  certs:
    runs-on: ubuntu-24.04
    steps:
      - uses: bcgov/actions-openshift/cert-expiry@v1
        with:
          hosts: |
            a.example.com # production endpoint
            b.example.com
EOF
set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" RUNNER_TEMP="$fixture" bash "$lint" >/tmp/pr-validate-lists.txt 2>&1
status=$?
set -e
if [[ "$status" -eq 0 ]]; then
  echo "ok  commented hosts block passes"
  passed=$((passed + 1))
else
  echo "FAIL  commented hosts block passes"
  cat /tmp/pr-validate-lists.txt
  failed=$((failed + 1))
fi

# Reusable workflow with `with:` written before `uses:`.
cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: lists
on: push
jobs:
  close:
    with:
      packages: api frontend
    permissions:
      packages: write
    uses: bcgov/actions-openshift/.github/workflows/.pr-close.yml@v0.6.0
EOF
set +e
LINT_CONFIG="$config" LINT_WORKSPACE="$fixture" RUNNER_TEMP="$fixture" bash "$lint" >/tmp/pr-validate-lists.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q 'packages: list format' /tmp/pr-validate-lists.txt; then
  echo "ok  with: before uses: is checked"
  passed=$((passed + 1))
else
  echo "FAIL  with: before uses: is checked"
  cat /tmp/pr-validate-lists.txt
  failed=$((failed + 1))
fi

cat > "$fixture/.github/workflows/ok.yml" <<'EOF'
name: lists
on: push
jobs:
  close:
    uses: bcgov/actions-openshift/.github/workflows/.pr-close.yml@v0.6.0
    permissions:
      packages: write
    with:
      packages: |
        api
        frontend
  build:
    runs-on: ubuntu-26.04
    strategy:
      matrix:
        package: [api, frontend]
    steps:
      - uses: bcgov/actions/diff-triggers@v0.11.0
        with:
          triggers: |
            backend/
            'my path/'
            src/{a,b}/**
            ${{ vars.EXTRA_TRIGGER }}
      - uses: bcgov/actions/builder@v0.11.0
        with:
          package: ${{ matrix.package }}
          triggers: ${{ toJSON(fromJSON('["a/", "b/"]')) }}
          tags: latest
      - uses: bcgov/actions/image-tracker@v0.11.0
        with:
          package: "${{ matrix.package }}"
      - uses: bcgov/actions/image-tracker@v0.11.0
        with:
          package: app-${{ matrix.package }}
      - with:
          keep_digests: |
            sha256:aaa
            sha256:bbb
        uses: bcgov/actions/ghcr-cleanup@v0.11.0
      - uses: bcgov/actions/image-tracker@v0.11.0
        with:
          package: backend   
      - run: echo ok
        env:
          packages: curl jq
      - uses: example/apt-install@v1
        with:
          packages: curl jq
          tags: a, b
EOF
lint_fixture pass "one item per line, single values, expressions and other actions pass"


# Title mode goes through the shared enum parser: any case, trimmed, unknown fails.
title_mode() { INPUT_TITLE="$1" node "$repo/shared/inputs.js" enum title strict,warn,off strict; }
assert_contains "$(title_mode ' WARN ')" "warn" "title mode WARN normalizes to warn"
assert_contains "$(title_mode 'Off')" "off" "title mode Off normalizes to off"
assert_contains "$(title_mode '')" "strict" "empty title mode defaults to strict"
set +e
title_mode bogus >/tmp/pr-validate-title-mode.txt 2>&1
status=$?
set -e
if [[ "$status" -ne 0 ]] && grep -q "Use one of: strict, warn, off" /tmp/pr-validate-title-mode.txt; then
  echo "ok  unknown title mode fails"
  passed=$((passed + 1))
else
  echo "FAIL  unknown title mode fails"
  cat /tmp/pr-validate-title-mode.txt
  failed=$((failed + 1))
fi

# The normalized mode, not the raw input, drives the title check conditions.
action_yml="$(cat "$root/action.yml")"
assert_contains "$action_yml" "steps.title-mode.outputs.mode != 'off'" "off skips the title check"
assert_contains "$action_yml" "continue-on-error: \${{ steps.title-mode.outputs.mode == 'warn' }}" "warn does not fail the job"
assert_contains "$action_yml" "steps.title-mode.outputs.mode == 'strict'" "strict shows fix instructions"
if [[ "$action_yml" == *"inputs.title =="* || "$action_yml" == *"inputs.title !="* ]]; then
  echo "FAIL  title conditions use the normalized mode, not the raw input"
  failed=$((failed + 1))
else
  echo "ok  title conditions use the normalized mode, not the raw input"
  passed=$((passed + 1))
fi

rm -rf "$fixture"

echo ""
echo "Passed: $passed, Failed: $failed"
[[ "$failed" -eq 0 ]]
