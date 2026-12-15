# Public bypass. The most specific hostname wins over the wildcard app below.
resource "cloudflare_zero_trust_access_application" "www_bypass" {
  account_id       = var.cloudflare_account_id
  name             = "www.arunanshu.dev — public bypass"
  domain           = "www.arunanshu.dev"
  type             = "self_hosted"
  session_duration = "24h"

  policies = [
    {
      name       = "bypass"
      decision   = "bypass"
      precedence = 1
      include    = [{ everyone = {} }]
    },
  ]
}

# Public bypass, same as www.
resource "cloudflare_zero_trust_access_application" "libby_hbd_2026_bypass" {
  account_id       = var.cloudflare_account_id
  name             = "libby-hbd-2026.arunanshu.dev — public bypass"
  domain           = "libby-hbd-2026.arunanshu.dev"
  type             = "self_hosted"
  session_duration = "24h"

  policies = [
    {
      name       = "bypass"
      decision   = "bypass"
      precedence = 1
      include    = [{ everyone = {} }]
    },
  ]
}

# Gates every other subdomain with email OTP to owner_email. New services need
# only an HTTPRoute.
resource "cloudflare_zero_trust_access_application" "wildcard" {
  account_id            = var.cloudflare_account_id
  name                  = "*.arunanshu.dev"
  domain                = "*.arunanshu.dev"
  type                  = "self_hosted"
  session_duration      = "24h"
  enable_binding_cookie = true

  policies = [
    {
      name       = "allow-owner"
      decision   = "allow"
      precedence = 1
      include    = [{ email = { email = var.owner_email } }]
    },
  ]
}
