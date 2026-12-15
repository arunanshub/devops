# Operator entrypoint: `just --list`. Tools and KUBECONFIG come from mise.toml.
# Keep recipes to a few short lines; logic that needs more lives in the tool
# that owns it (helmfile, kustomize, a playbook, a .jq file) or in opsctl.

set shell := ["bash", "-euo", "pipefail", "-c"]
# Backtick variables evaluate only when a recipe uses them.
set lazy

# Real tool binaries ahead of mise shims: a shim re-applies mise [env], which
# overrides an explicit KUBECONFIG with prod's. render-diff must never reach prod.
export PATH := `mise bin-paths | paste -sd:` + ":" + env("PATH")

cert := "kubernetes/sealed-secrets-cert.pem"
zone_id := `awk -F'"' '/cloudflare_zone_id/{print $2}' infra/terraform.tfvars`

default:
    @just --list

# ── infra ──────────────────────────────────────────────────────────────────

[group('infra')]
[working-directory('infra')]
infra-plan:
    sops exec-env secrets.yaml "tofu plan"

[group('infra')]
[working-directory('infra')]
infra-apply:
    sops exec-env secrets.yaml "tofu apply"

[confirm("Destroy every server, network and load balancer?")]
[group('infra')]
[working-directory('infra')]
infra-destroy:
    sops exec-env secrets.yaml "tofu destroy"

# ── kubernetes ─────────────────────────────────────────────────────────────

# One-shot clean-cluster bootstrap; refuses once Argo CD owns the cluster
[group('k8s')]
[working-directory('kubernetes/bootstrap')]
k8s-bootstrap:
    kubectl get --raw=/readyz >/dev/null
    # Refuse once application/root exists: Argo CD owns the cluster from then on.
    ! kubectl -n argocd get application root >/dev/null 2>&1
    helmfile deps
    sops exec-env secrets/helmfile.secrets.yaml "helmfile apply"

# Re-apply the root Application after changing its spec
[group('k8s')]
k8s-root-apply:
    kubectl apply -f kubernetes/root-application.yaml

[group('ui')]
ui-argocd:
    kubectl port-forward -n argocd svc/argocd-server 8080:443

[group('ui')]
ui-grafana:
    kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80

[group('ui')]
ui-hubble:
    kubectl port-forward -n kube-system svc/hubble-ui 12000:80

# ── secrets (offline sealing against the backed-up key only) ───────────────

# Seal x.sops.yaml into x.sealedsecret.yaml next to it
[group('secrets')]
seal file:
    sops -d {{ file }} | just _seal {{ trim_end_match(file, ".sops.yaml") }}.sealedsecret.yaml

# Seal the Cloudflare Tunnel token from tofu state
[group('secrets')]
seal-tunnel-token:
    just _tofu-output tunnel_token \
      | kubectl create secret generic cloudflared-tunnel-token -n cloudflared \
          --from-file=token=/dev/stdin --dry-run=client -o yaml \
      | just _seal kubernetes/components/cloudflared/resources/tunnel-token.sealedsecret.yaml

# Seal the Argo CD GitHub webhook HMAC secret from tofu state (label: Argo CD's $ref lookup)
[group('secrets')]
seal-argocd-webhook:
    just _tofu-output argocd_webhook_secret \
      | kubectl create secret generic argocd-webhook-github -n argocd \
          --from-file=secret=/dev/stdin --dry-run=client -o yaml \
      | kubectl label --local -f - app.kubernetes.io/part-of=argocd -o yaml \
      | just _seal kubernetes/components/argocd-webhook/resources/github-secret.sealedsecret.yaml

# Create the GitHub push webhook once (gh needs Webhooks: write); prints the hook id
[group('secrets')]
github-argocd-webhook:
    just _tofu-output argocd_webhook_secret \
      | jq -Rn --arg url "$(just _tofu-output argocd_webhook_url)" -f infra/github-webhook.jq \
      | gh api --method POST repos/arunanshub/devops/hooks --input - --jq .id

# Seal an app's Cloudflare cache-purge token (app: arunanshu-dev | libby-hbd-2026)
[group('secrets')]
seal-cache-purge app output:
    just _tofu-output {{ output }} \
      | kubectl create secret generic cloudflare-cache-purge -n {{ app }} \
          --from-literal=zone_id={{ zone_id }} \
          --from-file=api_token=/dev/stdin --dry-run=client -o yaml \
      | just _seal kubernetes/base/apps/{{ app }}/resources/cf-cache-purge.sealedsecret.yaml

# New LUKS passphrase, never printed; commit, sync, then ops-recreate-encrypted-pvcs
[group('secrets')]
rotate-luks:
    openssl rand -base64 32 | tr -d '\n' \
      | kubectl create secret generic hcloud-luks-key -n kube-system \
          --from-file=encryption-passphrase=/dev/stdin --dry-run=client -o yaml \
      | just _seal kubernetes/components/hcloud-luks-key/resources/luks-key.sealedsecret.yaml

# Secret manifest on stdin → SealedSecret at `out`, sealed with the backed-up cert
_seal out:
    kubeseal --cert {{ cert }} -o yaml > {{ out }}

[working-directory('infra')]
_tofu-output name:
    sops exec-env secrets.yaml "tofu output -raw {{ name }}"

# ── ansible (evidence in .artifacts/ansible; node plays roll with serial: 1) ─

[group('ansible')]
ansible-setup:
    uv sync --dev
    uv run ansible-galaxy collection install --force \
      -r ansible/requirements.yml -p ansible/collections/

[group('ansible')]
ansible-inventory:
    sops exec-env infra/secrets.yaml "uv run ansible-inventory --graph --vars"

# Run one playbook (path under ansible/playbooks, no .yml) through ansible-runner
[group('ansible')]
ansible-run playbook *cmdline:
    sops exec-env infra/secrets.yaml "uv run ansible-runner run ansible/runner \
      --project-dir . --inventory ansible/inventory/hcloud.yml \
      --artifact-dir .artifacts/ansible --rotate-artifacts 20 --omit-env-files --forks 1 \
      --playbook ansible/playbooks/{{ playbook }}.yml --cmdline='{{ cmdline }}'"

[group('ansible')]
ansible-preflight: (ansible-run "k3s-preflight")

[group('ansible')]
ansible-check playbook="site": (ansible-run playbook "--check" "--diff")

[group('ansible')]
ansible-converge playbook="site": (ansible-run playbook)

# Recreate Grafana/Alertmanager/Tempo encrypted PVCs (data loss is OK)
[group('ops')]
ops-recreate-encrypted-pvcs: (ansible-run "ops/recreate-encrypted-pvcs")

# Bounded WireGuard evidence capture from one node (60-1800 s); no restarts
[group('ops')]
ops-diagnose-wireguard node="hetzner-k3s-cp-2" duration="900":
    just ansible-run ops/cilium-wireguard-diagnostics \
      --limit {{ node }},localhost --extra-vars wireguard_capture_duration={{ duration }}

# ── opsctl ─────────────────────────────────────────────────────────────────

[group('opsctl')]
build:
    go build -ldflags="-s -w" -trimpath -o bin/opsctl ./cmd/opsctl

[group('opsctl')]
opsctl *args: build
    bin/opsctl {{ args }}

# VXLAN+WireGuard MTU chain (docs/incidents/cilium-mtu-overlay-networking.md)
[group('verify')]
verify-mtu: build
    bin/opsctl verify-mtu

# helmfile release == adopting Argo CD Application (password hash excluded)
[group('verify')]
verify-adoption: build
    ARGOCD_ADMIN_PASSWORD_HASH=placeholder bin/opsctl verify-adoption

# nodes/ keys against the pinned k3s and kubelet flag schemas
[group('verify')]
verify-node-config: build
    bin/opsctl verify-node-config

# ── repo checks (lefthook and CI run these) ────────────────────────────────

catalog := "https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

# Render the prod overlay and validate it against k8s + CRD schemas
[group('check')]
check-manifests:
    kustomize build kubernetes/overlays/prod \
      | kubeconform --strict --ignore-missing-schemas --summary \
          --schema-location default --schema-location '{{ catalog }}'

# No shell scripts except the cloud-init template
[group('check')]
check-no-shell:
    ! git ls-files '*.sh' '*.bash' '*.sh.tpl' '*.bash.tpl' | grep -vx infra/scripts/init.sh.tpl

# Go tests never read kubernetes/ YAML (invariants belong in the policy layer)
[group('check')]
check-no-manifest-tests:
    ! git --no-pager grep -l 'kubernetes/' -- '*_test.go'

# GitHub Actions workflows pass zizmor at its strictest persona (online audits need GH_TOKEN)
[group('check')]
check-actions:
    zizmor --persona=auditor .github

# justfile is `just --fmt` clean
[group('check')]
check-justfile:
    just --fmt --check --unstable

# ── policy layer (OPA/Rego in policy/, run with conftest) ──────────────────

# Lint policy/ with Regal (fails on warnings)
[group('policy')]
policy-lint:
    regal lint --fail-level warning policy

# Policy unit tests
[group('policy')]
policy-test:
    conftest verify --policy policy --data policy/data --strict --show-builtin-errors

# Policies against rendered manifests (default: render-diff's target render)
[group('policy')]
check-policy dir=".render/out/target":
    conftest test --all-namespaces --strict --show-builtin-errors \
      --policy policy --data policy/data {{ dir }}/*.yaml

# ── render (every Application through a real Argo CD in k3d) ───────────────

argocd_chart := `yq '.spec.sources[0].targetRevision' kubernetes/base/infra/argocd/application.yaml`

# Clone base and target into .render/{base,target}-branch (CI: actions/checkout)
[group('render')]
[working-directory('.render')]
render-checkout base="master" target="HEAD":
    rm -rf base-branch target-branch
    git clone -q --branch {{ base }} .. base-branch
    git clone -q .. target-branch && git -C target-branch checkout -q {{ target }}

# Argo CD repo credentials from SOPS (CI: the ARGOCD_REPO_SSH_KEY secret)
[group('render')]
[working-directory('.render')]
render-secrets:
    mkdir -p secrets
    sops -d ../kubernetes/bootstrap/secrets/argocd-repo-ssh.sops.yaml > secrets/repo.yaml

# Render base vs target (pushed; CI passes refs/pull/N/merge) → .render/out.
# repo-server-api: 3x faster than server-api and Secret data is unmasked, so
# a Secret change is reviewable. Safe because nothing here can decrypt: no age
# or sealed-secrets key, no decrypting Argo CD plugin; rendered Secrets hold
# only what public git and charts already hold. Revisit if that changes.
# TIMEOUT bounds only the render phase (~15 s when healthy). A stuck repo
# server never recovers (the tool never rebuilds its port-forward), so more
# time only delays the failure.
[env("ARGOCD_CHART_URL", "oci://ghcr.io/argoproj/argo-helm/argo-cd")]
[env("BASE_BRANCH", "master")]
[env("CLUSTER", "k3d")]
[env("KUBECONFIG", "kubeconfig")]
[env("OUTPUT_APP_MANIFESTS", "true")]
[env("OUTPUT_FOLDER", "out")]
[env("PREINSTALL_FOLDER", "../.github/argocd-diff-preview/preinstall")]
[env("RENDER_METHOD", "repo-server-api")]
[env("TIMEOUT", "180")]
[group('render')]
[working-directory('.render')]
render-diff target=`git branch --show-current`:
    argocd-diff-preview --repo arunanshub/devops --target-branch {{ target }} \
      --argocd-chart-version {{ argocd_chart }} \
      --k3d-options "--k3s-arg --resolv-conf=/etc/k3s-resolv.conf@all \
        --volume {{ justfile_directory() }}/.github/argocd-diff-preview/k3s-resolv.conf:/etc/k3s-resolv.conf@all"

# State of the render cluster after a failed render-diff (KEEP_CLUSTER_ALIVE=true)
[env("KUBECONFIG", "kubeconfig")]
[group('render')]
[working-directory('.render')]
render-debug:
    -kubectl get nodes,pods -A -o wide
    -kubectl get events -A --sort-by=.lastTimestamp
    -kubectl -n argocd describe pods
    -kubectl -n argocd logs -l app.kubernetes.io/part-of=argocd --all-containers --prefix --tail=200

# Refresh the CRD snapshot render-diff preinstalls, from the live cluster
[group('render')]
render-crds:
    kubectl get crd -o json | jq -f .github/argocd-diff-preview/crds.jq \
      | yq -p json -o yaml '.[] | split_doc' > .github/argocd-diff-preview/preinstall/crds.yaml
