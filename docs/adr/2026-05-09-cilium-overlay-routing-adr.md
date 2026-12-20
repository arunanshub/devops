# ADR: Use Cilium VXLAN Tunnel Mode on Hetzner

Date: 2026-05-09

Status: Accepted

## Context

The HA k3s cluster runs on Hetzner Cloud servers attached to a Hetzner Cloud
Network. The cluster uses Cilium for kube-proxy replacement, Gateway API
support, Hubble, network policy, and future Cilium features.

The first HA bootstrap used Cilium native routing:

```yaml
routingMode: native
ipv4NativeRoutingCIDR: 10.42.0.0/16
autoDirectNodeRoutes: false
endpointRoutes:
  enabled: true
```

HCCM successfully created Hetzner Network routes for each node PodCIDR:

```text
10.42.0.0/24 -> 10.0.0.2
10.42.1.0/24 -> 10.0.0.4
10.42.2.0/24 -> 10.0.0.3
```

However, the nodes themselves did not have a route for the aggregate PodCIDR.
Remote pod traffic therefore followed the public default route instead of the
private network:

```text
10.42.2.190 via 172.31.1.1 dev eth0
```

This broke cross-node pod connectivity and surfaced as:

- `kubectl top nodes` reporting `Metrics API not available`
- Cilium health reporting partial cluster reachability
- API server access to the metrics-server pod hanging

Adding a temporary aggregate route on every node fixed the issue immediately:

```text
10.42.0.0/16 via 10.0.0.1 dev enp7s0
```

After that, `kubectl top nodes`, `kubectl top pods -A`, direct metrics-server
pod access, and Cilium health all recovered.

## Decision

Use Cilium tunnel mode with VXLAN:

```yaml
routingMode: tunnel
tunnelProtocol: vxlan
```

Keep Cilium Gateway API enabled and explicitly create the default Cilium
GatewayClass:

```yaml
gatewayAPI:
  enabled: true
  gatewayClass:
    create: "true"
```

Do not use Cilium native routing for now.

Do not add persistent host-level PodCIDR routes for native routing.

## Rationale

Hetzner Cloud Networks are routed private networks, not a flat L2 fabric. Native
routing is valid, but it makes node PodCIDR routing part of the node bootstrap
contract. That contract is understandable, but it is provider-specific host
networking and must be carried forever by the infrastructure layer.

VXLAN tunnel mode avoids this class of failure. Cross-node pod packets are
encapsulated inside node-to-node traffic over the private network. The underlay
only needs to route Hetzner private node IPs, which already works:

```text
10.0.0.0/16 via 10.0.0.1 dev enp7s0
```

This is also aligned with the two Hetzner k3s reference projects reviewed:

- `mysticaltech/terraform-hcloud-kube-hetzner` defaults to Flannel, and its
  Cilium routing mode default is `tunnel`.
- `vitobotta/hetzner-k3s` defaults to Flannel, and its Cilium defaults are
  `routingMode: tunnel` and `tunnelProtocol: vxlan`.

VXLAN is preferred over Geneve because it is the boring Cilium tunnel default,
is widely exercised, and we do not need Geneve's extensible metadata behavior.

## Consequences

Positive:

- No persistent host PodCIDR route management.
- No dependency on Hetzner injecting dynamic PodCIDR routes into guest leases.
- Better fit for immutable node replacement.
- Keeps Cilium, Gateway API, Hubble, kube-proxy replacement, and network policy.
- Aligns with proven Hetzner k3s defaults.

Negative:

- Adds overlay encapsulation overhead.
- Reduces effective MTU compared with pure native routing.
- Leaves native-routing performance optimizations for a later, explicit effort.

## Reconsider When

Revisit native routing only if:

- The cluster has a measured networking bottleneck caused by VXLAN overhead.
- We are willing to own a documented node/provider routing contract.
- We can validate the native route setup across node replacement, reboot,
  Cilium restart, HCCM restart, and future worker pools.

Until then, prefer boring correctness over native-routing performance.

## Revisited 2026-12-20

Status: still Accepted. Checked against the live cluster and Cilium v1.20.6 source.

Still true:

- hccm creates the Hetzner pod routes (`10.42.0.0/24 -> 10.0.0.2`, `10.42.1.0/24 -> 10.0.0.4`, `10.42.2.0/24 -> 10.0.0.3`).
- No node has a `10.42.0.0/16` route. DHCP pushes only `10.0.0.0/16 via 10.0.0.1 dev enp7s0`, and other nodes are reached through that gateway, so `autoDirectNodeRoutes` cannot work. Native routing still needs `10.42.0.0/16 via 10.0.0.1 dev enp7s0` on every node (netplan drop-in with `on-link: true`).
- WireGuard was already on during the May failure, so it does not remove the need for that route.

Changed since this ADR:

- Cilium Gateway API is now disabled (`enable-gateway-api: "false"`); Traefik serves Gateway API.
- The Ansible `baseline` role exists (since 2026-05-10), so carrying a host route is cheaper than it was.
- WireGuard strict mode (2026-07-16) and netkit (2026-10-23) were added.

New cost of native routing, not known in May:

- In tunnel mode, `wg_maybe_redirect_to_encrypt()` sends every overlay packet to `cilium_wg0` (`overlay_encrypt`), so node-to-remote-pod traffic is encrypted today.
- In native mode, `encrypt_src_matches_policy()` skips `HOST_ID` sources unless node encryption is on, and `strict_allow()` allows packets from the `cilium_host` address. Node encryption is a no-op here (all nodes carry the control-plane opt-out label) and must not be forced. So API server -> webhook, API server -> metrics-server, and Cilium health traffic would cross the Hetzner network in plaintext.

Gain of native routing: cross-node pod route MTU 1305 -> 1355 and one less encap/decap per packet. The "measured bottleneck" criterion is still not met: the cluster is CPU-idle; the 2026-10-23 load test names VXLAN-in-WireGuard as the next ceiling, not a current one.

Add to "Reconsider When": a way to encrypt node-to-pod traffic without node encryption, or an accepted plaintext risk for it.
