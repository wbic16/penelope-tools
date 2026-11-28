#!/bin/bash
# post-deploy-check.sh — run ON awsbox after any deploy or nginx restart.
# Usage: sudo bash ~/post-deploy-check.sh
# Catches the 2026-11-20 failure class: a config that only breaks at restart.
set -u
fail=0

echo "== 1. every ssl_certificate path in the config exists =="
for f in $(grep -rhoE 'ssl_certificate(_key)?[[:space:]]+[^;]+' /etc/nginx/sites-enabled/ /etc/nginx/nginx.conf 2>/dev/null | awk '{print $2}' | sort -u); do
  if [ -e "$f" ]; then echo "  OK   $f"; else echo "  MISS $f"; fail=1; fi
done

echo "== 2. config test =="
if nginx -t 2>&1; then echo "  config OK"; else echo "  CONFIG BROKEN — do not restart nginx until fixed"; fail=1; fi

echo "== 3. nginx running =="
state=$(systemctl is-active nginx)
echo "  nginx: $state"
[ "$state" = "active" ] || fail=1

echo "== 4. sites answer =="
for u in https://phext.io/ https://edit.phext.io/ https://register.phext.io/ https://md.phext.io/ https://singularitywatch.org/ https://quickfork.net/ https://apertureshift.com/; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$u")
  echo "  $u -> $code"
  case "$code" in 2*|3*|401|403) ;; *) fail=1 ;; esac
done

if [ $fail -eq 0 ]; then echo "POST-DEPLOY: PASS"; else echo "POST-DEPLOY: FAIL — see above"; fi
exit $fail
