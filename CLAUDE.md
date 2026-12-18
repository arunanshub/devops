# CLAUDE.md

Guidance for Claude Code (and other agents via the `AGENTS.md` symlink) in this repository.

## What this repository is

A self-managed k3s cluster on Hetzner Cloud. OpenTofu declares the servers, ArgoCD reconciles Kubernetes state, Ansible manages node files, and Go holds the operator tools.

| Path | Content |
|------|---------|
| `infra/` | OpenTofu: servers, network, firewall, API load balancer, Cloudflare tunnel/tokens/cache rules, R2 buckets. Writes `infra/kubeconfig.yaml`. |
| `nodes/` | Declarative k3s node files. Ansible copies this tree to `/etc/rancher/k3s/`. |
| `ansible/` | Playbooks, the `baseline` role, and a dynamic inventory that reads OpenTofu state through SOPS. |
| `cmd/opsctl`, `internal/` | Go operator toolkit (verification commands). |
| `kubernetes/bootstrap/` | helmfile + SOPS secrets, run **once** on a new cluster. |
| `kubernetes/base/` | ArgoCD `Application`s in 4 groups: `infra/`, `platform/`, `monitoring/`, `apps/`. |
| `kubernetes/components/` | Kustomize components; each adds an Application or raw resources to the overlay. |
| `kubernetes/overlays/prod/` | The production overlay ArgoCD reads. |
| `docs/adr/` | Committed designs and decisions. |
| `docs/runbooks/` | Operator procedures and pitfalls. |
| `docs/incidents/` | Dated postmortems. |
| `docs/research/` | Audits, scans, investigations. |
| `docs/plans/` | Local plans, git-ignored. Never commit a plan. |

The git remote (`git@github.com:arunanshub/devops.git`) is also the URL ArgoCD reads. Multi-source apps reference values as `$values/kubernetes/base/<group>/<app>/values.yaml`.

## Commands

Run `mise install` once; `mise.toml` declares every CLI and `mise.lock` pins versions. mise sets `KUBECONFIG` inside the repo only — from another directory (e.g. a scratchpad), pass `--kubeconfig infra/kubeconfig.yaml` or kubectl hits whatever context is current. `kubeseal` 0.36.0 must match the in-cluster sealed-secrets controller.

`justfile` recipes are the operator entrypoint (`just --list`; groups: infra, k8s, secrets, ansible, ops, verify, check, policy, render). Run them inside the repo so mise provides the tools and `[env]` (`KUBECONFIG`, `K8S_API_ENDPOINT`). Keep a recipe to a few short lines; logic that needs more belongs in the tool that owns it (helmfile, playbooks, kustomize, a `.jq` file) or, as a last resort, in opsctl.

### Go toolkit

```bash
just build                    # build bin/opsctl
just opsctl --help            # all subcommands
go test -race -count=1 ./...  # all tests
go test -race -run TestName ./internal/mtu/
./custom-gcl run ./...        # lint
./custom-gcl fmt --diff       # format check
```

The linter is a **custom** golangci-lint build with the nilaway plugin (`.custom-gcl.yaml`). Build it with `go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.15.0` then `golangci-lint custom`. Stock golangci-lint gives different results.

Go tests in `internal/` test opsctl behaviour with fixtures. They never read `kubernetes/` YAML; manifest invariants belong in `policy/` (see Policy layer).

### Go tests

Tests show how a unit works and how it fails. Write each one to be read.

- Every test guards a behaviour a regression could break, or a bug that already happened. Test through the entry point a caller uses and assert outcomes (the findings, the error), not the calls made inside. A test that restates the implementation proves nothing.
- No smoke tests ("it runs") and no tests only for coverage. One test per behaviour: extend an existing test before adding one.
- A new test must fail when you remove the code it guards. Check that once before you commit.
- The name states the behaviour as a sentence (`TestVerifyKubeletConfigMapsRenamedFlags`). The input, action and expected outcome are visible without opening another file. A short comment says why the behaviour matters.
- Use `testify` (`require` for preconditions, `assert` for checks). Fake a dependency at its port (a small interface fake, `httptest`), not with a mock that returns fixed values.
- Use a fuzz test (`func FuzzX`) for code that parses untrusted bytes, and a property test where one example would miss the breaking input. Assert the property, not a copy of the code. Commit a found failure as a named example test.
- Run `go test -shuffle=on` to surface order dependence. Reproduce a failure on `master` before you call it pre-existing.

**Mutation testing.** Before you report Go work as done, run gremlins on each changed package: `just test-mutation ./internal/<pkg>` (diffs against `origin/master`; it sees only committed changes, so commit first or run `gremlins unleash ./internal/<pkg>` and read the changed lines). `.gremlins.yaml` also enables `invert-logical` and `invert-loopctrl`. A change is well tested when:

1. No `NOT COVERED` mutant sits on a changed line.
2. A test kills each `LIVED` mutant on a changed line, or the commit names it and says why none can (equivalent mutant, or it needs a drill, not a unit test).
3. A test asserts each value the change produces. Gremlins swaps operators but never drops an assignment.
4. Efficacy is a signal, not a target: do not add a test that only asserts the mutated operator.

### Verification (all exit non-zero on failure)

```bash
just verify-mtu          # VXLAN+WireGuard MTU chain
just verify-adoption     # helmfile release == adopting ArgoCD Application (also in CI)
just verify-node-config  # nodes/ keys against the pinned k3s and kubelet schemas (also in CI)
```

### Ansible

```bash
just ansible-setup                 # once: uv sync + galaxy collections
just ansible-inventory             # print the inventory graph
just ansible-check <playbook>      # --check --diff
just ansible-converge <playbook>   # rolling apply (serial: 1 in the play), stops on first failure
```

Runner evidence goes to `.artifacts/ansible/`.

### Manifest validation and repo policy

```bash
just check-manifests          # prod overlay → kubeconform (k8s + CRD schemas)
just check-no-shell           # no shell scripts except infra/scripts/init.sh.tpl
just check-justfile           # justfile is just --fmt clean
just check-actions            # zizmor --persona=auditor on .github (strictest)
just check-no-manifest-tests  # no _test.go reads kubernetes/ (no value pins)
```

lefthook and CI call these same recipes; the commands live only in `justfile`.

### Policy layer (rendered manifests)

Manifest intent ("no CPU limits", "CSI runs at critical priority") is enforced by OPA/Rego policies in `policy/`, run with conftest on what Argo CD actually renders:

```bash
just policy-lint              # Regal; fails on warnings (.regal/config.yaml)
just policy-test              # conftest verify (unit tests next to each policy)
just render-checkout          # master + current branch → .render/{base,target}-branch
just render-secrets           # repo credentials from SOPS → .render/secrets
just render-diff              # both through Argo CD in k3d → .render/out (~4 min, Docker; branch must be pushed)
just check-policy             # conftest on .render/out/target
just render-crds              # refresh the CRD snapshot render-diff preinstalls (after adding a CRD-bearing chart)
```

CI renders every same-repo PR (`render` job; repo credentials from the `ARGOCD_REPO_SSH_KEY` deploy-key secret), posts the diff as a PR comment, and fails on any policy denial. lefthook runs only lint and unit tests.

The justfile puts mise's real tool binaries ahead of its shims: a shim re-applies mise `[env]` and would override render-diff's `KUBECONFIG` with prod's.

Add a rule:

1. One `deny_<id>` per invariant in `policy/kubernetes/<domain>/<domain>.rego`, with a `# METADATA` block: title, and a description of *why* (the incident commit, if any).
2. Use `data.lib.k8s` helpers (`containers` covers init containers, CronJobs and explicit nulls).
3. In `<domain>_test.rego`: at least one passing and one failing input. A rule whose bad input doesn't fail is a typo'd rule that silently passes.
4. A deliberate exception is an exact entry in `policy/data/exceptions.yaml` with a `reason`; never widen a rule to fit one workload.

`--strict --show-builtin-errors` are on everywhere: a runtime type error fails the run instead of silently passing.

### Pre-commit and commits

`lefthook.yml` runs: `custom-gcl fmt`/`run`, `go mod tidy`, `tofu fmt`/`validate`, `gitleaks`, `zizmor`, `shellcheck`, `yamlfmt`, `ansible-lint`, `opsctl verify-node-config`, `check-manifests`, `policy-lint`/`policy-test`, and the `check-no-*`/`check-justfile` checks.

Commits are SSH-signed with a passphrase-protected key. If signing fails, tell the user (they can load the key into the agent). Never use `--no-gpg-sign`.

## Bootstrap order (clean cluster)

`docs/runbooks/bootstrap-pitfalls.md` covers each failure.

1. `just infra-apply` — OpenTofu creates servers and the API LB; cloud-init runs `infra/scripts/init.sh.tpl` and writes `infra/kubeconfig.yaml`.
2. `just k8s-bootstrap` — one `helmfile apply`; `needs:` orders it: Gateway API CRDs → hcloud Secret → hccm → Cilium → ArgoCD → `argocd-bootstrap` (repo SSH Secret, sealed-secrets key, root Application). It refuses once `application/root` exists; ArgoCD owns the cluster from there.

The `hcloud-secret` and `argocd-bootstrap` releases render SOPS files through vals `ref+sops://` into the local `raw` chart. They are never adopted by ArgoCD, so the adoption invariant is untouched.

## Key patterns

### helmfile → ArgoCD adoption

helmfile installs Cilium, hccm, and ArgoCD; ArgoCD then adopts them. Adoption must be a no-op diff under `ServerSideApply=true`:

- `helm.releaseName` in the Application must equal the helmfile release `name`. It drives the `app.kubernetes.io/instance` selector label, and selectors are immutable — a mismatch permanently fails on `Deployment.spec.selector`.
- The bootstrap values file and the ArgoCD values file must render identical manifests. The bootstrap file may be `.yaml.gotmpl` (reads `K8S_API_ENDPOINT` from env); the ArgoCD file holds the literal. **Edit both together** (e.g. both Cilium values files).

`just verify-adoption` checks this; CI runs it on every push.

### SOPS file names

`.sops.yaml` encrypts paths matching `(\w+\.)?(secrets|sops)\.ya?ml$`, so name secrets `*.sops.yaml` / `*.secrets.yaml` (sops then refuses to save plaintext there). Before encrypting a Secret from `kubectl get -o yaml`, strip `creationTimestamp`, `resourceVersion` (apply conflict), `uid`, and `ownerReferences` (points at a UID a new cluster lacks → GC deletes the Secret).

### Pod Security Admission

The API server applies a cluster-wide default (`nodes/control-plane/etc/rancher/k3s/psa.yaml`): unlabeled namespaces get `enforce: baseline`, `audit`/`warn: restricted`; only `kube-system` is exempt. Leaf namespaces raise to `enforce: restricted` through their Application's `managedNamespaceMetadata`.

**Trap:** a pod that needs host access (privileged, hostPath, hostNetwork/PID, hostPort) in an unlabeled namespace is refused **silently** — the Deployment/Job is created, ArgoCD shows Synced, but no pod starts; the only trace is a `FailedCreate ... violates PodSecurity` event on the ReplicaSet/Job. Give any node-level tool or one-off debug Job (e.g. kube-bench) a namespace labeled `pod-security.kubernetes.io/enforce: privileged` (`monitoring` and `system-upgrade` already are). Check a new namespace with `kubectl label --dry-run=server --overwrite ns <ns> pod-security.kubernetes.io/enforce=<level>`.

### ArgoCD sync waves

`-2` AppProject · `-1` ArgoCD self-management · `1` Cilium · `2` hccm (and anything needing Cilium CRDs) · `0` everything else.

### Add a new app

Pick the group: `infra/` (foundations), `platform/` (shared services), `monitoring/`, `apps/` (workloads), or a `components/` add-on.

1. Create `kubernetes/base/<group>/<app>/application.yaml` and `values.yaml`.
2. Add the path to `kubernetes/base/<group>/kustomization.yaml`.
3. Add the chart `repoURL` to `sourceRepos` in the group's `appproject.yaml`, and the namespace to `destinations` if missing.
4. Commit; ArgoCD reads it through `kubernetes/overlays/prod`.

A component is `kubernetes/components/<name>/kustomization.yaml`, listed under `components:` in the prod overlay. One directory holds one workload — put two resources of the same kind in separate directories.

## Node configuration

`nodes/all/` goes to every node, `nodes/control-plane/` to control planes. `ansible/playbooks/k3s-config.yml` is the **only** transport for this tree:

- It is a one-shot. Never import it into `site.yml` — a config change restarts k3s, which must stay an explicit operator action.
- `serial: 1` keeps etcd at 2/3 quorum; `max_fail_percentage: 0` stops the play and the `rescue` block restores the previous config.
- File removal is not automatic: delete from `nodes/`, add an explicit `state: absent` task for one release, then remove the task.
- The Node Ready gate can false-pass during the ~40 s node-monitor grace period. The `verify-kubelet-config` probe of the live kubelet is the load-bearing gate.
- Pass declared values to shell verifications through environment variables, never by interpolation.

Run `just ansible-check k3s-config` first, then `just ansible-converge k3s-config`.

## Network architecture

- The Hetzner Cloud Network is IPv4 only. Servers also have public IPv6 on `eth0`.
- k3s runs with `flannel-backend: none`, `disable-kube-proxy: true`, `disable-cloud-controller: true`. Cilium is the CNI and the kube-proxy replacement (socket LB, BPF host routing, BPF masquerade).
- **VXLAN tunnel mode is required**: the Hetzner network cannot carry the pod CIDRs of multiple ClusterMesh clusters. hccm still provides LoadBalancer services and node labels, but no pod routes.
- WireGuard encrypts pod-to-pod traffic between nodes (`persistentKeepalive: 25s`); the traffic flows over `enp7s0`. `nodeEncryption: true` is a **no-op** (all 3 nodes carry the default opt-out label `node-role.kubernetes.io/control-plane`). Never force it on — it causes a key-rotation deadlock, and Cilium v1.22 removes the option.
- **Pods use netkit (Layer 3)**, `bpf.datapathMode: netkit`. A node cannot switch between veth and netkit in place: changing the mode needs a drain and a reboot of each node.
- **MTU is critical.** `enp7s0` 1450 → `cilium_wg0` 1355 (−95 WireGuard) → overlay route clamp 1305 (−50 VXLAN). Pod `eth0` stays 1450. PMTUD runs in `always` mode so oversized UDP/ICMP gets ICMP feedback instead of a silent drop. Run `just verify-mtu` after any Cilium change; see `docs/incidents/cilium-mtu-overlay-networking.md`.
- The Hetzner virtio NICs have 1 queue and no UDP-tunnel offload, so VXLAN+WireGuard costs real kernel CPU under load. BIG TCP is not possible (needs no tunnel and no encryption), and RPS does not help (2 WireGuard flows per node).
- Cilium agents reach the API server at `K8S_API_ENDPOINT` (default `10.0.0.100`, the private Hetzner LB in front of all control planes).
- Admin access uses the bootstrap control plane's public IPv6; `infra/firewall.tf` gates public `6443` on `var.home_ip`. The API LB's public IPv4 is in the k3s TLS SANs for a future public-LB admin path, not the current kubeconfig endpoint.

## Doc-backed changes only (hard rule)

Never apply an infra config change from memory or assumption. Verify the exact flag, field, value, or behavior against current upstream docs for the running version (Context7, exa, `--help`, `kubectl explain`, the live CRD) **before** shipping. This is mandatory for k3s, the kubelet, Cilium, chart values, and ArgoCD. No doc URL or live output → don't act.

Two traps:

- A `kubelet-arg` is valid only if the kubelet exposes it as a **CLI flag**. Many KubeletConfiguration fields (e.g. `maxParallelImagePulls`) are not, and k3s then crash-loops with `unknown flag`. `--check`, `ansible-lint`, and `helm template` cannot catch it; only the restart does.
- To delete a chart's **default** values key, set it to `null` — omitting it lets the default merge back. ArgoCD "Synced" does not prove a values change took effect; check the live object.

## Things not to do

- Re-run `helmfile apply` after the root Application exists (helmfile and ArgoCD fight over resources); `just k8s-bootstrap` refuses for this reason.
- Commit `kubeconfig.yaml` or anything in `docs/plans/`.
- Change `helm.releaseName` on a live Application (immutable selector; the Deployment must be deleted and recreated).
- Echo a passphrase before piping it to `kubeseal` — pipe it directly.
- Change the kustomize source path in `kubernetes/root-application.yaml` in the same commit that moves the directories. ArgoCD reads the source from the in-cluster object; if the old `kustomization.yaml` is gone it falls back to plain-directory mode, applies every YAML it finds, and with `prune: true` can delete every app and the root. Run `just k8s-root-apply` **first**, then push the commit that removes the old entry point (`docs/runbooks/kustomize-overlay-restructure.md`).
- Run the Ansible inventory during a `tofu apply` (no per-node guard for an empty IPv6 → `ansible_host: ""`).
- Re-enable ArgoCD auto-sync before a deleted PVC fully disappears (the volume can rebind to the old claim).

## Files worth reading once

- `docs/runbooks/bootstrap-pitfalls.md` — bootstrap failures with diagnosis and fix
- `docs/incidents/cilium-mtu-overlay-networking.md` — the VXLAN + WireGuard MTU postmortem
- `docs/runbooks/runbook.md`, `docs/runbooks/backup-restore.md` — operator procedures
- `docs/runbooks/k3s-checklist.md` — node and k3s checks
- `ansible/playbooks/k3s-config.yml` — the node config transport and its safety gates
- `kubernetes/bootstrap/helmfile.yaml` — bootstrap order and the `needs:` graph
- `infra/scripts/init.sh.tpl` — the k3s install script
- `mise.toml` — every tool pin and operator task
