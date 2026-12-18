# Security audit: kubescape + kube-bench (2026-12-18)

Live scan of the prod cluster (3× CX33 control planes, k3s v1.37.4+k3s1).
Goal: find low-hanging hardening wins, separated from scanner noise and from
decisions this repo already made.

## How it ran

| Tool | Version | Scope |
|------|---------|-------|
| kubescape | v4.0.21 (ephemeral via `mise exec`) | live cluster, frameworks NSA, MITRE, cis-v1.10.0 |
| kube-bench | v0.17.0, benchmark `k3s-cis-1.11` | one Job per node (`nodeName`, `hostPID`, read-only hostPath mounts) in a throwaway privileged namespace `kube-bench-audit`, deleted afterwards (confirmed gone) |
| ansible ad-hoc (read-only) | — | real component flags from the k3s journal, `k3s secrets-encrypt status`, kernel sysctls |
| `kubectl label --dry-run=server` | — | Pod Security Admission impact per namespace |

Raw scores: kubescape NSA 62.7 %, MITRE 58.5 %, CIS v1.10 48.1 % (overall 52).
kube-bench raw: 41 pass / 23 fail / 54 warn / 14 info.
**Neither raw number is meaningful on its own**; see below.

## kube-bench: most FAILs are tool artifacts

The k3s profile reads component flags with `journalctl -u k3s`. The
`aquasec/kube-bench` image has no `journalctl`, so every flag check in
1.2.x/1.3.x/1.4.x saw an empty string and failed. The live flags (cp-1 journal,
`Running kube-apiserver …`) show k3s already sets them:

| Checks | Live value | Verdict |
|--------|-----------|---------|
| 1.2.1 anonymous-auth | `--anonymous-auth=false` | false positive |
| 1.2.4/5 kubelet client cert / CA | set | false positive |
| 1.2.6–8 authorization-mode | `Node,RBAC` | false positive |
| 1.2.10/14 admission plugins | `NodeRestriction` | false positive |
| 1.2.15, 1.3.2, 1.4.1 profiling | `false` on apiserver, KCM, scheduler | false positive |
| 1.2.22/24/25/26 SA key, TLS cert, client CA, etcd CA | set | false positive |
| 1.2.29 strong ciphers | `--tls-cipher-suites=` ECDHE-GCM/ChaCha only | false positive |
| 1.3.3 use-service-account-credentials | `true` | false positive |
| 1.3.4/5 SA private key, root CA | set | false positive |
| 1.4.2 scheduler bind-address | `127.0.0.1` | false positive |
| 1.1.9/10 CNI file perms | `/etc/cni/net.d/05-cilium.conflist` is `600 root:root` (scanner looked at the k3s flannel path) | false positive |
| **1.2.16–19 audit log** | no `audit-log-*` flags | **real** |
| **1.2.27/28 encryption at rest** | `k3s secrets-encrypt status` → `Disabled, no configuration file found` on **all 3** servers | **real** |
| **1.2.30 service-account-extend-token-expiration** | flag absent → upstream default `true` | **real (minor)** |
| 1.2.9 EventRateLimit | not enabled | real (minor) |
| **4.2.13 pod PIDs limit** | no `pod-max-pids` | **real** |
| **4.2.14 seccomp-default** | not set | **real** |
| protect-kernel-defaults | not set | real (k3s guide recommends) |
| 3.2.x audit policy | none | real (same item as 1.2.16) |
| 5.x | Manual checks; the Job's SA had no RBAC so most errored with Forbidden | covered by kubescape instead |

Flags were read from cp-1; the apiserver arg sets on cp-2/cp-3 hash differently
(per-node `advertise-address`/`node-ip` values expected), and encryption status
was checked on all three. Kubelet section (4.x) otherwise passes, including
`--read-only-port=0`.

## kubescape: what's by design (not fixes)

| Control | Why it fails | Status |
|---------|--------------|--------|
| C-0270 CPU limits (45) | Deliberate: no CPU limits, enforced by `policy/` | by design |
| C-0271 memory limits on velero, cilium, local-path, metrics-server | velero is deliberately limitless (backup job must not be capped); k3s/cilium agent are listed in `policy/data/exceptions.yaml` | by design |
| C-0057/0045/0046/0048/0038/0041/0044 privileged, hostPath, hostNetwork, hostPID, caps | cilium, hcloud-csi-node, kured, node-exporter, cilium-operator, hccm, system-upgrade-controller — inherently node-level | accepted |
| C-0030, C-0206, C-0054 network policies | CNPs are egress-only by design and exist only in cloudflared, traefik, monitoring; kubescape also ignores CiliumNetworkPolicy | known gap, not low-hanging |
| C-0013 runAsNonRoot on vmsingle, velero | vmsingle strict security deferred (root-owned PVC, operator #749); velero image has non-numeric USER | known |
| C-0185/0187/0035/0002 cluster-admin, wildcards | only `system:masters` + `velero-server`; argocd-application-controller needs `*` | known; velero scoping was considered in 2026-06-17 audit |
| C-0012 credentials in config | argocd-cm, cilium-config, keda-operator, 2 Grafana dashboard ConfigMaps — key-name matches (`token` audiences, `exec.enabled`, etc.); no secret values | false positive |
| C-0015/0186/0007/0031/0053 "can list/delete secrets/events" | controller RBAC from upstream charts | noise |
| C-0212 default namespace | only the auto-created SA, kube-root-ca, kubernetes EndpointSlice | false positive |

## Low-hanging fruit (ranked)

### Tier 1 — manifest-only, ArgoCD sync, no node restart

1. **Pod Security Admission labels on namespaces that have none.**
   Server-side dry-run with today's pods:

   | Namespace | `restricted` violations | `baseline` violations |
   |-----------|------------------------|----------------------|
   | argocd, cert-manager, headlamp, keda, traefik, vpa, default | 0 | 0 |
   | descheduler | 1 pod: `seccompProfile` only | 0 |
   | velero | velero server (no priv-esc false, caps, runAsNonRoot, seccomp) | 0 |
   | kube-system | 10 | 6 (cilium, hccm, csi-node, kured…) |

   Currently enforced: arunanshu-dev, cloudflared (`restricted`), monitoring,
   system-upgrade (`privileged`). Everything else is unlabeled = privileged.

   Rollout:
   - Step 1: add `warn` + `audit` = `restricted` on every unlabeled namespace
     except kube-system (and `baseline` warn on kube-system). Zero risk; it only
     surfaces violations on future pods (hooks, CronJobs, upgrades).
   - Step 2: `enforce: restricted` on leaf namespaces (cert-manager, headlamp,
     keda, traefik, vpa, default), `enforce: baseline` on velero. Check hook
     Jobs first: cert-manager's `startupapicheck` and any chart upgrade Jobs
     only run at sync time, so the dry-run did not see them. The velero
     restore-drill CronJob template is already restricted-compliant.
   - Step 3: argocd last. A blocked argocd pod removes the GitOps recovery path.
   - How labels land: the repo already uses explicit `Namespace` manifests for
     arunanshu-dev, cloudflared, monitoring; follow that. ArgoCD's
     `managedNamespaceMetadata` also works but needs `CreateNamespace=true`, and a
     `Namespace` manifest in the same app overrides it (ArgoCD sync-options docs).

2. **descheduler: add `seccompProfile: RuntimeDefault`.** It is the only thing
   keeping the namespace off `restricted` (also clears C-0210/C-0055 for it).

3. **`automountServiceAccountToken: false` where the pod never talks to the API.**
   52 running pods automount. Most are controllers that need it; candidates that
   likely don't: hubble-ui (nginx frontend), grafana (unless sidecar used),
   tempo, vmalertmanager. Verify per workload before flipping — the
   default-SA patch from the k3s guide (5.1.5) is the zero-risk part.

4. **readOnlyRootFilesystem on hubble-ui, cilium-operator, grafana, tempo**
   (C-0017). Each needs an emptyDir for its writable paths; check the chart
   values. Not urgent; do opportunistically on next bump.

### Tier 2 — cheap but restarts k3s (`k3s-config` playbook, serial)

5. **Remove `local-path-provisioner`.** No PV uses `local-path` (all 3 PVs are
   `hcloud-volumes-encrypted`), yet it is the cluster's **default**
   StorageClass and shows up in 6 failed controls (privesc, root, seccomp, no
   limits). A PVC without `storageClassName` today lands on node-local,
   unreplicated, unencrypted disk. Steps: make `hcloud-volumes-encrypted` the
   default StorageClass (hcloud-csi values, line 87 comment), then
   `disable+: [local-storage]` drop-in like `disable-gateway-api-crd.yaml`, and
   drop its VPA. Already flagged as a cleanup candidate in the 2026-08-05 audit.

6. **Kubelet `seccomp-default` + `pod-max-pids`** (4.2.13/14). Verify both are
   real kubelet **CLI** flags on v1.37 before adding as `kubelet-arg+`
   (the `max-parallel-image-pulls` trap). `seccomp-default` changes every
   unconfined pod to RuntimeDefault — check privileged DaemonSets still start
   on the canary node.

7. **`service-account-extend-token-expiration=false`** (1.2.30). One
   `kube-apiserver-arg+`; in the k3s v1.29+ hardening block.

### Tier 3 — worth doing, not low-hanging

8. **Secrets encryption at rest** (disabled on all 3). Supported on an existing
   HA embedded-etcd cluster: `k3s secrets-encrypt enable` on S1 → restart all
   servers with `secrets-encryption: true` → status `start`, "All hashes match"
   → `k3s secrets-encrypt rotate-keys` → restart again → `reencrypt_finished`.
   docs.k3s.io/cli/secrets-encrypt gates the new flow on March-2026 releases;
   confirm v1.37 release notes. Back up etcd first; the key lives in
   `/var/lib/rancher/k3s/server/cred/encryption-config.json`, so etcd snapshots
   in R2 become useless without it — add it to the backup story.
9. **API audit logging** (open SEC-HIGH since 2026-06-17). k3s guide: policy at
   `/var/lib/rancher/k3s/server/audit.yaml` (`level: Metadata`), dir
   `logs/` mode 700, `audit-log-path`, `maxage=30`, `maxbackup=10`,
   `maxsize=100`. Needs a disk-budget check and a shipping decision.
10. **`protect-kernel-defaults: true`.** The four sysctls
    (`vm.panic_on_oom=0`, `vm.overcommit_memory=1`, `kernel.panic=10`,
    `kernel.panic_on_oops=1`) already read correct on all nodes, but that is
    the kubelet setting them at runtime. They must be persisted in
    `/etc/sysctl.d/90-kubelet.conf` (ansible baseline role) **before** the flag,
    or the kubelet exits on next reboot.
11. **Cluster-wide PSA default** via `admission-control-config-file`
    (`psa.yaml`, exempt kube-system). Only after Tier 1 labels prove clean;
    per-namespace labels already give most of the value.
12. **ArgoCD built-in admin** still `admin.enabled: true` (deferred since
    2026-05-30 audit; behind CF Access). `argocd-initial-admin-secret` is
    already deleted. Needs OIDC first.

## Recommended next step

Tier 1 items 1–2 in one PR (namespace manifests with warn/audit for all,
enforce for the zero-violation leaf namespaces, descheduler seccomp). The CI
`render` job + conftest will show the rendered Namespace diffs.

## Outcome (2026-12-19)

Applied (#433, #441): Tier 1 items 1–2, item 5 (local-path removed,
`hcloud-volumes-encrypted` default), 6, 7, 10, 11. Verified live: a privileged
pod in `default` is refused (`baseline`), both apiserver flags on all 3
servers, configz `podPidsLimit: 4096` / `protectKernelDefaults: true`.
Seccomp: configz cannot show `--seccomp-default` (KubeletFlags field), so the
first rollout false-failed and rolled back cp-1; fixed in #441. The 6 affected
workloads (coredns, metrics-server, hcloud-csi controller/node sidecars,
vmsingle, velero) were restarted on purpose: all processes report
`Seccomp: 2`, no EPERM/syscall errors, no restarts.

Not done: secrets encryption, audit logging, ArgoCD admin (deferred by owner);
items 3–4 (automount, readOnlyRootFilesystem) need per-workload review.
