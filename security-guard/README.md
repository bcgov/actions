# security-guard

> **Experimental:** This action is outside the v1.0.0 stability promise. It is intended to become a supported offering, but may change or be removed without a major version bump until it graduates.

Fail-closed pre-deploy security guard for GitHub Actions. Verifies inputs, target environment configuration, deployment branch policies, required reviewers on `prod`, and namespace alignment before a deploy runs.

## Permissions

```yaml
permissions:
  actions: read
  contents: read
```

## Inputs

| Input | Description | Required | Default |
|---|---|---|---|
| `target` | Deployment target: `dev`, `test`, `prod`, or a positive integer PR number | Yes | |
| `environment` | GitHub Environment name (required for `test` and `prod`) | No | `""` |
| `tag` | Container/artifact tag validated against `^[A-Za-z0-9_.-]+$` | No | `""` |
| `oc_namespace` | OpenShift namespace; when set, must end with `-dev`, `-test`, or `-prod` matching `target` | No | `""` |
| `token` | GitHub token (`actions: read`, `contents: read`) | No | `${{ github.token }}` |

## Example (`bcgov/quickstart-openshift` `reusable-deploy.yml`)

```yaml
  guard:
    name: Security Guard
    environment: ${{ inputs.environment }}
    runs-on: ubuntu-26.04
    permissions:
      actions: read
      contents: read
    steps:
      - uses: bcgov/actions/security-guard@vX.Y.Z # Replace with latest release tag
        with:
          target: ${{ inputs.target }}
          environment: ${{ inputs.environment }}
          tag: ${{ inputs.tag }}
          oc_namespace: ${{ vars.OC_NAMESPACE }}
```
