# Lives in state. Do not add keepers: a new secret breaks the tunnel.
resource "random_bytes" "tunnel_secret" {
  length = 32
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "main" {
  account_id    = var.cloudflare_account_id
  name          = "k3s-cluster"
  config_src    = "cloudflare"
  tunnel_secret = random_bytes.tunnel_secret.base64
}

# Everything goes to Traefik; HTTPRoutes do the routing.
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "main" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.main.id

  config = {
    ingress = [
      {
        # apex must precede the wildcard — cloudflared matches rules in order
        hostname = "arunanshu.dev"
        service  = "http://traefik.traefik.svc.cluster.local:80"
      },
      {
        hostname = "*.arunanshu.dev"
        service  = "http://traefik.traefik.svc.cluster.local:80"
      },
      {
        # catch-all — cloudflared rejects configs without this terminal rule
        service = "http_status:404"
      },
    ]
  }
}

# proxied=true is mandatory: without it, traffic skips Access.
resource "cloudflare_dns_record" "apex" {
  zone_id = var.cloudflare_zone_id
  name    = "arunanshu.dev"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.main.id}.cfargotunnel.com"
  proxied = true
  comment = "Apex — arunanshu.dev routed via cloudflared to Traefik"
  ttl     = 1
}

resource "cloudflare_dns_record" "wildcard" {
  zone_id = var.cloudflare_zone_id
  name    = "*.arunanshu.dev"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.main.id}.cfargotunnel.com"
  proxied = true
  comment = "Wildcard — all *.arunanshu.dev routed via cloudflared to Traefik"
  ttl     = 1
}

# cloudflared credential. Seal with `just seal-tunnel-token`.
data "cloudflare_zero_trust_tunnel_cloudflared_token" "main" {
  account_id = var.cloudflare_account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.main.id
}
