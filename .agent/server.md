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

> **Note:** AWS is hibernated. The URLs in gradle.properties and GitHub secrets
> point to endpoints that are (or, once `server/TEARDOWN.md` is run, will be) gone. Only GrpcLocal mode works.

Server URLs (prod and dev) flow through the system as follows:

**Source of truth:** GitHub secrets `PRODUCTION_SERVER_URL` and `DEV_SERVER_URL`, auto-synced from terraform output after each deploy.

**How it propagates:**
1. Terraform creates NLB → deploy workflows capture `nlb_dns_name` → `gh secret set PRODUCTION_SERVER_URL` / `DEV_SERVER_URL`
2. CI workflows set `ORG_GRADLE_PROJECT_PRODUCTION_SERVER_URL` and `ORG_GRADLE_PROJECT_DEV_SERVER_URL` env vars from the secrets
3. Gradle reads them as project properties → `data-network/build.gradle.kts` generates `BuildConfig.kt` with both constants
4. Code accesses via `BuildConfig.PRODUCTION_SERVER_URL` and `BuildConfig.DEV_SERVER_URL`

**DI pattern for modules without data-network dependency:**
- `ProductionServerUrl` and `DevServerUrl` data classes (in `domain/model/`) wrap the URLs for type-safe injection
- `AppComponent` (Android/Desktop) and `NativeComponent` (iOS) provide both from BuildConfig
- ViewModels and other components receive them via constructor injection

**DataMode variants:**
- `DataMode.None` — Device only, no backend (default)
- `DataMode.LabsProd(url)` — Production (Labs REST backend, prod channel)
- `DataMode.LabsStaging(url)` — Staging (Labs REST backend, staging channel)
- `DataMode.Mock` — Offline mock data
- `DataMode.GrpcAws(url)` — legacy own-backend prod server (AWS, hibernated)
- `DataMode.GrpcDev(url)` — legacy own-backend dev server (AWS, hibernated)
- `DataMode.GrpcLocal(url)` — legacy own-backend local development server

Settings UI shows **Device only / Production / Staging / Mock** by default, in that order. The
three legacy `Grpc*` variants are hidden behind `FeatureFlag.LEGACY_DATA_MODES` (disabled by
default in both `AppComponent` and `NativeComponent` — see `bb-data-location-rename` history in
`TODO.md`); enable that flag locally to surface them for AWS-backend debugging.

**Key rules:**
- **NEVER hardcode NLB hostnames** in Kotlin source — use `BuildConfig.PRODUCTION_SERVER_URL` / `BuildConfig.DEV_SERVER_URL` or `ProductionServerUrl` / `DevServerUrl`
- `gradle.properties` has fallback values for local dev only; CI always overrides from secrets
- `release-android.yml` validates server connectivity before uploading to Play Store
- When adding a new DataMode variant, update all `when` branches (check: DelegatingGrpcClient, DelegatingRemoteDataSource, DynamicDatabaseProvider, DataStoreDataModeRepository, SettingsContent, DebugDataModeReceiver, DataModeTest) and `SettingsViewModel.availableDataModes`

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
