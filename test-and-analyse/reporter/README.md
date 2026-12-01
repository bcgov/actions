# test-and-analyse/reporter

Internal sub-action of [`test-and-analyse`](../README.md). It summarizes test and dependency-analysis results on the Actions Node 24 runtime. Do not call it directly: its inputs and behaviour can change with `test-and-analyse` without notice, and it is not a supported offering.

Use [`test-and-analyse`](../README.md) instead; it runs the reporter for you.

## Inputs

`test-and-analyse` sets all of these. They are listed here for maintainers.

| Input | Default | Meaning |
| --- | --- | --- |
| `working_directory` | required | App/package directory, relative to the workspace unless absolute |
| `unused_deps` | `warn` | Dependency analysis mode: `off`, `warn` or `error` |
| `knip_output` | `knip-output.json` | Knip JSON path, relative to `working_directory` |
| `language` | `node` | Primary language: `node`, `java` or `python` |
