# Infisical: self-hosted Secrets Manager

One Git-backed Application, three persistent services: Infisical, dedicated PostgreSQL and Valkey. No additional proxy, shared DB, host privileges or host-published service ports. The standalone base is independent of Coolify; the adapter extends it. **Pinned base runtime qualified; native Coolify generated-token and secret-consumer acceptance are separate gates.**

Upstream [Docker Compose guide](https://infisical.com/docs/self-hosting/deployment-options/docker-compose) uses PostgreSQL and Redis. This preset intentionally retains Valkey; qualify its compatibility with the actual pinned Infisical release before adopting it. Minimum upstream recommendation for the complete stack: 2 CPU / 4 GB RAM / 20 GB disk; recommended 4 CPU / 8 GB RAM / 50 GB+ disk. These are host capacity recommendations, not dedicated volume sizes.

## Install / deploy

Copy the reviewed example into the owning repository, record the source revision, and use that copy. For Coolify configure Base Directory to the copied directory, Compose Location `/docker-compose.coolify.yaml`, and Watch Paths to that directory. Use one HTTPS route on `infisical:8080`; `SERVICE_URL_INFISICAL_8080: /` is the only magic route. Do not manually fill generated URL/FQDN values. Keep automatic deployment off until prerequisites and the fresh parser have been accepted.

`SITE_URL` is required in the platform-neutral base. Docker Compose expands the required variables of the base before merging an extends override. In Coolify set the Resource ENV `SITE_URL` to a nonliteral reference to the canonical generated `SERVICE_URL_INFISICAL` (for example `$SERVICE_URL_INFISICAL`), not a second independently operated domain. Validate that the exact deployed Coolify parser and dotenv writer resolve it to the external HTTPS origin without the internal port. If this binding is unsupported, use an explicit origin only after agreeing that fallback. Generic deployments provide SITE_URL directly.

## Inputs and ownership

| Resource key | Required / default | Owner |
| --- | --- | --- |
| SITE_URL | required absolute origin | standalone operator or derived Coolify URL |
| TRUSTED_PROXY_CIDRS | required exact proxy sources | deployment network owner |
| POSTGRES_USERNAME | postgres | dedicated database |
| POSTGRES_DATABASE | postgres | dedicated database |
| POSTGRES_PASSWORD | required secret | dedicated database |
| VALKEY_PASSWORD | required secret | dedicated cache |
| ENCRYPTION_KEY | required secret, 16 random bytes hex | Infisical encryption root |
| AUTH_SECRET | required secret, 32 random bytes base64 | Infisical signing/session root |

Four independent steady-state secret values are required. First-admin bootstrap is not a permanent operator credential. In Coolify it uses a native resource-local generated variable, not a Shared Variable. No extra DB_CONNECTION_URI, REDIS_URL, generated credential or cache username input. Compose derives the connection URLs. Database names/usernames and passwords used inside URI strings must be URL-safe; generate the new DB/cache passwords as random hex. The four steady-state secrets are Runtime=true / Buildtime=false; use protected scope and references with service-qualified names if shared across resources. Never use Infisical to supply its own startup credentials. Generate and store secrets through an approved restricted operator path; never print them to agent-visible logs or commit real .env files.

Use a narrow trusted proxy allowlist derived from the actual deployment network, not all private CIDRs.

## First-admin setup

Infisical v0.167.17 supports an optional `INSTANCE_SETUP_TOKEN` of 6–32 characters. The standalone base has no setup-token input and publishes no host ports; keep first-admin ingress restricted until initialization, or supply an explicit temporary token through an operator-owned standalone override. Only the Coolify adapter maps the upstream key to `${SERVICE_HEX_32_SETUPTOKEN}`. Coolify 4.7.10 generates 16 random bytes as a 32-character hexadecimal string in the Application's own Environment Variables and reuses the saved value on redeploy. The identifier is a single token (`SETUPTOKEN`). Set its generated Resource ENV flags to Runtime=true / Buildtime=false. No custom entrypoint, temporary file, additional service or Shared Variable is needed.

The owner obtains the generated value from the Application Environment Variables in their own private UI, then enters it in the first-admin signup form. Never disclose it through agent output or logs. Infisical ignores the token after initialization. Coolify does not automatically delete generated variables after signup. Once first-admin setup is accepted, a deliberate follow-up can remove the Compose mapping and then retire the generated variable; for an empty-state recovery, restore the gate or restrict ingress before exposure. Do not expose a publicly accessible, uninitialized instance without setup protection.

For upgrades from the previous preset, the old external `INSTANCE_SETUP_TOKEN` Resource ENV / Shared source are obsolete. Confirm the native mapping is actually used, check reverse dependencies, and retire only those stale entries via supported administrative operations. If deletion is conservatively rejected because the upstream destination still exists, retain the stale record until safe retirement or a separately tested correction to dependency analysis. Preserve the four persistent secret references.

## Runtime contract

- Images are versioned and pinned to registry digests. Retain the upstream image's startup/migration procedure and non-root Infisical user. No manual SQL schema creation.
- PostgreSQL uses a single dedicated initial database role, as in the original preset. Its healthcheck authenticates a query. Startup ENV initializes an empty volume only; it does not rotate existing DB credentials.
- Valkey creates a private owner-only ACL file with a password hash, never a password in server arguments. The known cache UID/GID and AOF data volume must pass actual image validation.
- Only Infisical attaches to both ingress/default and internal data networks. PostgreSQL/Valkey stay on the internal data network. The stable database alias belongs to PostgreSQL alone.
- Keep optional product telemetry disabled for the secret store. No new SMTP, SSO or KMS integration is required for basic operation.

## Validation and recovery

Run `bash verify.sh` with Docker Compose using synthetic values. It checks both profiles, six required inputs, native generated-token mapping independent of the obsolete external input, parity, route, topology, image pins and checks. This is not a native parser or runtime test.

Qualification on Docker Compose 5.7.0 (synthetic isolated stack): the pinned PostgreSQL/Valkey/Infisical images started; all three healthchecks passed. The cache uses the image-supported `REDISCLI_AUTH` variable in its probe, and the ACL was verified owner-only with authentication required. Force-recreation of the three services using the same two volumes returned all services healthy; the database schema remained populated and `/api/status` returned HTTP 200. Initial-admin API protection, secret CRUD, Universal Auth, native Coolify parsing and backup/restore remain acceptance gates.

Before deployment acceptance: inspect a fresh Coolify resource and its effective Compose (all three services, network isolation, two volumes, six required keys, two defaults, one resource-local generated bootstrap value, one route, runtime-only credentials and the actual SITE_URL). Check dependency startup, real authentication, Valkey AOF and ownership, Infisical status, initial-admin protection, secret creation/read, Universal Auth and least privilege. Verify restart/redeploy, TLS route and provider error handling using synthetic data before connecting any consumers.

Restore requires the PostgreSQL backup **and** the original encryption and auth material. Store recovery material and backup credentials independently of Infisical. Record physical volume identity; test restore with a synthetic secret. Do not migrate existing live consumers before this acceptance. Schema migrations can be forward-only; a Git rollback alone is not data recovery.

Sources: [Coolify generated stack values](https://coolify.io/docs/applications/builds/docker-compose#generated-stack-values), [upstream env contract](https://infisical.com/docs/self-hosting/configuration/envars), [release migrations](https://upgrade.infisical.com/), [Coolify secret-manager integration](https://coolify.io/docs/integrations/security/using-secret-managers).
