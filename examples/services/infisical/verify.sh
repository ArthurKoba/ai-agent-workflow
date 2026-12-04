#!/usr/bin/env bash
# Synthetic source validation; never reads production ENV or volumes.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
umask 077
unset SITE_URL SERVICE_URL_INFISICAL TRUSTED_PROXY_CIDRS INSTANCE_SETUP_TOKEN SERVICE_HEX_32_SETUPTOKEN ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD POSTGRES_USERNAME POSTGRES_DATABASE VALKEY_PASSWORD
cat > "$WORK/fixture.env" <<'ENV'
SERVICE_URL_INFISICAL=https://secrets.example.invalid
SITE_URL=https://obsolete.example.invalid
TRUSTED_PROXY_CIDRS=127.0.0.1/32
INSTANCE_SETUP_TOKEN=synthetic-obsolete-input
SERVICE_HEX_32_SETUPTOKEN=0123456789abcdef0123456789abcdef
ENCRYPTION_KEY=00000000000000000000000000000000
AUTH_SECRET=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
POSTGRES_PASSWORD=canary-postgres
VALKEY_PASSWORD=canary-valkey
ENV
for profile in docker-compose.yaml docker-compose.coolify.yaml; do
  docker compose --env-file "$WORK/fixture.env" -f "$ROOT/$profile" config --format json > "$WORK/$profile.json"
done
for key in TRUSTED_PROXY_CIDRS ENCRYPTION_KEY AUTH_SECRET POSTGRES_PASSWORD VALKEY_PASSWORD; do
  grep -v "^$key=" "$WORK/fixture.env" > "$WORK/missing.env"
  for profile in docker-compose.yaml docker-compose.coolify.yaml; do
    if docker compose --env-file "$WORK/missing.env" -f "$ROOT/$profile" config --quiet >/dev/null 2>&1; then
      printf 'FAIL: %s accepted missing %s\n' "$profile" "$key" >&2
      exit 1
    fi
  done
done
# Neither profile consumes obsolete Resource ENV inputs. The adapter owns
# the generated URL and bootstrap references; standalone ingress supplies an override.
grep -v -E '^(SITE_URL|INSTANCE_SETUP_TOKEN)=' "$WORK/fixture.env" > "$WORK/no-legacy.env"
cp "$WORK/no-legacy.env" "$WORK/empty-legacy.env"
printf 'SITE_URL=\nINSTANCE_SETUP_TOKEN=\n' >> "$WORK/empty-legacy.env"
for profile in docker-compose.yaml docker-compose.coolify.yaml; do
  for state in no empty; do
    docker compose --env-file "$WORK/$state-legacy.env" -f "$ROOT/$profile" config --format json > "$WORK/$profile.$state-legacy.json"
  done
done
cat > "$WORK/standalone-origin.yaml" <<'YAML'
services:
  infisical:
    environment:
      SITE_URL: ${SITE_URL:?}
YAML
docker compose --env-file "$WORK/fixture.env" -f "$ROOT/docker-compose.yaml" -f "$WORK/standalone-origin.yaml" config --format json > "$WORK/standalone-origin.json"
python3 - "$WORK" <<'PY'
import json
import re
import sys
from pathlib import Path
w = Path(sys.argv[1])
a = json.loads((w / "docker-compose.yaml.json").read_text())
b = json.loads((w / "docker-compose.coolify.yaml.json").read_text())
assert b["services"]["infisical"]["environment"].pop("SERVICE_URL_INFISICAL_8080") == "/"
assert b["services"]["infisical"]["environment"].pop("SITE_URL") == "https://secrets.example.invalid"
assert "SITE_URL" not in a["services"]["infisical"]["environment"]
standalone = json.loads((w / "standalone-origin.json").read_text())
assert standalone["services"]["infisical"]["environment"]["SITE_URL"] == "https://obsolete.example.invalid"
assert b["services"]["infisical"]["environment"]["INSTANCE_SETUP_TOKEN"] == "0123456789abcdef0123456789abcdef"
assert "SERVICE_HEX_32_SETUPTOKEN" not in b["services"]["infisical"]["environment"]
assert "INSTANCE_SETUP_TOKEN" not in a["services"]["infisical"]["environment"]
b["services"]["infisical"]["environment"].pop("INSTANCE_SETUP_TOKEN")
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
assert "SITE_URL" not in e
assert "INSTANCE_SETUP_TOKEN" not in e
assert not s["infisical"].get("command") and not s["infisical"].get("entrypoint")
assert not s["infisical"].get("ipc") and not s["infisical"].get("tmpfs")
assert s["infisical"]["healthcheck"]["test"] == ["CMD", "curl", "-fsS", "--max-time", "5", "http://127.0.0.1:8080/api/status"]
for profile in ("docker-compose.yaml", "docker-compose.coolify.yaml"):
    with_legacy = json.loads((w / f"{profile}.json").read_text())
    for state in ("no", "empty"):
        without_legacy = json.loads((w / f"{profile}.{state}-legacy.json").read_text())
        assert without_legacy == with_legacy, (profile, state)
assert e["DB_CONNECTION_URI"] == "postgresql://postgres:canary-postgres@database:5432/postgres"
assert e["REDIS_URL"] == "redis://default:canary-valkey@valkey:6379/0"
assert e["TRUSTED_PROXY_CIDRS"] == "127.0.0.1/32"
assert e["TELEMETRY_ENABLED"] == "false"
assert "SELECT 1" in " ".join(s["postgres"]["healthcheck"]["test"])
assert "sha256sum" in " ".join(s["valkey"]["command"])
assert "REDISCLI_AUTH=" in " ".join(s["valkey"]["healthcheck"]["test"])
assert "canary-valkey" not in " ".join(s["valkey"]["command"])
assert "api/status" in " ".join(s["infisical"]["healthcheck"]["test"])
print("PASS: Compose parity, five required inputs, direct native Coolify origin and setup token, one route, network isolation, authenticated checks, image digests")
PY
