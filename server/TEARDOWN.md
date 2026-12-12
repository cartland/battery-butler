# Tearing Down the AWS Server

How to stop all AWS spending for the Battery Butler server, and how to undo it.

> **Why this doc exists.** The Feb 2026 "hibernation" (PR #794) disabled the six
> server workflows and relabelled the app, but it **did not delete any AWS
> resources**. Only staging was ever destroyed (`server-destroy.yml`, 2026-02-08).
> Dev and prod kept running and billing — about **$122/month** by Dec 2026 —
> while every doc said "AWS infrastructure is not running." Disabling a workflow
> stops *deploys*; it does nothing to what is already deployed. Only
> `terraform destroy` (or deleting resources by hand) stops the bill.

## What exists per environment

Each environment (`dev`, `staging`, `prod`) is one Terraform state in S3 at
`server/<env>/terraform.tfstate`, region **us-west-1**, and holds:

| Resource | Name pattern | Approx. cost |
|---|---|---|
| ECS cluster + Fargate service | `battery-butler-<env>-cluster` | ~$9/mo |
| Network Load Balancer + target group | `bb-<env>-nlb` | ~$16/mo |
| RDS PostgreSQL `db.t3.micro`, 20 GB | `battery-butler-<env>-db` | ~$15/mo |
| Secrets Manager secret (DB credentials) | `battery-butler-<env>-db-credentials-*` | $0.40/mo |
| Public IPv4 addresses (NLB, Fargate task) | — | ~$3.60/mo each |
| VPC, subnets, security groups, IAM roles, log group | `battery-butler-<env>-*` | ~free |

Shared, **outside** any environment's state:

| Resource | Name | Notes |
|---|---|---|
| ECR repository | `battery-butler-server` | Created by `server-build.yml`, not Terraform. Cents/month. |
| S3 state bucket | value of the `TF_STATE_BUCKET` GitHub secret | Cents/month. |
| DynamoDB lock table | `battery-butler-tf-lock` (the `TF_LOCK_TABLE` secret) | Free tier. |
| IAM deploy user / role | `AWS_ACCESS_KEY_ID` or `AWS_DEPLOY_ROLE_ARN` secrets | Free, but a live credential. |

## Two things that block a plain `terraform destroy`

1. **Prod's database has deletion protection** (`deletion_protection =
   var.environment == "prod"` in `terraform/database.tf`). It must be turned off
   first.
2. **Prod requires a final snapshot** (`skip_final_snapshot` is false for prod)
   but the config sets no `final_snapshot_identifier`, so Terraform's own delete
   of the prod DB fails. The fix is to delete the database yourself with the AWS
   CLI, naming the snapshot, and *then* run `terraform destroy` — its refresh sees
   the DB is gone and skips it.

`server-destroy.yml` also refuses `prod` by design, so prod teardown is always a
manual, laptop-run operation. The procedure below treats every environment the
same way so there is one path to follow.

## Procedure (from a laptop)

### 0. Prerequisites

- AWS CLI v2 logged in to the account that owns the resources:
  `aws sts get-caller-identity` must succeed.
- Terraform ≥ 1.2 (`terraform version`).
- A checkout of this repo.

```bash
export AWS_REGION=us-west-1
aws s3 ls | grep -i tf-state          # find the state bucket name
export TF_STATE_BUCKET=<bucket from above>
export TF_LOCK_TABLE=battery-butler-tf-lock
```

### 1. Inventory — see what is actually running

```bash
aws rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus,DeletionProtection]' --output table
aws ecs list-clusters
aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,State.Code]' --output table
aws s3 ls "s3://$TF_STATE_BUCKET/server/" --recursive
```

Tear down each environment that shows up (normally `dev` and `prod`; `staging`
was destroyed 2026-02-08 — skip it if nothing named `staging` appears).

### 2. Per environment: snapshot and delete the database

This is the undo plan: each database leaves a final snapshot you can restore from
(about $0.095/GB-month — 20 GB or less).

```bash
ENV=prod   # then repeat the whole of steps 2–3 with ENV=dev

# prod only: lift deletion protection
aws rds modify-db-instance --db-instance-identifier battery-butler-$ENV-db \
  --no-deletion-protection --apply-immediately

aws rds delete-db-instance --db-instance-identifier battery-butler-$ENV-db \
  --final-db-snapshot-identifier battery-butler-$ENV-final-$(date +%Y%m%d)

aws rds wait db-instance-deleted --db-instance-identifier battery-butler-$ENV-db   # ~5–10 min
```

### 3. Per environment: `terraform destroy` everything else

```bash
cd server/terraform
rm -rf .terraform .terraform.lock.hcl   # fresh init per environment
terraform init \
  -backend-config="bucket=$TF_STATE_BUCKET" \
  -backend-config="key=server/$ENV/terraform.tfstate" \
  -backend-config="region=$AWS_REGION" \
  -backend-config="dynamodb_table=$TF_LOCK_TABLE" \
  -backend-config="encrypt=true"

# ECR is managed outside Terraform; make sure destroy never touches it
terraform state rm aws_ecr_repository.server 2>/dev/null || true

terraform destroy -var-file=environments/$ENV.tfvars -var="image_tag=destroy"
cd -
```

Read the plan before typing `yes`: it should list ECS, the load balancer, the
secret, networking and IAM resources for **`$ENV` only**, and no
`aws_db_instance` (already gone). Always pass `-var-file` — without it Terraform
waits for input while holding the state lock (see `.agent/server.md`).

If `destroy` fails part-way, re-run it; it is idempotent. If it reports a stuck
lock, use the emergency unlock in `.agent/server.md` → "Terraform Operations".

### 4. Shared resources

Do this **after** every environment is destroyed: Terraform reads the ECR repo
through a `data` source, so `terraform destroy` fails if the repo is already gone.

```bash
# Container images (not needed to restore — server-build.yml rebuilds them)
aws ecr delete-repository --repository-name battery-butler-server --force
```

Keep the S3 state bucket and the lock table for now — they cost pennies and the
empty states make a future re-enable a plain `terraform apply`.

Disable or delete the IAM deploy user's access keys (IAM → Users → Security
credentials). They are a live credential for an account with nothing to deploy.
Re-enabling already starts with "rotate AWS IAM credentials".

### 5. Verify

```bash
aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'      # []
aws ecs list-clusters                                                            # no battery-butler clusters
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'     # no bb-* NLBs
aws rds describe-db-snapshots --snapshot-type manual \
  --query 'DBSnapshots[].[DBSnapshotIdentifier,Status]' --output table           # your final snapshots
```

Then check **Billing → Cost Explorer**, grouped by Service, a day later: daily
cost should be near $0 (snapshot storage only). Check other regions in Cost
Explorer too. Set a **Billing → Budgets** alert (e.g. $5/month) so a forgotten
resource is noticed in days, not months.

## Without a laptop (console only)

Same order in the AWS console, region N. California: ECS (delete services, then
clusters) → EC2 Load Balancers and Target Groups → RDS (Modify to remove deletion
protection, then Delete **with a final snapshot**) → Secrets Manager → VPC → ECR.
Terraform state will then be stale; before any future `apply`, run the
`terraform destroy` step above per environment (it will find almost nothing) or
delete the state files from the bucket.

## Undo / re-enable

- Infrastructure: follow "Re-enabling AWS" in `server/README.md`. Terraform
  recreates everything from empty state; `server-build.yml` recreates ECR.
- Data: Terraform creates a fresh, empty database. To bring back old data,
  restore the final snapshot (`aws rds restore-db-instance-from-db-snapshot`)
  and import it into the new instance, or point Terraform at the restored
  instance with `terraform import`.

## Teardown log

| Date | Environment | How | Final snapshot |
|---|---|---|---|
| 2026-02-08 | staging | `server-destroy.yml` | none (non-prod skips it) |
| 2026-12-12 | dev | `terraform destroy` (this procedure) | none |
| 2026-12-12 | prod | `terraform destroy` (this procedure) | taken, then deleted by the owner the same day (the database never had a connection) |

The same day: the ECR repository, Terraform state bucket, lock table, DB-credential secrets and
the deploy IAM user were deleted, and the server deploy workflows were removed from this repo.
