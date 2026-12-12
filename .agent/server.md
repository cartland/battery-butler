# Server Deployment & Configuration

Deployment pipeline, URL management, secrets, and AWS infrastructure.

> **Parent doc:** See `project.md` for architecture and `AGENTS.md` for workflow rules.

## Server Deployment

> **HIBERNATED (Feb 2026):** Server workflows are disabled via GitHub
> (`gh workflow disable`). Server runs locally only. Disabling workflows did **not**
> delete AWS resources — dev and prod kept billing until torn down per
> `server/TEARDOWN.md`. See server/README.md.

Multi-environment deployment pipeline: dev -> staging -> prod. Same Docker image SHA promoted through environments.

**Deployment rules:**
- **All deploys go to dev first.** Never deploy directly to prod.
- **Prod is always a promotion from dev.** Use `./scripts/promote-server.sh` (or `/promote-server`) to promote the dev image to prod. This ensures prod only runs images that have been validated on dev.

**Workflows:**
- `server-build.yml` -- Auto-deploys to dev on push to main (server changes), syncs `DEV_SERVER_URL` secret
- `server-deploy-staging.yml` -- Manual trigger with `image_tag` input
- `server-deploy-prod.yml` -- Manual trigger with approval gate, syncs `PRODUCTION_SERVER_URL` secret
- `server-destroy.yml` -- Tear down staging/dev infrastructure
- `server-rollback.yml` -- Emergency rollback

**Deploy commands:**
```bash
# Check what's deployed right now
./scripts/deploy-status.sh

# Promote to staging
gh workflow run server-deploy-staging.yml -f image_tag=<sha>

# Promote to prod (requires approval)
gh workflow run server-deploy-prod.yml -f image_tag=<sha>

# Test endpoints
grpcurl -plaintext -proto protos/com/chriscartland/batterybutler/protos/battery_service.proto \
  <nlb-dns>:80 com.chriscartland.batterybutler.proto.BatteryService/GetServerStatus

# Run E2E tests against a live environment
E2E_SERVER_URL=http://<nlb-dns>:80 ./scripts/e2e-tests.sh --remote
```

**Deployment observability:**
- `./scripts/deploy-status.sh` -- Shows image tag, status, commit, and drift warnings for each environment
- GitHub commit statuses (`deploy/dev`, `deploy/staging`, `deploy/prod`) -- Annotated on each commit after deploy, visible on GitHub commit pages
- Deploy workflows always check prod vs dev drift (run `deploy-status.sh` at session start)

**Key architecture decisions:**
- ECR is managed outside terraform (data source, not resource) to avoid state lock issues
- Each environment has separate terraform state (`server/{env}/terraform.tfstate`)
- Concurrency groups prevent parallel deploys to same environment
- IAM permissions documented in `server/iam_policy.json` -- update AWS Console manually when changed
- Deploy workflows auto-sync NLB hostname to GitHub secrets (`PRODUCTION_SERVER_URL`, `DEV_SERVER_URL`)
- `release-android.yml` validates server connectivity before Play Store upload

**AWS free-tier limitations:**
- Only `db.t3.micro` RDS instances allowed
- Max 2 RDS instances -- can't run dev + staging + prod simultaneously (staging destroyed to stay within limit)
- Use `server-destroy.yml` to tear down unused non-prod environments
- Prod cannot be destroyed by workflow (blocked, plus RDS deletion protection). Full teardown of any environment: `server/TEARDOWN.md`

## Server URL Management

The mobile apps no longer carry any AWS server URL. The AWS stack was torn down on 2026-12-12, and
the `GrpcAws` / `GrpcDev` data modes, the `ProductionServerUrl` / `DevServerUrl` types, and the
`BuildConfig.PRODUCTION_SERVER_URL` / `DEV_SERVER_URL` constants were removed with it. The apps sync
through the Labs backend (`LABS_PROD_URL` / `LABS_STAGING_URL`).

**DataMode variants:**
- `DataMode.None` — Device only, no backend
- `DataMode.LabsProd(url)` — Production (Labs REST backend, prod channel)
- `DataMode.LabsStaging(url)` — Staging (Labs REST backend, staging channel)
- `DataMode.Mock` — Offline mock data
- `DataMode.GrpcLocal(url)` — legacy own-backend local development server

Settings UI shows **Device only / Production / Staging / Mock** by default, in that order.
`GrpcLocal` is hidden behind `FeatureFlag.LEGACY_DATA_MODES` (disabled by default in both
`AppComponent` and `NativeComponent`); enable that flag locally to run against a server on your
machine. An install that still has `grpc_aws` / `grpc_dev` stored opens on the default mode
(`DataStoreDataModeRepository`); its old local database file is left on disk untouched.

**Key rules:**
- **NEVER hardcode server hostnames** in Kotlin source — use the `BuildConfig.LABS_*` values
- When adding a new DataMode variant, update all `when` branches (check: DelegatingGrpcClient, DelegatingRemoteDataSource, DynamicDatabaseProvider, DataStoreDataModeRepository, SettingsContent, DebugDataModeReceiver, DataModeTest), the Swift `SettingsDisplay` / `SettingsScreen` switches, and `SettingsViewModel.availableDataModes`

## Secrets Management

**GitHub Secrets** (write-only — values can't be read back):
- `GEMINI_API_KEY` — Gemini AI API key, written to `local.properties` during Android release builds
- `E2E_TEST_TOKEN` — Pre-seeds synthetic auth session on dev server
- `PRODUCTION_SERVER_URL` — Auto-synced from terraform after each deploy
- `DEV_SERVER_URL` — Auto-synced from terraform after each dev deploy
- `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` — Android signing
- `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` — Play Store upload

## Terraform Operations

- **Always** use `-var-file` when running terraform commands — omitting it causes terraform to hang waiting for input, holding the state lock until timeout.
- DynamoDB lock key format: `{bucket-name}/{state-key}` (full S3 path). Used for manual lock removal.
- `terraform state show` acquires locks and may not release cleanly on failure.
- Each environment has separate terraform state: `server/{env}/terraform.tfstate`.
- Environment configs: `server/terraform/environments/{dev,staging,prod}.tfvars` — all use `db.t3.micro` for free-tier.

**Useful terraform commands:**
```bash
# Emergency unlock — find lock key format: {bucket}/{state-key}
aws dynamodb delete-item --table-name <lock-table> \
  --key '{"LockID":{"S":"<bucket>/<state-key>"}}'

# Get dev NLB URL
aws elbv2 describe-load-balancers --region us-west-1 \
  --query 'LoadBalancers[?contains(LoadBalancerName, `dev`)].DNSName' --output text
```

**Local secrets** in `local.properties` (gitignored) — can get overwritten by IDE/Gradle:
- Back up important keys to macOS Keychain:
  ```bash
  # Save
  security add-generic-password -a "KEY_NAME" -s "battery-butler" -w "value" -U
  # Retrieve
  security find-generic-password -a "KEY_NAME" -s "battery-butler" -w
  ```
- Currently stored in Keychain: `GEMINI_API_KEY`
