# Server Deployment & Configuration

Deployment pipeline, URL management, secrets, and AWS infrastructure.

> **Parent doc:** See `project.md` for architecture and `AGENTS.md` for workflow rules.

## Server Deployment

> **TORN DOWN (2026-12-12):** the AWS stack (dev + prod: ECS, NLBs, RDS, ECR, Terraform
> state bucket and lock table) was destroyed, and the server deploy workflows, scripts and
> skills were removed from this repo. The server runs **locally only** (`/run-server`); the
> apps sync through the Labs backend. Nothing in this repo deploys a server any more.

What remains for reference: `server/terraform/` (the infrastructure definition),
`server/TEARDOWN.md` (how it was taken down, and what restoring would take) and
`server/iam_policy.json`. Restoring AWS would mean re-bootstrapping the state bucket, lock table
and deploy credentials, and recovering the deploy workflows from git history (they were last on
`main` at `cd19ea32`).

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
