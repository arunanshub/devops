# Policy layer (OPA/Rego)

Rules for work in `policy/`. `CLAUDE.md` here is a symlink to this file. The render and check commands are in the root `CLAUDE.md`.

Policies enforce manifest intent ("no CPU limits", "CSI runs at critical priority") on what Argo CD actually renders. conftest runs with `--strict --show-builtin-errors` everywhere: a runtime type error fails the run instead of silently passing.

## Add a rule

1. One `deny_<id>` per invariant in `policy/kubernetes/<domain>/<domain>.rego`, with a `# METADATA` block: title, and a description of *why* (the incident commit, if any).
2. Use `data.lib.k8s` helpers (`containers` covers init containers, CronJobs and explicit nulls).
3. In `<domain>_test.rego`: at least one passing and one failing input. A rule whose bad input doesn't fail is a typo'd rule that silently passes.
4. A deliberate exception is an exact entry in `policy/data/exceptions.yaml` with a `reason`; never widen a rule to fit one workload.

Run `just policy-lint` (Regal, fails on warnings, `.regal/config.yaml`) and `just policy-test` before committing.
