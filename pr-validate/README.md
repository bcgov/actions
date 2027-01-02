# PR Validate

Validate Pull Request metadata and apply organizational guardrails to contributor pull requests.

## Features

- ✅ **Conventional Commits**: Enforces semantic pull request titles (e.g. `feat: ...`, `fix: ...`) per [conventionalcommits.org](https://www.conventionalcommits.org/) using `amannn/action-semantic-pull-request`. This is the standard and the expected configuration: leave `title` unset, or set it to `strict` (the default), which fails non-conforming titles. `warn` (annotate only) and `off` (skip) exist only as an escape hatch for repos mandated to use ticket-prefixed titles; they are not a recommended alternative.
- ✅ **Educational UX**: Provides explicit, custom GitHub annotations when title validation fails, instructing contributors exactly how to fix the issue without manually retrying CI.
- ✅ **PR description**: Optional `markdown` is appended to the PR description once (checkbox state is ignored when checking for it). Shorthand for [pr-description-add](../pr-description-add/), which also works outside `pull_request` events.
- ✅ **Fork notice**: Emits a warning on fork pull requests with a link to fork CI configuration guidance. Validation continues (conventional commits, etc.).
- ✅ **Workflow lint**: Runs [`jdx/arbitre`](https://github.com/jdx/arbitre) (version pinned in `lint-workflows.sh`), a maintained fork of `rhysd/actionlint`, with its `correctness` profile: actionlint's checks, shellcheck on `run:` steps included, plus newer correctness checks such as a local action used before checkout. It is stricter than actionlint 1.7.12, so a workflow that passed before can fail, for example on an input that a recent action major does not declare, or on a `$/` action that a sparse checkout left out. The extra security and policy rules of arbitre's `default` profile are off; script injection is still checked. It runs on Linux x86_64 against every `.yml` and `.yaml` file in `.github/workflows`, hidden files (such as `.reusable.yml`) included. Other runners fail the step. The linux/amd64 tarball is checked against a pinned SHA-256 before extraction. Checks the files out with `clean: false` when they are not already in the workspace. A failed download fails the step. Unknown `runs-on` labels are not checked (rule `unknown-runner-label`); a wrong label fails the job at runtime. Every other rule of the profile stays on. The bundled `arbitre.yaml` replaces any config file in the calling repository; to accept a single finding, end its line with `# arbitre ignore=<rule>`. For a multi-line script, put the comment on the `run: |` line; it then covers the whole script. When shellcheck is not installed on the runner, the log says so and only the shellcheck checks are skipped. The `lint` input controls severity: `strict` (default) fails on findings, `warn` annotates only, `off` skips. Adopters with pre-existing findings can start at `warn` and tighten later.
- ✅ **List input format**: Fails when a `bcgov/actions` or `bcgov/actions-openshift` caller passes a shared list input (`triggers`, `packages`, `package`, `tags`, `keep_digests`, and actions-openshift's `components`, `hosts`, `cleanup_name`, `remove_pvc`) in a format the actions do not read. See [List inputs](#list-inputs).

## Permissions

To run this action, the calling workflow job must have the following minimum permissions:

```yaml
permissions:
  contents: read
  pull-requests: read
```

If `markdown` is set, also grant `pull-requests: write`.

## Usage

```yaml
- name: Validate PR
  uses: bcgov/actions/pr-validate@vX.Y.Z # Replace with latest release tag
  # No inputs required — checks PR title and emits a fork notice when applicable.

- name: Validate PR (With Custom Inputs)
  uses: bcgov/actions/pr-validate@vX.Y.Z
  with:
    # Optional: Append markdown to the PR body (skips when empty)
    markdown: |
      ---
      Deployments will be available below.

    # Optional: Authentication token (defaults to github.token; override with PAT if needed)
    token: ${{ secrets.GITHUB_TOKEN }}
```

### Fork pull requests

Fork PRs receive a workflow warning and continue validation. They use read-only tokens on the base repo; `markdown` is skipped on forks with a notice.

## List inputs

`triggers` is the main reason for this check. A `triggers` list the actions cannot read does not always fail loudly: when a PR only changes `.github/workflows`, the build is skipped and pr-close or path filters can miss without anyone noticing. `packages`, `tags` and `keep_digests` use the same parser (`shared/inputs.js` `parseList`), so they are checked the same way. actions-openshift's `components`, `hosts`, `cleanup_name` and `remove_pvc` are read with `shared/inputs.sh` `input_list`, which applies the same rules.

Allowed:

```yaml
with:
  triggers: |        # one item per line
    backend/
    'my path/'
    src/{a,b}/**     # commas inside {} globs are fine
  packages: backend  # a single value
  tags: ${{ inputs.tags }}  # expressions are not checked
```

Fails:

```yaml
with:
  triggers: backend/, frontend/         # comma-separated
  packages: api frontend                # space-separated
  tags: ('latest' 'prod')               # bash array
  keep_digests: '["sha256:a", "sha256:b"]'  # JSON / bracket list
```

Limits: the check reads workflow files line by line, not as full YAML. It covers each `with:` block whose `uses:` (before or after it, in the same step or job) points at `bcgov/actions` or `bcgov/actions-openshift`. Lines or values containing `${{ }}` are skipped, and YAML anchors, flow mappings (`with: {...}`) and multi-line plain scalars are not checked.
