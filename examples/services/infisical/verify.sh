#!/usr/bin/env bash
# Synthetic source validation; never reads production ENV or volumes.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
umask 077
unset SITE_URL SERVICE_URL_INFISICAL TRUSTED_PROXY_CIDRS INSTANCE_SETUP_TOKEN ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD POSTGRES_USERNAME POSTGRES_DATABASE VALKEY_PASSWORD
cat > "$WORK/fixture.env" <<'ENV'
SERVICE_URL_INFISICAL=https://secrets.example.invalid
SITE_URL=${SERVICE_URL_INFISICAL}
TRUSTED_PROXY_CIDRS=127.0.0.1/32
ENCRYPTION_KEY=00000000000000000000000000000000
AUTH_SECRET=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
POSTGRES_PASSWORD=canary-postgres
VALKEY_PASSWORD=canary-valkey
ENV
for profile in docker-compose.yaml docker-compose.coolify.yaml; do
  docker compose --env-file "$WORK/fixture.env" -f "$ROOT/$profile" config --format json > "$WORK/$profile.json"
done
for key in SITE_URL TRUSTED_PROXY_CIDRS ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD VALKEY_PASSWORD; do
  grep -v "^$key=" "$WORK/fixture.env" > "$WORK/missing.env"
  for profile in docker-compose.yaml docker-compose.coolify.yaml; do
    if docker compose --env-file "$WORK/missing.env" -f "$ROOT/$profile" config --quiet >/dev/null 2>&1; then
      printf 'FAIL: %s accepted missing %s\n' "$profile" "$key" >&2
      exit 1
    fi
  done
done
# Even an obsolete externally supplied value must not enter the Compose model.
for profile in docker-compose.yaml docker-compose.coolify.yaml; do
  INSTANCE_SETUP_TOKEN=synthetic-legacy-input docker compose --env-file "$WORK/fixture.env" -f "$ROOT/$profile" config --format json > "$WORK/$profile.legacy.json"
done
python3 - "$WORK" <<'PY'
import json
import re
import sys
from pathlib import Path
w = Path(sys.argv[1])
a = json.loads((w / "docker-compose.yaml.json").read_text())
b = json.loads((w / "docker-compose.coolify.yaml.json").read_text())
assert b["services"]["infisical"]["environment"].pop("SERVICE_URL_INFISICAL_8080") == "/"
for k in ("services", "networks", "volumes"):
    assert a[k] == b[k], k
s = a["services"]
assert set(s) == {"postgres", "valkey", "infisical"}
assert set(a["volumes"]) == {"postgres-data", "valkey-data"}
assert set(a["networks"]) == {"default", "data"}
assert a["networks"]["data"]["internal"] is True
for n, svc in s.items():
    assert re.search(r"@sha256:[0-9a-f]{64}$", svc["image"]), n
    assert svc["restart"] == "unless-stopped" and svc["healthcheck"]["test"], n
    assert not svc.get("ports") and not svc.get("privileged") and not svc.get("network_mode"), n
    assert not svc.get("build"), n
assert set(s["postgres"]["networks"]) == set(s["valkey"]["networks"]) == {"data"}
assert s["postgres"]["networks"]["data"]["aliases"] == ["database"]
assert set(s["infisical"]["networks"]) == {"default", "data"}
assert s["infisical"]["expose"] == ["8080"]
assert {n: v["condition"] for n,v in s["infisical"]["depends_on"].items()} == {
    "postgres": "service_healthy", "valkey": "service_healthy"}
e=s["infisical"]["environment"]
assert e["SITE_URL"] == "https://secrets.example.invalid"
assert "INSTANCE_SETUP_TOKEN" not in e
for profile in ("docker-compose.yaml", "docker-compose.coolify.yaml"):
    assert json.loads((w / f"{profile}.json").read_text()) == json.loads((w / f"{profile}.legacy.json").read_text())
app = s["infisical"]
assert app["ipc"] == "private"
assert app["command"][:2] == ["/bin/sh", "-ec"]
command = app["command"][2]
assert "randomBytes(16)" in command
assert "0o700" in command and "0o600" in command and "statfsSync" in command
assert "unset INSTANCE_SETUP_TOKEN" in command
assert "export INSTANCE_SETUP_TOKEN" in command
assert command.rstrip().endswith("exec ./standalone-entrypoint.sh")
assert "initialized === true" in " ".join(app["healthcheck"]["test"])
assert "rmSync" in " ".join(app["healthcheck"]["test"])
assert e["DB_CONNECTION_URI"] == "postgresql://postgres:canary-postgres@database:5432/postgres"
assert e["REDIS_URL"] == "redis://default:canary-valkey@valkey:6379/0"
assert e["TRUSTED_PROXY_CIDRS"] == "127.0.0.1/32"
assert e["TELEMETRY_ENABLED"] == "false"
assert "SELECT 1" in " ".join(s["postgres"]["healthcheck"]["test"])
assert "sha256sum" in " ".join(s["valkey"]["command"])
assert "REDISCLI_AUTH=" in " ".join(s["valkey"]["healthcheck"]["test"])
assert "canary-valkey" not in " ".join(s["valkey"]["command"])
assert "api/status" in " ".join(s["infisical"]["healthcheck"]["test"])
print("PASS: Compose parity, six required inputs, local bootstrap, one route, network isolation, authenticated checks, image digests")
PY
