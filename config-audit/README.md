# config-audit

> **Experimental:** This action is outside the v1.0.0 stability promise. It is intended to become a supported offering, but may change or be removed without a major version bump until it graduates.

Audits repository deploy and security settings (`test` and `prod` environment deployment branch policies, required reviewers, and repository secret scanning / push protection) and opens or updates a drift issue when gaps are found.

Detection only — never wire this into a merge or release gate.

## Permissions

```yaml
permissions:
  actions: read
  contents: read
  issues: write
```

## Inputs

| Input | Description | Required | Default |
|---|---|---|---|
| `repository` | Repository to audit (`<owner>/<repo>`) | No | `${{ github.repository }}` |
| `token` | GitHub token (`actions: read`, `contents: read`, `issues: write`) | No | `${{ github.token }}` |
| `environments` | Environments to audit (one per line) | No | `test`<br>`prod` |
| `require_reviewers_environments` | Environments requiring at least one reviewer (one per line) | No | `prod` |
| `check_secret_scanning` | Verify `secret_scanning` and `secret_scanning_push_protection` | No | `true` |
| `open_issue` | Open or update a drift issue when findings exist | No | `true` |
| `issue_title` | Title of the drift issue | No | `chore: configuration audit drift detected` |
| `dry_run` | Log findings and set outputs without creating/updating issues or failing | No | `false` |

## Outputs

| Output | Description |
|---|---|
| `passed` | `'true'` when no drift was detected, `'false'` otherwise |
| `findings_count` | Number of drift findings detected |
| `findings` | JSON array of drift finding strings |
| `issue_number` | Created or updated drift issue number (empty if none) |

## Example (`.github/workflows/config-audit.yml`)

```yaml
name: Config Audit

on:
  schedule:
    - cron: "17 12 * * 1"
  workflow_dispatch:

permissions: {}

jobs:
  audit:
    name: Audit Deploy Settings
    runs-on: ubuntu-26.04
    timeout-minutes: 5
    permissions:
      actions: read
      contents: read
      issues: write
    steps:
      - uses: bcgov/actions/config-audit@vX.Y.Z # Replace with latest release tag
        with:
          token: ${{ secrets.CONFIG_AUDIT_TOKEN || github.token }}
```
