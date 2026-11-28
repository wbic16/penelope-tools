#!/bin/bash
# probe.sh — liveness probe for the awsbox-hosted sites.
# Prints one line per FAILURE; prints nothing when everything is up.
# INCONCLUSIVE lines mark a check that produced no result: not a failure,
# not a recovery — the watch leaves state.txt untouched for that check.
# Exit 0 = no failures, 1 = at least one failure.
# 2026-11-22: empty SSH result = inconclusive, never DOWN (false-flag fix).
SITES="https://phext.io/ https://edit.phext.io/ https://register.phext.io/ https://md.phext.io/ https://singularitywatch.org/ https://quickfork.net/ https://apertureshift.com/ https://mirrorborn.us/ https://phextura.com/ https://tluf.org/"
fail=0
for u in $SITES; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$u")
  case "$code" in
    2*|3*|401|403) ;;
    *) echo "DOWN $u -> $code"; fail=1 ;;
  esac
  sleep 1
done
raw=$(~/workspace/bickford-llama-ranch/deploy/fleet-ssh.sh awsbox "systemctl is-active nginx" 2>/dev/null)
ssh_rc=$?
state=$(printf '%s\n' "$raw" | grep -v bashrc | tail -1)
if [ -z "$state" ]; then
  # No answer from the check itself (empty output or SSH failure):
  # inconclusive — never evidence that nginx is down.
  echo "INCONCLUSIVE nginx on awsbox -> no result from ssh check (exit $ssh_rc)"
elif [ "$state" != "active" ]; then
  echo "DOWN nginx on awsbox -> $state"
  fail=1
fi
exit $fail
