#!/bin/bash
# Writes the settings built into the app: the site it signs in to, and the public key
# that checks the site's answers. Set both to use a site of your own, or
# PERCH_SITE_URL=none for an app with no sign-in, other Macs or teams.
set -euo pipefail
site="${PERCH_SITE_URL:-}"; key="${PERCH_LICENSE_KEY:-}"
live=https://perchnotch.vercel.app; live_key=CB7TQLxtDTLFRt6b+x127QRrqj3LITcb8/lT616fKjY=
# The site's own code next to this, set up to run here? Then use that.
local_env="$(dirname "$0")/../site/.env.local"
if [[ -z "$site" && -f "$local_env" ]]; then
  site=http://localhost:3210
  key=$(cd "$(dirname "$0")/../site" && node --env-file=.env.local -p 'const c=require("node:crypto");c.createPublicKey(c.createPrivateKey({key:Buffer.from(process.env.LICENSE_PRIVATE_KEY,"base64"),format:"der",type:"pkcs8"})).export({format:"der",type:"spki"}).subarray(-32).toString("base64")')
fi
if [[ -z "$site" || "$site" == live || "$site" == "$live" ]]; then site=$live; key="${key:-$live_key}"; fi
[[ "$site" == none ]] && site=""
out="$(dirname "$0")/../Sources/Perch/BuildConfig.swift"
if [[ -n "$site" ]]; then
  [[ "$site" =~ ^https://[A-Za-z0-9.-]+$ || "$site" =~ ^http://localhost:[0-9]+$ ]] || { echo "PERCH_SITE_URL must look like https://example.com" >&2; exit 1; }
  [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "PERCH_LICENSE_KEY is missing or wrong. It is the public half of the site's key." >&2; exit 1; }
  site="\"$site\""; key="\"$key\""
else site=nil; key=nil; fi
new="// Written by scripts/config.sh. Do not edit.
enum BuildConfig {
    static let site: String? = $site
    static let licenseKey: String? = $key
}"
[[ -f "$out" && "$(cat "$out")" == "$new" ]] || printf '%s\n' "$new" > "$out"
