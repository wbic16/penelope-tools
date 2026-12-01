#!/bin/bash
# hatch-sample.sh — hatch's own leg of loadwatch. Runs ON hatch (this
# VM has no SSH server the hub can pull from, so hatch pushes).
# Samples hatch with the same probe.sh, formats SAMPLE/OWNER/FLAG
# lines identical to the hub collector's, and appends them to the
# hub register in ONE ssh call. Also keeps a local copy under
# ~/loadwatch/ so a dead hub never loses the sample.
# Detection only; never kills anything.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="${LOADWATCH_PROBE:-$HERE/probe.sh}"
FORMAT="${LOADWATCH_FORMAT:-$HERE/hatch-format.py}"
HUB="${LOADWATCH_HUB:-wbic16@100.88.154.1}"
KEY="${SSH_IDENTITY:-$HOME/.ssh/id_ed25519}"
LOCAL_DIR="$HOME/loadwatch"
mkdir -p "$LOCAL_DIR"

# Register days are hub-local (America/Chicago); match them here.
DAY="$(TZ=America/Chicago date +%F)"
OUT="$LOCAL_DIR/hatch-lines.tmp"
sh "$PROBE" | python3 "$FORMAT" > "$OUT"

# Local copy first (durable even if the hub is down), then one push.
grep -v '^FLAG' "$OUT" >> "$LOCAL_DIR/load-$DAY.log"
grep '^FLAG' "$OUT" >> "$LOCAL_DIR/flags.log" 2>/dev/null || true
ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=20 \
    -o "ProxyCommand=nc -X connect -x hatch-egress-proxy:3130 %h %p" "$HUB" \
    'f=$(mktemp) && mkdir -p ~/loadwatch/register && cat > $f && grep -v "^FLAG" $f >> ~/loadwatch/register/load-'"$DAY"'.log; grep "^FLAG" $f >> ~/loadwatch/register/flags.log; rm -f $f' \
    < "$OUT" \
  && echo "hatch-sample: pushed to hub register (load-$DAY.log)" \
  || echo "hatch-sample: hub push FAILED — lines kept locally at $LOCAL_DIR/load-$DAY.log" >&2
rm -f "$OUT"
