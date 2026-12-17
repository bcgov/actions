#!/usr/bin/env bash
# Unit tests for workflow-notifier author discovery, deduplication, and dry-run notifications.

set -euo pipefail

passed=0
failed=0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACTION_SH="${SCRIPT_DIR}/../action.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Create a mock gh wrapper for testing API fallbacks
MOCK_BIN="${TMP_DIR}/bin"
mkdir -p "$MOCK_BIN"

cat << 'EOF' > "${MOCK_BIN}/sleep"
#!/usr/bin/env bash
exit 0
EOF
chmod +x "${MOCK_BIN}/sleep"

cat << 'EOF' > "${MOCK_BIN}/date"
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "-u" ] && [ "${2:-}" = "+%Y-%m-%dT%H:%M:%SZ" ]; then
  printf '%s\n' "2026-09-22T20:39:12Z"
  exit 0
fi
if [ "$#" -eq 0 ]; then
  printf '%s\n' "Wed Sep 23 04:00:00 UTC 2026"
  exit 0
fi
echo "mock-date: unexpected args: $*" >&2
exit 1
EOF
chmod +x "${MOCK_BIN}/date"

cat << 'EOF' > "${MOCK_BIN}/gh"
#!/usr/bin/env bash
set -euo pipefail

if [[ "$*" == *"commits/"*"/pulls"* ]]; then
  json="[]"
  if [ -n "${MOCK_PR_USER:-}" ] || [ -n "${MOCK_PR_MERGER:-}" ]; then
    merger_val="null"
    if [ -n "${MOCK_PR_MERGER:-}" ]; then
      merger_val="\"${MOCK_PR_MERGER}\""
    fi
    user_val="null"
    if [ -n "${MOCK_PR_USER:-}" ]; then
      user_val="\"${MOCK_PR_USER}\""
    fi
    pr_num="${MOCK_PR_NUM:-123}"
    merged_at_val="\"2026-09-05T12:00:00Z\""
    if [ "${MOCK_PR_MERGED:-true}" = "false" ]; then
      merged_at_val="null"
    fi
    json="[{\"number\":${pr_num},\"user\":{\"login\":${user_val}},\"merged_by\":{\"login\":${merger_val}},\"merged_at\":${merged_at_val}}]"
  fi

  found_jq=false
  for arg in "$@"; do
    if [ "${found_jq}" = true ]; then
      if [ -n "${MOCK_FAIL_ATTEMPTS:-}" ]; then
        count=0
        if [ -f "${TMP_DIR}/gh_attempts" ]; then
          count=$(cat "${TMP_DIR}/gh_attempts")
        fi
        count=$((count + 1))
        echo "$count" > "${TMP_DIR}/gh_attempts"
        if [ "$count" -le "$MOCK_FAIL_ATTEMPTS" ]; then
          echo "||"
          exit 0
        fi
      fi
      if [ "${MOCK_PR_MERGED:-true}" = "false" ]; then
        echo "||"
        exit 0
      fi
      if [ -n "${MOCK_PR_USER:-}" ] || [ -n "${MOCK_PR_MERGER:-}" ]; then
        echo "${MOCK_PR_NUM:-123}|${MOCK_PR_MERGER:-}|${MOCK_PR_USER:-}"
      else
        echo "||"
      fi
      exit 0
    fi
    if [ "$arg" = "--jq" ]; then
      found_jq=true
    fi
  done

  echo "$json"
  exit 0
fi

if [ "${1:-}" = "issue" ] && [ "${2:-}" = "list" ]; then
  printf '%s\n' "$@" > "${TMP_DIR}/gh_issue_list_args"
  state=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--state" ]; then
      state="$arg"
    fi
    prev="$arg"
  done
  if [ "$state" = "open" ]; then
    if [ -f "${TMP_DIR}/mock_open_issues" ]; then
      cat "${TMP_DIR}/mock_open_issues"
    fi
    exit 0
  fi
  echo "mock-gh: issue list requires --state open" >&2
  exit 1
fi

if [ "${1:-}" = "issue" ] && [ "${2:-}" = "comment" ]; then
  num="${3:-}"
  body=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--body" ]; then
      body="$arg"
    fi
    if [ "$arg" = "--assignee" ] || [ "$arg" = "--label" ]; then
      echo "mock-gh: comment must not set ${arg}" >&2
      exit 1
    fi
    prev="$arg"
  done
  printf '%s' "$body" > "${TMP_DIR}/gh_comment_body"
  printf '%s\n' "$@" > "${TMP_DIR}/gh_comment_args"
  echo "https://github.com/${GITHUB_REPOSITORY:-bcgov/actions}/issues/${num}#issuecomment-1"
  exit 0
fi

if [ "${1:-}" = "issue" ] && [ "${2:-}" = "edit" ]; then
  printf '%s\n' "$@" > "${TMP_DIR}/gh_edit_args"
  if [ -n "${MOCK_EDIT_FAIL:-}" ]; then
    echo "mock-gh: edit failed" >&2
    exit 1
  fi
  echo "https://github.com/${GITHUB_REPOSITORY:-bcgov/actions}/issues/${3:-0}"
  exit 0
fi

if [ "${1:-}" = "issue" ] && [ "${2:-}" = "create" ]; then
  body=""
  prev=""
  for arg in "$@"; do
    if [ "$prev" = "--body" ]; then
      body="$arg"
    fi
    prev="$arg"
  done
  printf '%s' "$body" > "${TMP_DIR}/gh_create_body"
  printf '%s\n' "$@" > "${TMP_DIR}/gh_create_args"
  echo "https://github.com/${GITHUB_REPOSITORY:-local/repo}/issues/77"
  exit 0
fi

if [[ "$*" == *"/pulls/"*"/files"* ]]; then
  printf '%s\n' "$*" > "${TMP_DIR}/gh_files_args"
  if [ -n "${MOCK_FILES_FAIL:-}" ]; then
    echo "HTTP 403: Resource not accessible by integration" >&2
    printf 'partial.js\n'
    exit 1
  fi
  if [ -n "${MOCK_PR_FILES_FIXTURE:-}" ]; then
    # Replay recorded GitHub list-files pages the way real gh does: the
    # endpoint must be exact, --paginate walks every page and --jq runs
    # per page, so a dropped flag or a wrong filter shows up as wrong output
    endpoint="" jq_filter="" paginate=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        api) ;;
        --paginate) paginate=1 ;;
        --jq) shift; jq_filter="$1" ;;
        -*) echo "mock-gh: unexpected files flag $1" >&2; exit 1 ;;
        *) endpoint="$1" ;;
      esac
      shift
    done
    if ! [[ "$endpoint" =~ ^/repos/[^/]+/[^/]+/pulls/[0-9]+/files$ ]]; then
      echo "mock-gh: bad files endpoint '${endpoint}'" >&2
      exit 1
    fi
    for page in "${MOCK_PR_FILES_FIXTURE}"/page-*.json; do
      if [ -n "$jq_filter" ]; then
        jq -r "$jq_filter" "$page" || exit 1
      else
        cat "$page"
      fi
      [ -n "$paginate" ] || break
    done
    exit 0
  fi
  printf '%b' "${MOCK_PR_FILES:-}"
  exit 0
fi

if [[ "$*" == *"/contents/"* ]] && [ -n "${MOCK_CODEOWNERS_API_PATH:-}" ]; then
  if [ "${MOCK_CODEOWNERS_API_EMPTY_FIRST:-}" = "1" ] && [[ "$*" == *"/contents/.github/CODEOWNERS"* ]]; then
    exit 0
  fi
  if [[ "$*" == *"/contents/${MOCK_CODEOWNERS_API_PATH}"* ]]; then
    printf '%s\n' "${MOCK_CODEOWNERS_API_BODY-* @apiowner}"
    exit 0
  fi
  echo "HTTP 404: Not Found" >&2
  exit 1
fi

# Fallback for unexpected calls
echo "mock-gh: $*" >&2
exit 1
EOF
chmod +x "${MOCK_BIN}/gh"

run_action() {
  local workdir="$1"
  shift
  local out_file="${TMP_DIR}/output.env"
  rm -f "$out_file" \
    "${TMP_DIR}/gh_issue_list_args" \
    "${TMP_DIR}/gh_create_args" \
    "${TMP_DIR}/gh_create_body" \
    "${TMP_DIR}/gh_comment_args" \
    "${TMP_DIR}/gh_comment_body" \
    "${TMP_DIR}/gh_edit_args"

  (
    cd "$workdir"
    env \
      PATH="${MOCK_BIN}:${PATH}" \
      TMP_DIR="${TMP_DIR}" \
      GITHUB_OUTPUT="$out_file" \
      GITHUB_EVENT_NAME="push" \
      GITHUB_EVENT_PATH="" \
      GITHUB_STEP_SUMMARY="" \
      "$@" \
      bash "$ACTION_SH" 2>&1
  )
}

assert_eq() {
  local actual="$1" expected="$2" name="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "✓ $name"
    passed=$((passed + 1))
  else
    echo "✗ $name"
    echo "  Expected: '$expected'"
    echo "  Actual:   '$actual'"
    failed=$((failed + 1))
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" name="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "✓ $name"
    passed=$((passed + 1))
  else
    echo "✗ $name"
    echo "  Expected output to contain: '$needle'"
    echo "  Actual output: '$haystack'"
    failed=$((failed + 1))
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" name="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "✓ $name"
    passed=$((passed + 1))
  else
    echo "✗ $name"
    echo "  Expected output NOT to contain: '$needle'"
    echo "  Actual output: '$haystack'"
    failed=$((failed + 1))
  fi
}

echo "Running workflow-notifier unit tests..."
echo ""

# Setup workspace with CODEOWNERS
FIXTURE_DIR="${TMP_DIR}/fixture"
mkdir -p "${FIXTURE_DIR}/.github"
cat << 'EOF' > "${FIXTURE_DIR}/.github/CODEOWNERS"
* @alice @bob
EOF

# Test 1: notify_author default ("true") on direct push resolves GITHUB_TRIGGERING_ACTOR
test_notify_author_default() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Default Author" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  assert_contains "$out" "Author:    @charlie" "default notify_author includes author in summary"
  assert_contains "$out" "Assignees: charlie" "default notify_author assigns only author when resolved"
  assert_not_contains "$out" "alice" "excludes CODEOWNERS by default when author resolved"
  assert_contains "$out" "Pushed by @charlie" "direct push sets pushed by note"
}

# Test 2: notify_author="true" with GITHUB_ACTOR fallback when TRIGGERING_ACTOR unset
test_notify_author_actor_fallback() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Actor Fallback" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="" \
    GITHUB_ACTOR="david")

  assert_contains "$out" "Author:    @david" "resolves author via GITHUB_ACTOR fallback"
  assert_contains "$out" "Assignees: david" "assigns fallback author"
}

# Test 3: notify_author="false" falls back to CODEOWNERS
test_notify_author_disabled() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Notify Author Disabled" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  assert_not_contains "$out" "Author:    @charlie" "disabled notify_author omits author from summary"
  assert_contains "$out" "Assignees: alice,bob" "disabled notify_author falls back to CODEOWNERS"
  assert_not_contains "$out" "Pushed by @" "disabled notify_author does not add trigger mention"
}

# Test 4: Bot actors (e.g. dependabot[bot]) are filtered out, falling back to CODEOWNERS
test_bot_filter() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Bot Filter" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="dependabot[bot]")

  assert_not_contains "$out" "dependabot[bot]" "filters out bot actor"
  assert_contains "$out" "Assignees: alice,bob" "falls back to CODEOWNERS when bot filtered"
  assert_not_contains "$out" "Pushed by @" "does not add trigger mention for bot"
}

# Test 5: Author deduplication when notify_codeowners="true" and author is in CODEOWNERS
test_author_dedup() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Author Deduplication" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="alice")

  assert_contains "$out" "Author:    @alice" "identifies alice as author"
  assert_contains "$out" "Assignees: alice,bob" "deduplicates alice in assignees list"
  assert_not_contains "$out" "alice,alice" "no duplicate handle in assignees"
}

# Test 5b: Case-insensitive author deduplication with notify_codeowners="true"
test_author_dedup_case_insensitive() {
  local case_fixture="${TMP_DIR}/case_fixture/.github"
  mkdir -p "$case_fixture"
  cat << 'EOF' > "${case_fixture}/CODEOWNERS"
* @Alice @Bob
EOF

  local out
  out=$(run_action "${TMP_DIR}/case_fixture" \
    INPUT_TITLE="Test Case Insensitive Dedup" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="alice")

  assert_contains "$out" "Author:    @alice" "identifies alice as author"
  assert_contains "$out" "Assignees: alice,Bob" "deduplicates Alice case-insensitively"
  assert_not_contains "$out" "Alice," "removes previous uppercase case variant from assignees list"
}

# Test 6: Fallback to PR lookup via gh api on merge commit
test_pr_api_fallback() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test PR API Fallback" \
    INPUT_NOTIFY_AUTHOR="true" \
    RUNNER_DEBUG="1" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    GITHUB_TRIGGERING_ACTOR="github-actions[bot]" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="pr-creator" \
    MOCK_PR_MERGER="pr-merger")

  assert_contains "$out" "Author:    @pr-merger" "resolves merger from PR lookup"
  assert_contains "$out" "Author:    @pr-creator" "resolves creator from PR lookup"
  assert_contains "$out" "Assignees: pr-merger,pr-creator" "assigns PR merger and creator"
  assert_contains "$out" "Merged by @pr-merger" "mentions PR merger in body"
  assert_contains "$out" "Authored by @pr-creator" "mentions PR creator in body"
}

# Test 6b: PR merger and author included on rerun
test_pr_merger_priority_over_rerunner() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test PR Merger Priority" \
    INPUT_NOTIFY_AUTHOR="true" \
    RUNNER_DEBUG="1" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    GITHUB_TRIGGERING_ACTOR="rerun-actor" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="pr-author" \
    MOCK_PR_MERGER="original-merger")

  assert_contains "$out" "Author:    @original-merger" "prioritizes original PR merger"
  assert_contains "$out" "Author:    @pr-author" "includes PR author"
  assert_contains "$out" "Assignees: original-merger,pr-author" "assigns both original merger and PR author"
}

# Test 6c: Bot merger falls back to human PR author
test_pr_bot_merger_falls_back_to_pr_author() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Bot Merger Fallback" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    GITHUB_TRIGGERING_ACTOR="dependabot[bot]" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="human-author" \
    MOCK_PR_MERGER="dependabot[bot]")

  assert_contains "$out" "Author:    @human-author" "falls back to human PR author when PR merged by bot"
  assert_contains "$out" "Assignees: human-author" "assigns human PR author"
  assert_not_contains "$out" "dependabot[bot]" "excludes bot merger"
}

# Test 6d: Same author and merger yields consolidated note
test_pr_same_author_and_merger() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Same Author Merger" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    GITHUB_TRIGGERING_ACTOR="solo-dev" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="solo-dev" \
    MOCK_PR_MERGER="solo-dev")

  assert_contains "$out" "Merged and authored by @solo-dev" "consolidates note when author and merger match"
  assert_contains "$out" "Assignees: solo-dev" "assigns single handle when author matches merger"
}

# Test 6e: notify_codeowners="true" includes CODEOWNERS alongside PR author/merger
test_notify_codeowners_always() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Codeowners Always" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    GITHUB_TRIGGERING_ACTOR="merger1" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="author1" \
    MOCK_PR_MERGER="merger1")

  assert_contains "$out" "Assignees: merger1,author1,alice,bob" "includes actors and CODEOWNERS when notify_codeowners is true"
}

# Test 7: always + missing CODEOWNERS fails with the exact error
test_no_codeowners_always_fails() {
  local empty_fixture="${TMP_DIR}/empty_fixture_always"
  mkdir -p "$empty_fixture"

  local out rc=0
  out=$(run_action "$empty_fixture" \
    INPUT_TITLE="Test No CODEOWNERS always" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="solouser") || rc=$?

  assert_eq "$rc" "1" "always + missing CODEOWNERS exits 1"
  assert_contains "$out" "::error::No names returned from codeowners" "always + missing reports the exact error"
  assert_not_contains "$out" "Assignees:" "always + missing creates no issue"
}

# Test 7a: fallback + author + missing CODEOWNERS passes and assigns the author
test_no_codeowners_fallback_with_author() {
  local empty_fixture="${TMP_DIR}/empty_fixture_fallback_author"
  mkdir -p "$empty_fixture"

  local out rc=0
  out=$(run_action "$empty_fixture" \
    INPUT_TITLE="Test No CODEOWNERS fallback with author" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="fallback" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="solouser") || rc=$?

  assert_eq "$rc" "0" "fallback + author + missing CODEOWNERS exits 0"
  assert_not_contains "$out" "::error::No names returned from codeowners" "fallback + author does not fail the lookup"
  assert_contains "$out" "Assignees: solouser" "fallback + author assigns the author"
}

# Test 7a2: fallback + no author + missing CODEOWNERS fails with the exact error
test_no_codeowners_fallback_no_author() {
  local empty_fixture="${TMP_DIR}/empty_fixture_fallback_none"
  mkdir -p "$empty_fixture"

  local out rc=0
  out=$(run_action "$empty_fixture" \
    INPUT_TITLE="Test No CODEOWNERS fallback no author" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="fallback" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="" \
    GITHUB_ACTOR="") || rc=$?

  assert_eq "$rc" "1" "fallback + no author + missing CODEOWNERS exits 1"
  assert_contains "$out" "::error::No names returned from codeowners" "fallback + no author reports the exact error"
  assert_not_contains "$out" "Assignees:" "fallback + no author creates no issue"
}

# Test 7b: notify_codeowners="false" excludes CODEOWNERS even on scheduled runs
test_notify_codeowners_disabled() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test CODEOWNERS Disabled" \
    INPUT_EVENT_NAME="schedule" \
    INPUT_NOTIFY_CODEOWNERS="never" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true")

  assert_contains "$out" "Assignees: " "assignees is empty when CODEOWNERS disabled on schedule"
  assert_not_contains "$out" "alice" "excludes CODEOWNERS handle alice"
  assert_not_contains "$out" "bob" "excludes CODEOWNERS handle bob"
}

# Test 7c: notify_codeowners="false" and notify_author="false" yields empty assignees
test_notify_all_disabled() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test All Notifications Disabled" \
    INPUT_NOTIFY_CODEOWNERS="never" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  assert_not_contains "$out" "Author:    @" "no author in summary"
  assert_contains "$out" "Assignees: " "assignees is empty"
  assert_not_contains "$out" "charlie" "charlie not assigned"
  assert_not_contains "$out" "alice" "alice not assigned"
}

# Test 8: Event workflow_dispatch assigns operator and sets note
test_workflow_dispatch_event() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Workflow Dispatch" \
    INPUT_EVENT_NAME="workflow_dispatch" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="operator1")

  assert_contains "$out" "Author:    @operator1" "identifies operator"
  assert_contains "$out" "Assignees: operator1" "assigns operator"
  assert_contains "$out" "Dispatched by @operator1" "sets dispatched by note"
  assert_not_contains "$out" "alice" "excludes CODEOWNERS on dispatch by default"
}

# Test 9: Event schedule sets scheduled automation note and falls back to CODEOWNERS
test_schedule_event() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Schedule Event" \
    INPUT_EVENT_NAME="schedule" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="github-actions[bot]")

  assert_contains "$out" "Triggered by scheduled automation" "sets scheduled automation note"
  assert_contains "$out" "Assignees: alice,bob" "falls back to CODEOWNERS on schedule"
  assert_not_contains "$out" "Author:    @" "no human author on schedule"
}

# Test 10: GitHub 10-assignee limit handling
test_ten_assignee_limit() {
  local many_fixture="${TMP_DIR}/many_fixture/.github"
  mkdir -p "$many_fixture"
  cat << 'EOF' > "${many_fixture}/CODEOWNERS"
* @u01 @u02 @u03 @u04 @u05 @u06 @u07 @u08 @u09 @u10 @u11 @u12
EOF

  local out
  out=$(run_action "${TMP_DIR}/many_fixture" \
    INPUT_TITLE="Test 10 Limit" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="leadauthor")

  assert_contains "$out" "--assignee leadauthor,u01,u02,u03,u04,u05,u06,u07,u08,u09" \
    "caps --assignee argument at 10 with author first"
  assert_contains "$out" "Assignees: leadauthor,u01,u02,u03,u04,u05,u06,u07,u08,u09" \
    "caps summary assignees output at 10"
  assert_not_contains "$out" ",u10" "excludes 11th owner from assignees"
}

# Test 11: PR lookup retries on indexing lag and recovers
test_pr_api_retry_success() {
  rm -f "${TMP_DIR}/gh_attempts"
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test PR API Retry" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    INPUT_EVENT_NAME="push" \
    GITHUB_TRIGGERING_ACTOR="github-actions[bot]" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_FAIL_ATTEMPTS="1" \
    MOCK_PR_USER="pr-creator" \
    MOCK_PR_MERGER="pr-merger")

  assert_contains "$out" "Author:    @pr-merger" "retries and resolves merger from PR lookup"
  assert_contains "$out" "Author:    @pr-creator" "retries and resolves creator from PR lookup"
  assert_contains "$out" "Merged by @pr-merger" "mentions PR merger in body after retry"
}

# Test 12: Event pull_request uses neutral Triggered by wording instead of Pushed by / Merged by
test_pull_request_event() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Pull Request Event" \
    INPUT_EVENT_NAME="pull_request" \
    INPUT_DRY_RUN="true" \
    GITHUB_TRIGGERING_ACTOR="pr-reviewer")

  assert_contains "$out" "Author:    @pr-reviewer" "identifies PR triggering actor"
  assert_contains "$out" "Assignees: pr-reviewer" "assigns PR triggering actor"
  assert_contains "$out" "Triggered by @pr-reviewer" "sets neutral Triggered by note on pull_request"
  assert_not_contains "$out" "Pushed by" "does not label pull_request as pushed by"
  assert_not_contains "$out" "Merged by" "does not label pull_request as merged by"
}

# Test 13: Push to branch with an open, unmerged PR ignores unmerged PR and falls back to actor
test_push_to_branch_with_open_unmerged_pr() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Test Unmerged PR Branch Push" \
    INPUT_NOTIFY_AUTHOR="true" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    INPUT_EVENT_NAME="push" \
    GITHUB_TRIGGERING_ACTOR="branch-pusher" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="1234567890abcdef" \
    MOCK_PR_USER="pr-opener" \
    MOCK_PR_MERGER="branch-pusher" \
    MOCK_PR_MERGED="false")

  assert_contains "$out" "Author:    @branch-pusher" "identifies branch pusher as author"
  assert_not_contains "$out" "pr-opener" "does not include unmerged PR author"
  assert_contains "$out" "Pushed by @branch-pusher" "uses Pushed by note instead of Merged by"
  assert_not_contains "$out" "Merged by" "does not label unmerged PR as merged"
}

test_notify_author_default
test_notify_author_actor_fallback
test_notify_author_disabled
test_bot_filter
test_author_dedup
test_author_dedup_case_insensitive
test_pr_api_fallback
test_pr_merger_priority_over_rerunner
test_pr_bot_merger_falls_back_to_pr_author
test_pr_same_author_and_merger
test_notify_codeowners_always
test_no_codeowners_always_fails
test_no_codeowners_fallback_with_author
test_no_codeowners_fallback_no_author
test_notify_codeowners_disabled
test_notify_all_disabled
test_workflow_dispatch_event
test_schedule_event
test_ten_assignee_limit
test_pr_api_retry_success
test_pull_request_event
test_push_to_branch_with_open_unmerged_pr

# One open issue per exact title. Later runs comment; they do not edit the body.
reset_issue_fixtures() {
  rm -f "${TMP_DIR}/mock_open_issues"
}

run_line() {
  local run_id="$1"
  printf -- '- 2026-09-22T20:39:12Z — [run](https://github.com/bcgov/actions/actions/runs/%s)' "$run_id"
}

assert_file_absent() {
  local file="$1" name="$2"
  if [ ! -f "$file" ]; then
    echo "✓ $name"
    passed=$((passed + 1))
  else
    echo "✗ $name"
    echo "  Expected file to be absent: $file"
    failed=$((failed + 1))
  fi
}

test_create_when_no_open_match() {
  reset_issue_fixtures
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="TEST Deployment Failure: api" \
    INPUT_BODY="Boom" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="123" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  local body list_args create_args
  body="$(cat "${TMP_DIR}/gh_create_body")"
  list_args="$(cat "${TMP_DIR}/gh_issue_list_args")"
  create_args="$(cat "${TMP_DIR}/gh_create_args")"

  assert_contains "$out" "Issue:     #77" "create path returns the new issue number"
  assert_contains "$list_args" $'--state\nopen' "lists open issues only"
  assert_contains "$list_args" $'--limit\n100' "scans at most 100 open issues"
  assert_not_contains "$create_args" "--label" "create does not set labels"
  assert_contains "$create_args" "--assignee" "create assigns owners"
  assert_contains "$create_args" "charlie" "create assigns the resolved author"
  assert_contains "$body" "Boom" "create keeps the caller body"
  assert_contains "$body" "Pushed by @charlie" "create keeps the trigger note"
  assert_contains "$body" "[View Workflow Run](https://github.com/bcgov/actions/actions/runs/123)" "create keeps the workflow link"
  assert_file_absent "${TMP_DIR}/gh_comment_body" "create does not comment"
}

test_comment_on_exact_title() {
  reset_issue_fixtures
  printf '%s\n' $'40\tTEST Deployment Failure: api' $'12\tTEST Deployment Failure: api' \
    $'99\tTEST Deployment Failure: api extra' \
    > "${TMP_DIR}/mock_open_issues"

  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="TEST Deployment Failure: api" \
    INPUT_BODY="Boom" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="456" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  local body comment_args
  body="$(cat "${TMP_DIR}/gh_comment_body")"
  comment_args="$(cat "${TMP_DIR}/gh_comment_args")"

  assert_contains "$out" "Issue:     #40" "comment path returns the first exact title match"
  assert_eq "$body" "$(run_line 456)"$'\n\ncc @alice @bob' "comment body is the run line plus codeowners cc (fallback reuse)"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie,alice,bob' "comment path adds author and codeowners as assignees" 
  assert_not_contains "$comment_args" "--assignee" "comment does not assign"
  assert_not_contains "$comment_args" "--label" "comment does not set labels"
  assert_file_absent "${TMP_DIR}/gh_create_body" "comment does not create another issue"
}

test_rejects_old_codeowners_value() {
  local out rc=0
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="t" \
    INPUT_NOTIFY_CODEOWNERS="true" \
    INPUT_DRY_RUN="true" 2>&1) || rc=$?
  assert_eq "$rc" "1" "notify_codeowners true fails"
  assert_contains "$out" "Use one of: always, fallback, never" "error lists the accepted values"
}

test_default_title() {
  reset_issue_fixtures
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    GITHUB_WORKFLOW="Merge" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="789" \
    GITHUB_TRIGGERING_ACTOR="charlie")

  local create_args
  create_args="$(cat "${TMP_DIR}/gh_create_args")"
  assert_contains "$create_args" $'--title\nfix: failure in Merge' "defaults title to fix: failure in workflow"

  local action_yml
  action_yml="$(cat "${SCRIPT_DIR}/../action.yml")"
  assert_not_contains "$action_yml" "labels:" "action.yml does not declare labels input"
  assert_not_contains "$action_yml" "INPUT_LABELS" "action.yml does not pass INPUT_LABELS"
  assert_contains "$action_yml" 'default: "fix: failure in ${{ github.workflow }}"' "action.yml defaults title to workflow failure"
}

test_create_when_no_open_match
test_comment_on_exact_title
test_rejects_old_codeowners_value
test_default_title

# CODEOWNERS matching (#343) and team owners (#344)
MATCH_FIXTURE="${TMP_DIR}/match"
mkdir -p "${MATCH_FIXTURE}/.github"
cat << 'EOF' > "${MATCH_FIXTURE}/.github/CODEOWNERS"
# app owners
* @app1 @app2 # trailing comment @ghost
/.github/workflows/ @wf1 @bcgov/devops ops@example.com
EOF

run_match() {
  run_action "$MATCH_FIXTURE" \
    INPUT_TITLE="Match" \
    INPUT_DRY_RUN="true" \
    INPUT_TOKEN="dummy-token" \
    INPUT_NOTIFY_AUTHOR="false" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" \
    GITHUB_WORKFLOW_REF="bcgov/actions/.github/workflows/merge.yml@refs/heads/main" \
    "$@"
}

test_match_all_default() {
  local out
  out=$(run_match GITHUB_STEP_SUMMARY="${TMP_DIR}/summary.md")
  assert_contains "$out" "Assignees: app1,app2,wf1" "all (default) unions every user handle"
  assert_not_contains "$out" "ghost" "mid-line comment owner is ignored"
  assert_not_contains "$out" "Assignees: app1,app2,wf1,bcgov" "team org is never an assignee"
  assert_contains "$out" "CODEOWNERS teams mentioned (teams cannot be assigned): @bcgov/devops" "team owner mentioned with log"
  assert_contains "$out" "Mentions:  @bcgov/devops" "codeowners team in mentions summary"
  assert_contains "$out" "CODEOWNERS email owners ignored: 1" "email owner ignored with log"
  assert_contains "$(cat "${TMP_DIR}/summary.md")" "CODEOWNERS: .github/CODEOWNERS, mode=all" "step summary names file and mode"
  rm -f "${TMP_DIR}/summary.md"
}

test_match_changed_app_files() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" MOCK_PR_USER="dev" MOCK_PR_NUM="55" MOCK_PR_FILES='src/a.js\nREADME.md\n')
  assert_contains "$out" "Assignees: app1,app2" "changed: app files pick * owners"
  assert_not_contains "$out" "wf1" "changed: workflow owners not picked for app files"
  assert_contains "$out" "mode=changed (PR #55, 2 file(s))" "changed: logs PR and file count"
  assert_contains "$(cat "${TMP_DIR}/gh_files_args")" "/repos/bcgov/actions/pulls/55/files" "changed: reads PR files"
}

test_match_changed_workflow_files() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" MOCK_PR_USER="dev" MOCK_PR_FILES='.github/workflows/pr.yml\n')
  assert_contains "$out" "Assignees: wf1" "changed: workflows-only PR picks workflow owners"
  assert_not_contains "$out" "app1" "changed: last match wins over *"
}

test_match_changed_pull_request_event() {
  echo '{"pull_request":{"number":88}}' > "${TMP_DIR}/event.json"
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" GITHUB_EVENT_NAME="pull_request" GITHUB_EVENT_PATH="${TMP_DIR}/event.json" MOCK_PR_FILES='src/a.js\n')
  assert_contains "$out" "mode=changed (PR #88, 1 file(s))" "changed: pull_request event uses its PR"
  assert_contains "$out" "Assignees: app1,app2" "changed: pull_request event picks owners"
}

test_match_changed_falls_back_to_workflow() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" GITHUB_EVENT_NAME="schedule")
  assert_contains "$out" "Assignees: wf1" "changed without PR falls back to workflow file"
  assert_contains "$out" "fell back to workflow (.github/workflows/merge.yml)" "changed: fallback is logged"
}

test_match_changed_files_error() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" MOCK_PR_USER="dev" MOCK_FILES_FAIL="1")
  assert_contains "$out" "could not list files for PR #123: HTTP 403" "changed: files API error is reported"
  assert_contains "$out" "files lookup failed; fell back to workflow" "changed: failed lookup falls back, never partial"
  assert_contains "$out" "Assignees: wf1" "changed: failed lookup uses workflow owners"
}

test_match_changed_retry_without_author() {
  rm -f "${TMP_DIR}/gh_attempts"
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" MOCK_PR_USER="dev" MOCK_PR_NUM="66" MOCK_FAIL_ATTEMPTS="2" MOCK_PR_FILES='src/a.js\n')
  assert_contains "$out" "mode=changed (PR #66, 1 file(s))" "changed: retries PR lookup when notify_author is false"
  rm -f "${TMP_DIR}/gh_attempts"
}

# Replays a recorded two-page pulls/{n}/files payload through the real
# gh arguments built by pr_changed_files (endpoint, --paginate, --jq)
test_match_changed_recorded_pages() {
  local fixture="${SCRIPT_DIR}/fixtures/pr-files"
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="changed" MOCK_PR_USER="dev" MOCK_PR_NUM="77" MOCK_PR_FILES_FIXTURE="$fixture" GITHUB_STEP_SUMMARY="${TMP_DIR}/summary.md")
  assert_contains "$out" "mode=changed (PR #77, 5 file(s))" "recorded pages: every page is read"
  assert_contains "$out" "Assignees: app1,app2,wf1" "recorded pages: page-2 workflow file adds its owners"
  assert_not_contains "$out" "mock-gh:" "recorded pages: gh args accepted by replay"
  assert_not_contains "$out" "could not list files" "recorded pages: no files lookup error"
  rm -f "${TMP_DIR}/summary.md"
}

# Guards the replay itself: dropping --paginate or the filename filter
# must change the result, or the test above proves nothing
test_recorded_pages_replay_guards() {
  local fixture="${SCRIPT_DIR}/fixtures/pr-files" got
  got=$(env TMP_DIR="$TMP_DIR" MOCK_PR_FILES_FIXTURE="$fixture" "${MOCK_BIN}/gh" api --paginate "/repos/bcgov/actions/pulls/77/files" --jq '.[].filename')
  assert_eq "$got" "$(printf 'src/a.js\nsrc/My Folder/b.js\ndocs/guide.md\n.github/workflows/pr.yml\nsrc/removed.js')" "replay: filenames in page order, spaces kept"
  got=$(env TMP_DIR="$TMP_DIR" MOCK_PR_FILES_FIXTURE="$fixture" "${MOCK_BIN}/gh" api "/repos/bcgov/actions/pulls/77/files" --jq '.[].filename' | wc -l | tr -d ' ')
  assert_eq "$got" "3" "replay: without --paginate only page 1 is returned"
  if env TMP_DIR="$TMP_DIR" MOCK_PR_FILES_FIXTURE="$fixture" "${MOCK_BIN}/gh" api --paginate "/repos/bcgov/actions/pulls/77" --jq '.[].filename' > /dev/null 2>&1; then
    assert_eq "accepted" "rejected" "replay: wrong endpoint is rejected"
  else
    assert_eq "rejected" "rejected" "replay: wrong endpoint is rejected"
  fi
  assert_not_contains "$(sed -n '/pulls\/\${num}\/files/p' "$ACTION_SH")" "per_page=1" "action: files query not page-limited"
  assert_contains "$(sed -n '/pulls\/\${num}\/files/p' "$ACTION_SH")" "--paginate" "action: files query paginates"
  assert_contains "$(sed -n '/pulls\/\${num}\/files/p' "$ACTION_SH")" "--jq '.[].filename'" "action: files query extracts filenames"
}

test_match_workflow() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="workflow" MOCK_PR_USER="dev" MOCK_PR_FILES='src/a.js\n')
  assert_contains "$out" "Assignees: wf1" "workflow: matches failing workflow file only"
  assert_contains "$out" "mode=workflow (.github/workflows/merge.yml)" "workflow: logs path"
}

test_match_rejects_bad_value() {
  local out
  out=$(run_match INPUT_CODEOWNERS_MATCH="paths" || true)
  assert_contains "$out" "codeowners_match" "rejects unknown codeowners_match"
}

test_codeowners_search_order() {
  local dir="${TMP_DIR}/order"
  mkdir -p "${dir}/.github" "${dir}/docs"
  echo "* @root" > "${dir}/CODEOWNERS"
  echo "* @docs" > "${dir}/docs/CODEOWNERS"
  echo "* @gh" > "${dir}/.github/CODEOWNERS"
  local out
  out=$(run_action "$dir" INPUT_TITLE="Order" INPUT_DRY_RUN="true" INPUT_NOTIFY_AUTHOR="false")
  assert_contains "$out" "Assignees: gh" ".github/CODEOWNERS wins over root and docs"
  rm "${dir}/.github/CODEOWNERS"
  out=$(run_action "$dir" INPUT_TITLE="Order" INPUT_DRY_RUN="true" INPUT_NOTIFY_AUTHOR="false")
  assert_contains "$out" "Assignees: root" "root CODEOWNERS wins over docs"
  rm "${dir}/CODEOWNERS"
  out=$(run_action "$dir" INPUT_TITLE="Order" INPUT_DRY_RUN="true" INPUT_NOTIFY_AUTHOR="false")
  assert_contains "$out" "Assignees: docs" "docs/CODEOWNERS used last"
}

test_team_only_codeowners() {
  local dir="${TMP_DIR}/teams"
  mkdir -p "$dir"
  echo "* @bcgov/team-a dev@example.com" > "${dir}/CODEOWNERS"
  local out
  out=$(run_action "$dir" INPUT_TITLE="Teams" INPUT_DRY_RUN="true" INPUT_NOTIFY_AUTHOR="false")
  assert_eq "$(tail -n1 <<< "$out" | xargs)" "Assignees:" "team-only CODEOWNERS assigns nobody"
  assert_not_contains "$out" "--assignee" "no assignee flag for team-only CODEOWNERS"
  assert_contains "$out" "Mentions:  @bcgov/team-a" "team-only CODEOWNERS mentions the team"
}

test_node_matcher() {
  if node --test "${SCRIPT_DIR}/codeowners.test.js" > "${TMP_DIR}/node-test.log" 2>&1; then
    echo "✓ codeowners.js pattern tests"
    passed=$((passed + 1))
  else
    cat "${TMP_DIR}/node-test.log"
    echo "✗ codeowners.js pattern tests"
    failed=$((failed + 1))
  fi
}

test_match_all_default
test_match_changed_app_files
test_match_changed_workflow_files
test_match_changed_pull_request_event
test_match_changed_falls_back_to_workflow
test_match_changed_files_error
test_match_changed_retry_without_author
test_match_changed_recorded_pages
test_recorded_pages_replay_guards
test_match_workflow
test_match_rejects_bad_value
test_codeowners_search_order
test_team_only_codeowners
test_node_matcher

# notify_users: explicit users are assigned, teams are @-mentioned
test_notify_users_users_and_teams() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Notify users" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_NOTIFY_USERS=" @Charlie, dana ,bcgov/team-a, @Alice,@bcgov/Team-A, DANA, @org/team_b.x " \
    GITHUB_TRIGGERING_ACTOR="charlie")
  assert_contains "$out" "Assignees: charlie,dana,Alice,bob" "notify_users: author, then notify_users users, then CODEOWNERS, deduplicated any case"
  assert_contains "$out" "Mentions:  @bcgov/team-a @org/team_b.x" "notify_users: teams mentioned once, @ added"
  assert_not_contains "$out" "--assignee charlie,dana,Alice,bob,bcgov" "notify_users: teams are not assigned"
}

test_notify_users_fallback_with_author_skips_codeowners() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Notify users fallback" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_USERS="dana" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  assert_contains "$out" "Assignees: charlie,dana" "notify_users: fallback with author adds notify_users users only"
  assert_not_contains "$out" "Mentions:" "notify_users: no Mentions line without teams"
}

test_notify_users_never_needs_no_codeowners() {
  local dir="${TMP_DIR}/notify_users_empty"
  mkdir -p "$dir"
  local out rc=0
  out=$(run_action "$dir" \
    INPUT_TITLE="Notify users never" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="never" \
    INPUT_NOTIFY_USERS="dana,@bcgov/team-a" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123") || rc=$?
  assert_eq "$rc" "0" "notify_users: never with no CODEOWNERS file succeeds"
  assert_contains "$out" "CODEOWNERS: none found" "notify_users: never reads no CODEOWNERS"
  assert_not_contains "$out" "contents/" "notify_users: never does not fetch CODEOWNERS"
  assert_not_contains "$out" "mock-gh:" "notify_users: never makes no unexpected gh call"
  assert_contains "$out" "Assignees: dana" "notify_users: never assigns notify_users users only"
  assert_contains "$out" "Mentions:  @bcgov/team-a" "notify_users: never still mentions teams"
}

test_notify_users_ten_assignee_limit() {
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Notify users limit" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_NOTIFY_USERS="h01,h02,h03,h04,h05,h06,h07,h08,h09,h10,h11" \
    GITHUB_TRIGGERING_ACTOR="lead")
  assert_contains "$out" "Assignees: lead,h01,h02,h03,h04,h05,h06,h07,h08,h09" "notify_users: assignees capped at 10 total"
  assert_not_contains "$out" ",h10" "notify_users: 11th assignee dropped"
  assert_not_contains "$(grep 'Assignees:' <<< "$out")" "alice" "notify_users: CODEOWNERS past the cap dropped"
}

test_notify_users_create_body_mentions_teams() {
  reset_issue_fixtures
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Notify users create" \
    INPUT_BODY="Boom" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_USERS="dana,@bcgov/team-a,org/team-b" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="321" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  local body create_args
  body="$(cat "${TMP_DIR}/gh_create_body")"
  create_args="$(cat "${TMP_DIR}/gh_create_args")"
  assert_eq "$body" "$(printf 'Boom\n\nPushed by @charlie\n\ncc @bcgov/team-a @org/team-b\n\n[View Workflow Run](https://github.com/bcgov/actions/actions/runs/321)')" "notify_users: create body mentions teams before the run link"
  assert_contains "$create_args" $'--assignee\ncharlie,dana' "notify_users: create assigns author and notify_users users"
}

test_notify_users_comment_mentions_teams() {
  reset_issue_fixtures
  printf '%s\n' $'41\tNotify users comment' > "${TMP_DIR}/mock_open_issues"
  local out
  out=$(run_action "$FIXTURE_DIR" \
    INPUT_TITLE="Notify users comment" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_USERS="dana,@bcgov/team-a" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="654" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  local body comment_args
  body="$(cat "${TMP_DIR}/gh_comment_body")"
  comment_args="$(cat "${TMP_DIR}/gh_comment_args")"
  assert_eq "$body" "$(run_line 654)"$'\n\ncc @alice @bob @bcgov/team-a' "notify_users: comment on reuse mentions teams and codeowners (fallback reuse)"
  assert_not_contains "$comment_args" "--assignee" "notify_users: comment does not assign"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie,dana,alice,bob' "reuse: current assignees added to reused issue"
  reset_issue_fixtures
}

test_notify_users_rejects_bad_entries() {
  local raw out rc
  for raw in "alice bob" "alice;bob" "@org/team/extra" "-alice" "alice--bob" $'alice\nbob' "al!ce"; do
    rc=0
    out=$(run_action "$FIXTURE_DIR" INPUT_TITLE="t" INPUT_DRY_RUN="true" INPUT_NOTIFY_USERS="$raw" 2>&1) || rc=$?
    assert_eq "$rc" "1" "notify_users: rejects '${raw//$'\n'/\\n}'"
    assert_contains "$out" "::error title=notify_users: invalid entry::" "notify_users: error names the input for '${raw//$'\n'/\\n}'"
  done
}

test_api_fallback_search_order() {
  local dir="${TMP_DIR}/api_empty"
  mkdir -p "$dir"
  local out rc
  for path in ".github/CODEOWNERS" "CODEOWNERS" "docs/CODEOWNERS" ".github/codeowners"; do
    out=$(run_action "$dir" \
      INPUT_TITLE="API fallback ${path}" \
      INPUT_TOKEN="dummy-token" \
      INPUT_DRY_RUN="true" \
      INPUT_NOTIFY_AUTHOR="false" \
      INPUT_NOTIFY_CODEOWNERS="always" \
      MOCK_CODEOWNERS_API_PATH="$path" \
      MOCK_CODEOWNERS_API_BODY="* @api-alice @bcgov/team-x" \
      GITHUB_REPOSITORY="bcgov/actions" \
      GITHUB_SHA="abc123")
    assert_contains "$out" "CODEOWNERS: ${path}, mode=all" "api fallback: finds ${path}"
    assert_contains "$out" "Assignees: api-alice" "api fallback: assigns users from ${path}"
    assert_contains "$out" "CODEOWNERS teams mentioned" "api fallback: logs mentioned teams from ${path}"
  done

  rc=0
  out=$(run_action "$dir" \
    INPUT_TITLE="API fallback empty higher priority" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    MOCK_CODEOWNERS_API_EMPTY_FIRST="1" \
    MOCK_CODEOWNERS_API_PATH="CODEOWNERS" \
    MOCK_CODEOWNERS_API_BODY="* @lower-owner" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" 2>&1) || rc=$?
  assert_eq "$rc" "1" "api fallback: empty higher-priority file stops fallback"
  assert_not_contains "$out" "lower-owner" "api fallback: does not fall through to lower-priority CODEOWNERS"
  assert_contains "$out" "::error::No names returned from codeowners" "api fallback: empty higher-priority file prints exact error"

  rc=0
  out=$(run_action "$dir" \
    INPUT_TITLE="API fallback missing" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    MOCK_CODEOWNERS_API_PATH="nonexistent" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" 2>&1) || rc=$?
  assert_eq "$rc" "1" "api fallback: exits 1 when no search-order path exists"
  assert_contains "$out" "::error::No names returned from codeowners" "api fallback: prints exact missing error"
}

test_codeowners_reuse_mentions_and_assigns() {
  reset_issue_fixtures
  printf '%s\n' $'42\tCodeowners reuse' > "${TMP_DIR}/mock_open_issues"
  local out
  out=$(run_action "$MATCH_FIXTURE" \
    INPUT_TITLE="Codeowners reuse" \
    INPUT_TOKEN="test-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="777")
  local body
  body="$(cat "${TMP_DIR}/gh_comment_body")"
  assert_eq "$body" "$(run_line 777)"$'\n\ncc @app1 @app2 @wf1 @bcgov/devops' "reuse: comment mentions codeowners users and teams"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\napp1,app2,wf1' "reuse: codeowners users added as assignees"
  reset_issue_fixtures
}

test_fallback_reuse_renotifies_codeowners() {
  reset_issue_fixtures
  printf '%s\n' $'43\tFallback reuse' > "${TMP_DIR}/mock_open_issues"
  local out body
  out=$(run_action "$MATCH_FIXTURE" \
    INPUT_TITLE="Fallback reuse" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_USERS="dana" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="888" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  body="$(cat "${TMP_DIR}/gh_comment_body")"
  assert_eq "$body" "$(run_line 888)"$'\n\ncc @app1 @app2 @wf1 @bcgov/devops' "fallback reuse: comment mentions codeowners despite author resolved"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie,dana,app1,app2,wf1' "fallback reuse: author, notify_users and codeowners added as assignees"
  reset_issue_fixtures
}

test_fallback_reuse_fetches_codeowners_via_api() {
  reset_issue_fixtures
  printf '%s\n' $'44\tFallback reuse API' > "${TMP_DIR}/mock_open_issues"
  local dir="${TMP_DIR}/reuse_api_empty"
  mkdir -p "$dir"
  local out body
  out=$(run_action "$dir" \
    INPUT_TITLE="Fallback reuse API" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    MOCK_CODEOWNERS_API_PATH="CODEOWNERS" \
    MOCK_CODEOWNERS_API_BODY="* @api-alice @bcgov/team-x" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="889" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  body="$(cat "${TMP_DIR}/gh_comment_body")"
  assert_eq "$body" "$(run_line 889)"$'\n\ncc @api-alice @bcgov/team-x' "fallback reuse: API codeowners mentioned despite author resolved"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie,api-alice' "fallback reuse: API codeowners user added as assignee"
  reset_issue_fixtures
}

test_fallback_reuse_without_codeowners_warns_and_comments() {
  reset_issue_fixtures
  printf '%s\n' $'45\tFallback reuse none' > "${TMP_DIR}/mock_open_issues"
  local dir="${TMP_DIR}/reuse_none_empty"
  mkdir -p "$dir"
  local out rc=0
  out=$(run_action "$dir" \
    INPUT_TITLE="Fallback reuse none" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_USERS="dana" \
    MOCK_CODEOWNERS_API_PATH="nonexistent" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="890" \
    GITHUB_TRIGGERING_ACTOR="charlie") || rc=$?
  assert_eq "$rc" "0" "fallback reuse without codeowners: still succeeds"
  assert_contains "$out" "owners not re-notified on reuse of issue #45" "fallback reuse without codeowners: warns owners not re-notified"
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie,dana' "fallback reuse without codeowners: author and notify_users still added"
  reset_issue_fixtures
}

test_reuse_assignees_fill_remaining_slots_only() {
  reset_issue_fixtures
  printf '%s\n' $'46\tReuse cap\te1,e2,e3,e4,e5,e6,e7,e8,e9' > "${TMP_DIR}/mock_open_issues"
  local out
  out=$(run_action "$MATCH_FIXTURE" \
    INPUT_TITLE="Reuse cap" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    INPUT_NOTIFY_USERS="dana,erin" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="891" \
    GITHUB_TRIGGERING_ACTOR="charlie")
  assert_contains "$(cat "${TMP_DIR}/gh_edit_args")" $'--add-assignee\ncharlie' "reuse cap: only the one free slot is filled"
  assert_not_contains "$(cat "${TMP_DIR}/gh_edit_args")" "dana" "reuse cap: candidates past the total limit are not added"
  assert_contains "$out" "assignees not added to issue #46 (10-assignee limit, 9 already assigned): dana,erin,app1,app2,wf1" "reuse cap: skipped candidates are reported"
  reset_issue_fixtures
}

test_reuse_edit_failure_posts_no_comment() {
  reset_issue_fixtures
  printf '%s\n' $'47\tReuse edit fail' > "${TMP_DIR}/mock_open_issues"
  local out rc=0
  out=$(run_action "$MATCH_FIXTURE" \
    INPUT_TITLE="Reuse edit fail" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="false" \
    MOCK_EDIT_FAIL="1" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_RUN_ID="892" \
    GITHUB_TRIGGERING_ACTOR="charlie" 2>&1) || rc=$?
  assert_eq "$rc" "1" "reuse edit failure: job fails loud"
  assert_eq "$([ -f "${TMP_DIR}/gh_comment_body" ] && echo yes || echo no)" "no" "reuse edit failure: no comment posted before the failure"
  reset_issue_fixtures
}

test_team_slug_dot_is_not_a_regex() {
  local dir="${TMP_DIR}/team_dot"
  mkdir -p "$dir"
  echo "* @org/prod.ops" > "${dir}/CODEOWNERS"
  local out
  out=$(run_action "$dir" \
    INPUT_TITLE="Team dot" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    INPUT_NOTIFY_USERS="@org/prod-ops")
  assert_contains "$out" "Mentions:  @org/prod-ops @org/prod.ops" "team dedupe compares fixed strings, dot slug kept"
}

test_api_malformed_team_only_fails() {
  local dir="${TMP_DIR}/api_malformed"
  mkdir -p "$dir"
  local out rc=0
  out=$(run_action "$dir" \
    INPUT_TITLE="API malformed team" \
    INPUT_TOKEN="dummy-token" \
    INPUT_DRY_RUN="true" \
    INPUT_NOTIFY_AUTHOR="false" \
    INPUT_NOTIFY_CODEOWNERS="always" \
    MOCK_CODEOWNERS_API_PATH="CODEOWNERS" \
    MOCK_CODEOWNERS_API_BODY="* @bcgov/" \
    GITHUB_REPOSITORY="bcgov/actions" \
    GITHUB_SHA="abc123" 2>&1) || rc=$?
  assert_eq "$rc" "1" "api malformed team-only: exits 1"
  assert_contains "$out" "::error::No names returned from codeowners" "api malformed team-only: not counted as a recipient"
}


test_notify_users_rejects_bad_entries
test_codeowners_reuse_mentions_and_assigns
test_fallback_reuse_renotifies_codeowners
test_fallback_reuse_fetches_codeowners_via_api
test_fallback_reuse_without_codeowners_warns_and_comments
test_reuse_assignees_fill_remaining_slots_only
test_reuse_edit_failure_posts_no_comment
test_team_slug_dot_is_not_a_regex
test_api_malformed_team_only_fails
test_notify_users_users_and_teams
test_notify_users_fallback_with_author_skips_codeowners
test_notify_users_never_needs_no_codeowners
test_notify_users_ten_assignee_limit
test_notify_users_create_body_mentions_teams
test_notify_users_comment_mentions_teams
test_api_fallback_search_order

echo ""
echo "Unit tests finished: ${passed} passed, ${failed} failed."

if [[ "$failed" -gt 0 ]]; then
  exit 1
fi
