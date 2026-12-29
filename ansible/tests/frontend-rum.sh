#!/usr/bin/env bash
# Exercise the production log format and reject anything outside the browser schema.
set -euo pipefail
cd "$(dirname "$0")/../.."
id=rum-test-$$
trap 'docker rm -f "$id" >/dev/null 2>&1 || true' EXIT
docker run -d --name "$id" -p 127.0.0.1::80 \
  -v "$PWD/nginx-configs/spa.conf:/etc/nginx/conf.d/default.conf:ro" nginx:alpine >/dev/null
port=$(docker port "$id" 80/tcp | cut -d: -f2)
base="http://127.0.0.1:$port"
curl -fsS --retry 5 --retry-all-errors "$base/" >/dev/null
report() {
  local status
  status=$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H "Host: ${host:-almonium.com}" \
    -A private-agent -H 'Referer: https://almonium.com/?text=private-word' \
    -H 'Cookie: private-token' "$base/_rum?page=landing&screen=wide&metric=$2" "${@:3}")
  if [[ $status != "$1" ]]; then echo "Expected $1 for $2, got $status"; exit 1; fi
}
report 204 'TTFB&value=250&dns=10&connect=52&tls=24&wait=123' -H 'Sec-Fetch-Site: same-origin'
report 204 'LCP&value=1220'
report 204 'CLS&value=0.0123'
for outcome in OK SCRIPT ERROR TIMEOUT EXIT; do
  report 204 "BOOT_$outcome&value=15002"
done
# Crawlers are answered but not logged; the count below stays at 8.
for crawler in 'compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm' 'compatible; Googlebot/2.1; +http://www.google.com/bot.html'; do
  report 204 'BOOT_SCRIPT&value=10' -A "Mozilla/5.0 ($crawler)"
done
report 400 'BOOT_UNKNOWN&value=1'
report 400 'BOOT_ERROR&value=2&reason=private-message'
report 400 'BOOT_SCRIPT&value=private-script'
report 400 'INP&value=17' -H 'Sec-Fetch-Site: cross-site'
report 400 'INP&value=17' -d private-body
report 400 'INP&value=17&text=private-search'
report 400 'FCP&value=1234567'
report 400 'FCP&value=120' -X GET
report 400 'TTFB&value=10'
report 400 'private-data&value=10'
host=other.invalid report 404 'FCP&value=100'
logs=$(docker logs "$id" 2>&1)
if grep -q 'private-' <<<"$logs"; then echo 'Unexpected sensitive data in logs'; exit 1; fi
test "$(grep -c '^rum ' <<<"$logs")" = 8
grep -Fx 'rum page=landing screen=wide metric=TTFB value=250 dns=10 connect=52 tls=24 wait=123' <<<"$logs"
grep -F 'metric=CLS value=0.0123 ' <<<"$logs"
grep -F 'metric=BOOT_ERROR value=15002 ' <<<"$logs"
echo 'Frontend performance collector checks passed'
