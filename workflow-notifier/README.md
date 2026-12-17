# workflow-notifier

Find CODEOWNERS and triggering workflow/PR merge authors, plus any users and teams listed in `notify_users`, notifying them via GitHub Issues on workflow/job failure.

## Permissions

To run this action, the calling workflow job must have the following minimum permissions:

```yaml
permissions:
  contents: read       # Required to discover CODEOWNERS files in the repository
  issues: write        # Required to create issues, comment on an open match, and assign owners
  pull-requests: read  # Optional: required to resolve author from pull request metadata on merge commits
```

The action reads `CODEOWNERS` from the **job workspace** first. When none is there and CODEOWNERS is included (`always`, `fallback` when no author or merger was found, or `fallback` when an open failure issue is being reused), it reads the `@user` and `@org/team` names from the first matching path in search order (`.github/CODEOWNERS`, `CODEOWNERS`, `docs/CODEOWNERS`, `.github/codeowners`) at the run's commit through the contents API (needs `contents: read`; every rule, so `codeowners_match` only applies to a workspace file), so no prior `actions/checkout` is required. If that returns no names, the job fails with `No names returned from codeowners`, except on reuse in `fallback` mode, where it warns and still comments (owners just are not re-notified). With `fallback`, an author or merger found and no open issue to reuse, the lookup is skipped. `never` also skips the lookup.

## Inputs

| Input | Description | Default | Required |
|---|---|---|---|
| `token` | GitHub token | `${{ github.token }}` | No |
| `title` | Issue title. An open issue with this exact title gets a comment for each later run. A closed issue is not reused. | `"fix: failure in ${{ github.workflow }}"` | No |
| `body` | Issue body (pre-filled with workflow run URL if omitted) | | No |
| `notify_author` | Whether to notify the triggering author/merger on failure | `"true"` | No |
| `notify_codeowners` | When to notify repository CODEOWNERS on failure: `always`, `fallback` or `never`. By default (`fallback`), CODEOWNERS are alerted if no human author/operator was resolved (e.g. scheduled cron runs), and re-notified when an open failure issue is reused, whoever triggered the later run. `always` always includes CODEOWNERS; `never` never does. The job fails with `No names returned from codeowners` when CODEOWNERS is required (`always`, or `fallback` with no author or merger) but missing or has no `@user` or `@org/team` names. | `"fallback"` | No |
| `codeowners_match` | Which CODEOWNERS rules pick owners: `all`, `changed` or `workflow` (see [CODEOWNERS matching](#codeowners-matching)). | `"all"` | No |
| `notify_users` | Comma-separated GitHub users to assign: `user` or `@user`. Teams are accepted too (`org/team` or `@org/team`) and are @-mentioned, not assigned (see [Explicit users and teams](#explicit-users-and-teams)). | `""` | No |
| `dry_run` | If true, logs the issue create or comment without calling it | `"false"` | No |

Everyone `notify_author`, `notify_users` and `notify_codeowners` select is assigned on create and added as assignees when an open issue is reused (up to 10, in that order); CODEOWNERS users and teams are also @-mentioned in each reuse comment, so later failures notify owners regardless of who or what triggered the run (unless `notify_codeowners: never`); on reuse only the assignee slots left by the issue's existing assignees (10 total) are filled, and candidates skipped by that limit are reported in a warning; leave `notify_users` empty and set `notify_author: false` and `notify_codeowners: never` to assign nobody. The action has no outputs.

## Explicit users and teams

`notify_users` routes failures to a fixed set of people without CODEOWNERS. Despite the name, it accepts teams as well as users: `user`, `@user`, `org/team` or `@org/team`. Entries are trimmed, a leading `@` is optional and duplicates (any case) are dropped. An entry that isn't a GitHub login or `org/team` fails the step.

- **Users** are added to the assignees on create and on reuse, deduplicated with the author and CODEOWNERS users, within GitHub's 10-assignee limit.
- **Teams** cannot be assigned, so they are @-mentioned (`cc @org/team`) in the issue body and in every comment on a reused issue. GitHub only notifies a mentioned team that has access to the repository and team notifications enabled, and only when the identity posting the issue or comment can mention that team: with the default `GITHUB_TOKEN` a team handle can render as plain text and notify nobody, so pass a `token` (PAT or GitHub App token) whose identity can mention the team if a team-only setup creates issues but sends no notification.

`notify_users` needs no checkout or CODEOWNERS file. With `notify_codeowners: never`, CODEOWNERS is not fetched and no file is needed. The default `fallback` still requires CODEOWNERS when no author or merger was found (e.g. `schedule`), even with `notify_users` set.

```yaml
- name: Notify on Failure
  if: failure()
  uses: bcgov/actions/workflow-notifier@vX.Y.Z
  with:
    notify_codeowners: never
    notify_users: alice, @bob, @bcgov/my-team
```

## CODEOWNERS matching

The action reads the first CODEOWNERS file it finds, in GitHub's order: `.github/CODEOWNERS`, `CODEOWNERS`, `docs/CODEOWNERS`. `#` starts a comment anywhere on a line. Patterns follow GitHub's gitignore-style rules (`*`, `**`, `?`, trailing `/`, last match wins, a rule with no owners unsets ownership); `!` negation and `[ ]` ranges are not supported by GitHub CODEOWNERS and are matched literally.

| `codeowners_match` | Owners picked |
|---|---|
| `all` (default) | Every `@user` in the file, ignoring paths. |
| `changed` | For each file changed by the run's pull request (the event's PR, or the PR merged as `GITHUB_SHA` on push), the owners of the last matching rule, as GitHub does. With no PR (e.g. `schedule`, `workflow_dispatch`), falls back to `workflow`. Needs `pull-requests: read`. |
| `workflow` | Owners of the last rule matching the failing workflow file (e.g. `.github/workflows/merge.yml`). |

Team owners (`@org/team`) cannot be issue assignees, so they are @-mentioned in the issue body and in every comment on a reused issue; no team member or org is assigned in their place. The same posting-identity caveat as for `notify_users` teams applies: if team mentions render as plain text under the default `GITHUB_TOKEN`, pass a `token` whose identity can mention the team. A CODEOWNERS file with only teams is valid. Email owners are ignored. The log and job summary show the CODEOWNERS file, the mode, the users selected and any teams mentioned or email owners ignored.

```yaml
- name: Notify on Failure
  if: failure()
  uses: bcgov/actions/workflow-notifier@vX.Y.Z
  with:
    notify_codeowners: always
    codeowners_match: changed
```

## Usage

```yaml
- name: Notify on Failure
  if: failure()
  uses: bcgov/actions/workflow-notifier@vX.Y.Z
```

## Local Debugging

You can test and debug the bash script locally by setting the inputs as environment variables and executing the script:

```bash
export INPUT_TOKEN="your_personal_access_token"
export RUNNER_DEBUG="1"
export INPUT_TITLE="Local Test Failure"
export INPUT_BODY="Testing action script locally"
export INPUT_DRY_RUN="true"
export GITHUB_REPOSITORY="owner/repo"
export GITHUB_RUN_ID="0"

# Execute the shell script directly
./action.sh
```
