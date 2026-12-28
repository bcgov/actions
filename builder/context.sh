# Image targeting helpers for builder. Sourced by action.yml and tests.
# Not executed directly.

# ghcr_package PACKAGE ARCHITECTURE
# Package name published to GHCR. Empty and amd64 keep PACKAGE.
# arm64 publishes PACKAGE-arm64. Any other value fails.
ghcr_package() {
  local package="${1,,}"
  case "${2,,}" in
    '' | amd64) printf '%s\n' "$package" ;;
    arm64) printf '%s-arm64\n' "$package" ;;
    *) return 1 ;;
  esac
}

# runner_matches ARCHITECTURE RUNNER_ARCH
# Deploy packages are amd64. Empty and amd64 require an amd64 runner.
# arm64 is only the Mac/Podman package, and it requires an arm64 runner.
runner_matches() {
  local arch="${1,,}"
  local runner="${2,,}"
  case "$arch" in
    '' | amd64)
      case "$runner" in
        x64 | amd64 | x86_64) return 0 ;;
        *) return 1 ;;
      esac
      ;;
    arm64)
      case "$runner" in
        arm64 | aarch64) return 0 ;;
        *) return 1 ;;
      esac
      ;;
    *) return 1 ;;
  esac
}

# image_path_for PACKAGE GITHUB_REPOSITORY REPO_NAME
# Prints owner/repo or owner/repo/package (lowercased).
image_path_for() {
  local package="${1,,}"
  local gh_repo="${2,,}"
  local repo_name="${3,,}"
  if [ "$package" = "$repo_name" ]; then
    printf '%s\n' "$gh_repo"
  else
    printf '%s/%s\n' "$gh_repo" "$package"
  fi
}

# source_sha HEAD_SHA GITHUB_SHA
# Prefer PR head (the commit deploy will pull), else the triggering commit.
source_sha() {
  local head_sha="$1"
  local github_sha="$2"
  if [ -n "$head_sha" ]; then
    printf '%s\n' "$head_sha"
  else
    printf '%s\n' "$github_sha"
  fi
}

# apply_revision_label LABELS SHA
# Prints labels with org.opencontainers.image.revision set to SHA (the commit
# we tagged and checked out). Drops any existing revision line so metadata-action
# cannot stamp GITHUB_SHA (the throwaway PR merge ref). Empty SHA: labels unchanged.
apply_revision_label() {
  local labels="$1"
  local sha="$2"
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    case "$line" in
      org.opencontainers.image.revision=*) continue ;;
    esac
    printf '%s\n' "$line"
  done <<EOF
${labels}
EOF
  if [ -n "$sha" ]; then
    printf 'org.opencontainers.image.revision=%s\n' "$sha"
  fi
}

# merge_sha_tag TAGS_MULTILINE SHA
# Prints tags with SHA appended if missing. Drops empty lines. Lowercases.
merge_sha_tag() {
  local tags="$1"
  local sha="${2,,}"
  local found=0
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    line="${line,,}"
    printf '%s\n' "$line"
    [ "$line" = "$sha" ] && found=1
  done <<EOF
${tags}
EOF
  if [ -n "$sha" ] && [ "$found" -eq 0 ]; then
    printf '%s\n' "$sha"
  fi
}

# is_fork_pr GH_REPOSITORY HEAD_REPO
# True when a pull_request originates from a different repository (fork).
is_fork_pr() {
  local gh_repo="${1,,}"
  local head_repo="${2,,}"
  [ -n "$head_repo" ] && [ "$head_repo" != "$gh_repo" ]
}

# publish_repository EVENT_NAME GH_REPOSITORY HEAD_REPO
# GHCR owner/repo (or fork head repo on fork pull_request) where images live.
publish_repository() {
  local event_name="$1"
  local gh_repo="${2,,}"
  local head_repo="${3,,}"

  if [ "$event_name" = "pull_request" ] && is_fork_pr "$gh_repo" "$head_repo"; then
    printf '%s\n' "$head_repo"
    return
  fi
  printf '%s\n' "$gh_repo"
}

# can_push_packages EVENT_NAME GH_REPOSITORY HEAD_REPO
# Exits 0 when this run may push/retag to GHCR; 1 on read-only fork pull_request.
can_push_packages() {
  local event_name="$1"
  local gh_repo="${2,,}"
  local head_repo="${3,,}"

  if [ "$event_name" = "pull_request" ] && is_fork_pr "$gh_repo" "$head_repo"; then
    return 1
  fi
  return 0
}

BUILDER_FORK_DOCS_URL="${BUILDER_FORK_DOCS_URL:-https://github.com/bcgov/actions/blob/main/builder/README.md#fork-builds}"

# fork_visibility_message [DOCS_URL]
fork_visibility_message() {
  local docs_url="${1:-$BUILDER_FORK_DOCS_URL}"
  printf 'Images built from forks require that the fork set package visibility to public. See %s for details.' \
    "$docs_url"
}

# fork_pr_publish_message IMAGE_PATH SOURCE_SHA [DOCS_URL]
fork_pr_publish_message() {
  local image_path="$1"
  local source_sha="$2"
  local docs_url="${3:-$BUILDER_FORK_DOCS_URL}"
  printf 'Fork pull_request cannot push to GHCR (read-only token). Build validates only; images publish on push to your fork at ghcr.io/%s:%s. See %s for details.' \
    "$image_path" "$source_sha" "$docs_url"
}

# is_fork_repository REPO_IS_FORK
# REPO_IS_FORK is the string "true" or "false" from github.event.repository.fork.
is_fork_repository() {
  [ "${1,,}" = "true" ]
}

# refuse_reason EVENT_NAME GITHUB_REPOSITORY HEAD_REPO
# Prints a reason to refuse, or nothing if the action may proceed.
refuse_reason() {
  local event_name="$1"
  local gh_repo="${2,,}"
  local head_repo="${3,,}"

  if [ "$event_name" != "pull_request_target" ]; then
    return 0
  fi

  if ! is_fork_pr "$gh_repo" "$head_repo"; then
    return 0
  fi

  printf '%s\n' "builder refuses pull_request_target from a fork. That event has write access to ghcr.io/${gh_repo} and this action checks out PR head, which would publish an untrusted image to the base registry. Use the same pull_request workflow instead; images publish on push to the fork. See ${BUILDER_FORK_DOCS_URL}"
}

# sanitize_annotation VALUE
# Normalizes text for a single-line GitHub Actions workflow command value:
# collapses CR/LF to spaces, trims edges, and escapes '%' so %0A/%0D cannot inject
# extra commands.
sanitize_annotation() {
  local v="${1:-}"
  v="${v//$'\r'/ }"
  v="${v//$'\n'/ }"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  v="${v//%/%25}"
  printf '%s' "$v"
}

# sanitize_code_span VALUE
# Normalizes text for display inside a Markdown inline code span on a single line.
sanitize_code_span() {
  local v="${1:-}"
  v="${v//$'\r'/ }"
  v="${v//$'\n'/ }"
  v="${v//\`/\'}"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  printf '%s' "$v"
}

# evaluate_supply_chain STRICT SBOM_STATUS SBOM_REASON UPLOAD_OUTCOME CAN_ATTEST ATTEST_OUTCOME IMAGE SUMMARY_FILE
# Emits distinct, greppable annotations and a prominent job-summary entry when
# SBOM generation/upload or build-provenance attestation failed or was skipped.
# Returns 0 when strict != true, and 1 when strict=true and anything
# is missing or failed. Default is strict=true.
evaluate_supply_chain() {
  local strict="${1:-true}"
  local sbom_status="${2:-}"
  local sbom_reason="${3:-}"
  local upload_outcome="${4:-}"
  local can_attest="${5:-}"
  local attest_outcome="${6:-}"
  local image="${7:-}"
  local summary_file="${8:-}"

  local safe_reason_ann safe_reason_md safe_image_ann safe_image_md
  local safe_upload_ann safe_upload_md safe_sbom_ann safe_sbom_md safe_attest_ann safe_attest_md
  safe_reason_ann="$(sanitize_annotation "$sbom_reason")"
  safe_reason_md="$(sanitize_code_span "$sbom_reason")"
  safe_image_ann="$(sanitize_annotation "${image:-image}")"
  safe_image_md="$(sanitize_code_span "${image:-image}")"
  safe_upload_ann="$(sanitize_annotation "${upload_outcome:-missing}")"
  safe_upload_md="$(sanitize_code_span "${upload_outcome:-missing}")"
  safe_sbom_ann="$(sanitize_annotation "${sbom_status:-missing}")"
  safe_sbom_md="$(sanitize_code_span "${sbom_status:-missing}")"
  safe_attest_ann="$(sanitize_annotation "${attest_outcome:-missing}")"
  safe_attest_md="$(sanitize_code_span "${attest_outcome:-missing}")"

  local -a tags=()
  local -a messages=()
  local -a details=()
  local need_perms=false

  case "$sbom_status" in
    ok)
      if [ "$upload_outcome" = "failure" ]; then
        tags+=("builder:sbom-upload-failed")
        messages+=("SBOM artifact upload failed for ${safe_image_ann}. Check the 'Upload SBOMs' step logs.")
        details+=("**SBOM upload failed** (CycloneDX + SPDX artifacts missing for \`${safe_image_md}\`): check the \`Upload SBOMs\` step logs.")
      elif [ "$upload_outcome" != "success" ]; then
        tags+=("builder:sbom-upload-failed")
        messages+=("SBOM artifact upload did not succeed (outcome: ${safe_upload_ann}) for ${safe_image_ann}.")
        details+=("**SBOM upload did not run or succeed** (outcome: \`${safe_upload_md}\`, CycloneDX + SPDX artifacts missing for \`${safe_image_md}\`).")
      fi
      ;;
    inaccessible)
      tags+=("builder:sbom-missing")
      messages+=("SBOM skipped: cannot access image ${safe_image_ann}. CycloneDX and SPDX SBOMs were not generated.")
      details+=("**SBOM missing** (CycloneDX + SPDX): image \`${safe_image_md}\` was not accessible via \`docker manifest inspect\`.")
      ;;
    syft_install_failed)
      tags+=("builder:sbom-missing")
      messages+=("SBOM generation failed: Syft installation failed${safe_reason_ann:+ (${safe_reason_ann})}. CycloneDX and SPDX SBOMs were not generated.")
      details+=("**SBOM missing** (CycloneDX + SPDX): Syft installation failed${safe_reason_md:+ (\`${safe_reason_md}\`)}.")
      ;;
    syft_failed)
      tags+=("builder:sbom-missing")
      messages+=("SBOM generation failed: Syft scan failed${safe_reason_ann:+ (${safe_reason_ann})}. CycloneDX and SPDX SBOMs were not generated.")
      details+=("**SBOM missing** (CycloneDX + SPDX): Syft scan failed${safe_reason_md:+ (\`${safe_reason_md}\`)}.")
      ;;
    *)
      tags+=("builder:sbom-missing")
      messages+=("SBOM generation did not succeed (status: ${safe_sbom_ann}) for ${safe_image_ann}. CycloneDX and SPDX SBOMs were not generated.")
      details+=("**SBOM missing** (CycloneDX + SPDX): unexpected generation status \`${safe_sbom_md}\`.")
      ;;
  esac

  if [ "$can_attest" != "true" ]; then
    tags+=("builder:attestation-skipped")
    messages+=("Attestation skipped (missing OIDC/attestation permissions). Add permissions: contents: read, packages: write, id-token: write, attestations: write.")
    details+=("**Attestation skipped** (build provenance missing): job lacks required permissions (\`id-token: write\` / \`attestations: write\`).")
    need_perms=true
  elif [ "$attest_outcome" = "failure" ]; then
    tags+=("builder:attestation-failed")
    messages+=("Attestation failed. Check the 'Attest' step logs and verify permissions: contents: read, packages: write, id-token: write, attestations: write.")
    details+=("**Attestation failed** (build provenance missing): check the \`Attest\` step logs and confirm the job grants the permissions below.")
    need_perms=true
  elif [ "$attest_outcome" != "success" ]; then
    tags+=("builder:attestation-failed")
    messages+=("Attestation did not succeed (outcome: ${safe_attest_ann}). Verify permissions: contents: read, packages: write, id-token: write, attestations: write.")
    details+=("**Attestation missing** (outcome: \`${safe_attest_md}\`): confirm the job grants the permissions below.")
    need_perms=true
  fi

  if [ "${#tags[@]}" -eq 0 ]; then
    return 0
  fi

  local level="warning"
  local alert="WARNING"
  if [ "$strict" = "true" ]; then
    level="error"
    alert="CAUTION"
  fi

  local i
  for i in "${!tags[@]}"; do
    printf '::%s title=%s::[%s] %s\n' "$level" "${tags[$i]}" "${tags[$i]}" "${messages[$i]}"
  done

  if [ -n "$summary_file" ]; then
    {
      echo "### SBOM and Attestation Status"
      echo ""
      echo "> [!${alert}]"
      for i in "${!details[@]}"; do
        echo "> - ${details[$i]}"
      done
      if [ "$strict" != "true" ]; then
        echo "> - This build passed because \`strict\` is set to \`false\`. Remove that override (or set \`strict: \"true\"\`) to fail on missing SBOMs or attestations."
      else
        echo "> - Preferred fix: resolve the issue above (for attestation, add the \`permissions:\` block below on both the build job and any reusable-workflow caller). As a temporary escape hatch only, set \`strict: \"false\"\` to keep this non-blocking."
      fi
      if [ "$need_perms" = "true" ]; then
        echo ""
        echo "Required workflow job \`permissions:\` for build provenance attestation:"
        echo ""
        echo '```yaml'
        echo 'permissions:'
        echo '  contents: read'
        echo '  packages: write'
        echo '  id-token: write'
        echo '  attestations: write'
        echo '```'
      fi
      echo ""
    } >> "$summary_file"
  fi

  if [ "$strict" = "true" ]; then
    return 1
  fi
  return 0
}
