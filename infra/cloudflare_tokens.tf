# Least-privilege tokens for in-cluster Jobs. The parent token needs
# Account API Tokens:Edit. Seal after apply: `just seal-cache-purge arunanshu-dev cache_purge_token`.

# Cache Purge on arunanshu.dev, for the arunanshu-dev PostSync Job.
resource "cloudflare_account_token" "cache_purge" {
  account_id = var.cloudflare_account_id
  name       = "arunanshu-dev-cache-purge"

  policies = [{
    effect = "allow"
    permission_groups = [{
      id = "e17beae8b8cb423a99b1730f21238bed" # Zone Cache Purge
    }]
    resources = jsonencode({
      "com.cloudflare.api.account.zone.${var.cloudflare_zone_id}" = "*"
    })
  }]
}

# Same scope, separate token so the two rotate independently.
resource "cloudflare_account_token" "libby_hbd_2026_cache_purge" {
  account_id = var.cloudflare_account_id
  name       = "libby-hbd-2026-cache-purge"

  policies = [{
    effect = "allow"
    permission_groups = [{
      id = "e17beae8b8cb423a99b1730f21238bed" # Zone Cache Purge
    }]
    resources = jsonencode({
      "com.cloudflare.api.account.zone.${var.cloudflare_zone_id}" = "*"
    })
  }]
}
