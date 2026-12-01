#!/bin/bash
# status.sh — the human read of the loadwatch register (run on the hub).
# Latest sample per node + flags from the last 24h.
set -uo pipefail
REG="${LOADWATCH_REGISTER:-$HOME/loadwatch/register}"
TODAY="$(date +%F)"
YDAY="$(date -d yesterday +%F 2>/dev/null || date -v-1d +%F)"
echo "== loadwatch — latest sample per node =="
for f in "$REG/load-$YDAY.log" "$REG/load-$TODAY.log"; do
  [ -f "$f" ] && grep '^SAMPLE' "$f"
done | awk '{ for (i=1;i<=NF;i++) if ($i ~ /^node=/) n=$i; line[n]=$0 } END { for (k in line) print line[k] }' \
     | sed 's/.*node=/  /; s/ cores=/  cores=/; s/ top=\[/  top: /; s/\]$//' | sort
echo
echo "== flags (last 24h) =="
if [ -f "$REG/flags.log" ]; then
  tail -15 "$REG/flags.log"
  echo "(total flags on file: $(wc -l < "$REG/flags.log"))"
else
  echo "none recorded"
fi
