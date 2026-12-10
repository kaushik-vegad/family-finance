#!/usr/bin/env bash
# Prints the security-relevant Supabase settings in one go, so you can paste the
# output instead of checking the dashboard page by page. Read-only: it only
# sends GET requests.
#
#   1. Create a personal access token: https://supabase.com/dashboard/account/tokens
#      (give it a short expiry, and delete it when you are done).
#   2. Run:   SUPABASE_ACCESS_TOKEN=sbp_xxx bash tools/check_supabase_settings.sh
#      (or  export SUPABASE_ACCESS_TOKEN=...  first; do not put it in a file in the repo)
#   3. Paste the output. The token and the JWT secret are never printed.
#
# Optional: SUPABASE_PROJECT_REF=<ref>   (default: the Family Finance project)
set -euo pipefail
set +x

REF="${SUPABASE_PROJECT_REF:-wwmxkpikcgxiqbfzjnzt}"
if [ -z "${SUPABASE_ACCESS_TOKEN:-}" ]; then
  echo "Set SUPABASE_ACCESS_TOKEN first (see the top of this script)." >&2
  exit 1
fi

get() {
  curl -sS --fail-with-body -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" \
    "https://api.supabase.com/v1/projects/$REF/$1"
}

summarise() {
  python3 -I -c '
import json, sys
kind = sys.argv[1]
data = json.load(sys.stdin)
if kind == "auth":
    keys = ["site_url", "uri_allow_list", "disable_signup", "mailer_autoconfirm",
            "password_min_length", "password_required_characters",
            "password_hibp_enabled", "security_refresh_token_reuse_interval",
            "jwt_exp", "rate_limit_email_sent", "rate_limit_anonymous_users",
            "external_anonymous_users_enabled", "mfa_totp_enroll_enabled",
            "mfa_totp_verify_enabled", "smtp_host"]
    for k in keys:
        if k in data:
            print(f"{k}: {data[k]}")
    enabled = sorted(k[len("external_"):-len("_enabled")] for k, v in data.items()
                     if k.startswith("external_") and k.endswith("_enabled") and v is True)
    print("sign-in providers enabled:", ", ".join(enabled) or "none")
elif kind == "api":
    for k in ["db_schema", "db_extra_search_path", "max_rows"]:
        if k in data:
            print(f"{k}: {data[k]}")
' "$1"
}

echo "== Auth settings =="
get "config/auth" | summarise auth
echo
echo "== Data API settings =="
get "postgrest" | summarise api
echo
echo "Not checkable here (do by hand): two-factor sign-in on your Supabase and GitHub accounts."
