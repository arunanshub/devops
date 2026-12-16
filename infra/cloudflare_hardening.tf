# --------------------------------- Security ---------------------------------

# Bot Fight Mode off: on Free it cannot be scoped or skipped, may challenge
# API traffic (server actions, /rpc/) and injects a JS script into every page.
# https://developers.cloudflare.com/bots/get-started/bot-fight-mode/
# The provider sends a full PUT: declare every field, or a dashboard toggle
# reverts on the next apply. Token needs "Bot Management" permission.
resource "cloudflare_bot_management" "main" {
  zone_id            = var.cloudflare_zone_id
  fight_mode         = false
  enable_js          = false
  ai_bots_protection = "only_on_ad_pages"

  # Prepends Content-Signal and AI-crawler Disallow lines to Next.js robots.txt.
  is_robots_txt_managed = true
}

# HSTS for 1 year, zone-wide. No preload: it is hard to undo.
resource "cloudflare_zone_setting" "hsts" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "security_header"
  value = {
    strict_transport_security = {
      enabled            = true
      include_subdomains = true
      max_age            = 31536000
      nosniff            = true
      preload            = false
    }
  }
}

resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "min_tls_version"
  value      = "1.2"
}

# tls_1_3 is not declared: 0-RTT sets it to "zrt", so value="on" would drift.

resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "always_use_https"
  value      = "on"
}

# Settings below were dashboard defaults; declared so they cannot drift.

# Matches the live mode; origins are reached through the tunnel.
resource "cloudflare_zone_setting" "ssl" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "ssl"
  value      = "full"
}

# Challenges clients with a missing or abusive User-Agent.
resource "cloudflare_zone_setting" "browser_check" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "browser_check"
  value      = "on"
}

# Off: it rewrites HTML and injects a decode script, which can break hydration.
resource "cloudflare_zone_setting" "email_obfuscation" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "email_obfuscation"
  value      = "off"
}

# Adds standard security response headers and strips X-Powered-By.
resource "cloudflare_managed_transforms" "main" {
  zone_id = var.cloudflare_zone_id

  managed_request_headers = []
  managed_response_headers = [
    { id = "add_security_headers", enabled = true },
    { id = "remove_x-powered-by_header", enabled = true },
  ]
}

# -------------------------------- Performance --------------------------------

# 0 = respect origin Cache-Control. The default (4h) adds max-age to responses
# with none, e.g. /api, /rpc and RSC, which fall outside the cache rule.
# https://developers.cloudflare.com/cache/how-to/edge-browser-cache-ttl/
resource "cloudflare_zone_setting" "browser_cache_ttl" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "browser_cache_ttl"
  value      = 0
}

resource "cloudflare_zone_setting" "brotli" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "brotli"
  value      = "on"
}

resource "cloudflare_zone_setting" "ipv6" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "ipv6"
  value      = "on"
}

# Saves ~1 RTT on resumed connections. Cloudflare allows early data only for
# idempotent GETs, because early data can be replayed. Lets an attacker
# replay requests, so it adds risk.
resource "cloudflare_zone_setting" "zero_rtt" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "0rtt"
  value      = "off"
}

resource "cloudflare_zone_setting" "http3" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "http3"
  value      = "on"
}

resource "cloudflare_zone_setting" "early_hints" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "early_hints"
  value      = "on"
}

# Speculation-Rules prefetch of the likely next page (Chromium, cacheable HTML only).
# https://developers.cloudflare.com/speed/optimization/content/speed-brain/
resource "cloudflare_zone_setting" "speed_brain" {
  zone_id    = var.cloudflare_zone_id
  setting_id = "speed_brain"
  value      = "on"
}
