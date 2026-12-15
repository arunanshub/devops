# Edge caching. Free features only: no Cache Reserve or Argo, so a traffic
# spike can never produce a bill.

# Lower-tier colos fill misses from a regional upper tier instead of the EU origin.
resource "cloudflare_tiered_cache" "smart" {
  zone_id = var.cloudflare_zone_id
  value   = "on"
}

# One entry-point ruleset per phase, so all cache rules live here. Order matters.
resource "cloudflare_ruleset" "cache_rules" {
  zone_id = var.cloudflare_zone_id
  name    = "static-asset-cache" # kept as-is: changing the name forces a full ruleset replacement
  kind    = "zone"
  phase   = "http_request_cache_settings"

  rules = [
    # Origin Cache-Control decides (bypass_by_default). /api and /rpc are excluded
    # anyway. The rsc header and _rsc param must match, or HTML and RSC share a key.
    {
      description = "Edge-cache any origin on this zone when its Cache-Control allows"
      expression  = "(http.request.method in {\"GET\" \"HEAD\"} and not starts_with(http.request.uri.path, \"/api/\") and not starts_with(http.request.uri.path, \"/rpc/\") and not (has_key(http.request.headers, \"rsc\") and not has_key(http.request.uri.args, \"_rsc\")) and not (has_key(http.request.uri.args, \"_rsc\") and not has_key(http.request.headers, \"rsc\")))"
      action      = "set_cache_settings"
      enabled     = true
      action_parameters = {
        cache = true
        browser_ttl = {
          mode = "respect_origin"
        }
        edge_ttl = {
          mode = "bypass_by_default"
        }
      }
    },

    # Grafana hashed bundles (~3.3 MB). Access adds Set-Cookie, so only
    # override_origin caches them. Must stay last (last match wins). Never widen
    # past content-hashed paths: that risks cache deception.
    {
      description = "Edge-cache Grafana hashed JS/CSS bundles (/public/build/)"
      expression  = "(http.host eq \"grafana.arunanshu.dev\" and starts_with(http.request.uri.path, \"/public/build/\"))"
      action      = "set_cache_settings"
      enabled     = true
      action_parameters = {
        cache = true
        edge_ttl = {
          mode    = "override_origin"
          default = 604800 # 7d conservative; bump to 2592000 (30d) after checking Cache Analytics
        }
      }
    },
  ]
}

moved {
  from = cloudflare_ruleset.grafana_static_cache
  to   = cloudflare_ruleset.cache_rules
}
