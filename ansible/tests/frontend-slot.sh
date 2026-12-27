#!/usr/bin/env bash
# Test the real slot role with local images, a private CA and no registry or deployed host.
set -euo pipefail
cd "$(dirname "$0")/.."
id=fe-test-$$
tmp=$(mktemp -d)
mkdir "$tmp/routes"
cleanup() {
  touch "$tmp/stop"
  if [[ -n ${monitor:-} ]]; then wait "$monitor" || true; fi
  docker rm -f "$id-proxy" "$id" "${id}_blue" "${id}_green" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null || true
  docker image rm "$id:v1" "$id:v2" "$id:v3" "$id:broken" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
docker network create "$id" >/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost -addext subjectAltName=DNS:localhost \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
cat >"$tmp/routes/tls.yaml" <<'YAML'
tls:
  certificates:
    - certFile: /test/cert.pem
      keyFile: /test/key.pem
YAML
# Stand in for the original lower-priority Docker route without exposing the host's Docker socket.
cat >"$tmp/routes/legacy.yaml" <<YAML
http:
  routers:
    legacy:
      rule: "Host(\`localhost\`)"
      entryPoints: [websecure]
      tls: {}
      service: legacy
  services:
    legacy:
      loadBalancer:
        servers:
          - url: "http://$id:80"
YAML
for version in v1 v2 v3 broken; do
  mkdir -p "$tmp/$version/html/media"
  printf '<app-root></app-root><link href="styles-%s000000.css"><script src="main-%s000000.js"></script>' "$version" "$version" >"$tmp/$version/html/index.html"
  for asset in "main-$version" "chunk-$version"; do echo "$version" >"$tmp/$version/html/${asset}000000.js"; done
  echo "$version" >"$tmp/$version/html/media/font-${version}000000.woff2"
  if [[ $version != broken ]]; then echo "$version" >"$tmp/$version/html/styles-${version}000000.css"; fi
  printf 'FROM nginx:alpine\nCOPY html/ /usr/share/nginx/html/\n' | docker build -q -t "$id:$version" -f - "$tmp/$version" >/dev/null
done
docker run -d --network "$id" --name "$id" "$id:v1" >/dev/null
docker run -d --network "$id" --name "$id-proxy" -p 127.0.0.1::443 -v "$tmp:/test:ro" traefik:v3.8.3 \
  --entrypoints.websecure.address=:443 --providers.file.directory=/test/routes --providers.file.watch=true >/dev/null
port=$(docker port "$id-proxy" 443/tcp | cut -d: -f2)
get() { curl -fsS --cacert "$tmp/cert.pem" "https://localhost:$port/$1"; }
deploy() {
  ansible-playbook -i localhost, tests/frontend-slot.yaml \
    -e "test_id=$id test_dir=$tmp test_port=$port version=$1 deploy_image_tag=$2-staging" "${@:3}"
}
check_marker() {
  local markers
  markers=$(docker logs "${id}_$1" 2>&1 | grep '^frontend_release ')
  [[ $markers == "frontend_release env=staging slot=$1 revision=$2" ]]
}
rev2=$(printf 'a%.0s' {1..40})
rev3=$(printf 'b%.0s' {1..40})
sleep 2
get '' | grep -q main-v1
while [[ ! -e $tmp/stop ]]; do
  curl -sS --max-time 3 --cacert "$tmp/cert.pem" -o /dev/null -w '%{http_code}\n' "https://localhost:$port/" || true
  sleep 0.15
done >"$tmp/status" &
monitor=$!
# Reject the first switch and confirm the label route still serves traffic.
if deploy v2 "$rev2" -e "fe_probe=https://localhost:$port/chunk-v1000000.js" >"$tmp/first" 2>&1; then exit 1; fi
grep -q 'Restored the previous route' "$tmp/first" || { cat "$tmp/first"; exit 1; }
test ! -e "$tmp/routes/$id.yaml"
get '' | grep -q main-v1
deploy v2 "$rev2"
get '' | grep -q main-v2
check_marker blue "$rev2"
[[ $(get chunk-v1000000.js) == v1 ]]
[[ $(get media/font-v1000000.woff2) == v1 ]]
if deploy broken "$rev3" >"$tmp/bad" 2>&1; then exit 1; fi
grep -q 'Frontend preparation failed' "$tmp/bad" || { cat "$tmp/bad"; exit 1; }
get '' | grep -q main-v2
check_marker blue "$rev2"
cp "$tmp/routes/$id.yaml" "$tmp/saved"
# The wrong probe path serves the current slot's JS instead of its HTML.
if deploy v3 "$rev3" -e "fe_probe=https://localhost:$port/chunk-v2000000.js" >"$tmp/rollback" 2>&1; then exit 1; fi
grep -q 'Restored the previous route' "$tmp/rollback" || { cat "$tmp/rollback"; exit 1; }
cmp "$tmp/routes/$id.yaml" "$tmp/saved"
get '' | grep -q main-v2
check_marker blue "$rev2"
deploy v3 "$rev3"
get '' | grep -q main-v3
check_marker green "$rev3"
[[ $(get chunk-v2000000.js) == v2 ]]
[[ $(curl -sS --cacert "$tmp/cert.pem" -o /dev/null -w '%{http_code}' "https://localhost:$port/chunk-v1000000.js") == 404 ]]
test "$(docker inspect -f '{{.State.Running}}' "${id}_green")" = true
for retired in "$id" "${id}_blue"; do
  if docker container inspect "$retired" >/dev/null 2>&1; then exit 1; fi
done
touch "$tmp/stop"
wait "$monitor"
monitor=
test -s "$tmp/status"
sort "$tmp/status" | uniq -c
if grep -qvx 200 "$tmp/status"; then exit 1; fi
echo 'Frontend slot checks passed'
