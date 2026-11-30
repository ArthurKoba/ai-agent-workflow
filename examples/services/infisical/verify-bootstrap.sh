#!/usr/bin/env bash
# Actual-image lifecycle test in an isolated synthetic project, never production.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
PROJECT="infisical-bootstrap-check-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
umask 077
unset SITE_URL SERVICE_URL_INFISICAL TRUSTED_PROXY_CIDRS INSTANCE_SETUP_TOKEN ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD POSTGRES_USERNAME POSTGRES_DATABASE VALKEY_PASSWORD
cat > "$WORK/fixture.env" <<'ENV'
SITE_URL=http://127.0.0.1:8080
TRUSTED_PROXY_CIDRS=127.0.0.1/32
ENCRYPTION_KEY=00000000000000000000000000000000
AUTH_SECRET=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
POSTGRES_PASSWORD=canary-postgres
VALKEY_PASSWORD=canary-valkey
ENV
dc() { docker compose --env-file "$WORK/fixture.env" -p "$PROJECT" -f "$ROOT/docker-compose.yaml" "$@"; }
if [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT")$(docker network ls -q --filter "label=com.docker.compose.project=$PROJECT")" ]; then
  rm -rf -- "$WORK"
  echo 'FAIL: fixture project already exists' >&2
  exit 1
fi
cleanup() {
  dc down -v --remove-orphans >/dev/null 2>&1 || { echo 'FAIL: fixture cleanup' >&2; return 1; }
  rm -rf -- "$WORK"
}
trap cleanup EXIT
dc up -d --wait --wait-timeout 240 >/dev/null 2>&1 || { echo 'FAIL: fixture startup' >&2; exit 1; }
check_metadata() {
  test "$(docker inspect --format '{{.HostConfig.IpcMode}}' "$(dc ps -q infisical)")" = private
  dc exec -T infisical node - <<'JS'
const fs = require('node:fs');
const assert = require('node:assert/strict');
const dir = '/dev/shm/infisical-setup';
const st = fs.lstatSync(dir + '/token');
assert(st.isFile());
assert.equal(st.size, 33);
assert.equal(st.uid, process.getuid());
assert.equal(st.mode & 0o777, 0o600);
assert.equal(fs.lstatSync(dir).mode & 0o777, 0o700);
assert.equal(fs.statfsSync(dir).type, 0x01021994);
assert(!Object.hasOwn(process.env, 'INSTANCE_SETUP_TOKEN'));
fetch('http://127.0.0.1:8080/api/v1/admin/config', {signal: AbortSignal.timeout(10000)}).then(async r => {
  assert(r.ok);
  const {config} = await r.json();
  assert.equal(config.initialized, false);
  assert.equal(config.isInstanceSetupTokenRequired, true);
  console.log('PASS: private tmpfs metadata, no external token ENV, setup protection reported');
  process.exit(0);
}).catch(() => { console.error('FAIL: bootstrap metadata or config'); process.exit(1); });
JS
}
check_metadata
dc up -d --no-deps --force-recreate --wait --wait-timeout 240 infisical >/dev/null 2>&1 || { echo 'FAIL: fixture recreate' >&2; exit 1; }
check_metadata
# Exercise the exact rendered housekeeping probe using a nonsecret dummy file
# and a loopback-only mock API in a disposable container, not a real signup.
probe=$(dc config --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["infisical"]["healthcheck"]["test"][1])')
image=$(dc config --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["services"]["infisical"]["image"])')
mock_script=$(cat <<'MOCK'
mkdir -m 700 /dev/shm/infisical-setup
touch /dev/shm/infisical-setup/token
node -e 'const fs=require("node:fs"); require("node:http").createServer((req,res)=>{res.setHeader("content-type","application/json"); if(req.url==="/api/status")res.end("{}"); else res.end(JSON.stringify({config:{initialized:fs.existsSync("/dev/shm/infisical-setup/mock-initialized")}}));}).listen(8080,"127.0.0.1")' &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
ready=0
for n in 1 2 3 4 5 6 7 8 9 10; do
  if curl -fsS --max-time 1 http://127.0.0.1:8080/api/status >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
test "$ready" = 1
/bin/sh -ec "$1"
test -f /dev/shm/infisical-setup/token
touch /dev/shm/infisical-setup/mock-initialized
/bin/sh -ec "$1"
test ! -e /dev/shm/infisical-setup/token
echo 'PASS: rendered probe retains dummy file before initialization and removes it afterwards'
MOCK
)
docker run --rm --network none --ipc private --entrypoint /bin/sh "$image" -ec "$mock_script" sh "$probe"
cleanup
trap - EXIT
printf 'PASS: isolated bootstrap startup, recreation and fixture cleanup\n'
