# Battery Butler Server (AWS Deployment)

> **STATUS: TORN DOWN (2026-12-12)**
> The AWS deployment (dev + prod) was destroyed and the deploy workflows, scripts and
> skills were removed from this repo. The server runs locally only; the apps sync
> through the Labs backend. See [TEARDOWN.md](TEARDOWN.md) and "Restoring AWS" below.

This directory contains the gRPC Server application and the Infrastructure-as-Code (Terraform) to deploy it to AWS.

## Architecture

The server is deployed as a containerized microservice on **AWS Fargate** (Serverless Compute).

- **Registry**: Amazon ECR (stores Docker images built by Jib, managed outside Terraform).
- **Compute**: AWS ECS Cluster + Fargate Service (runs the container).
- **Network**: VPC with Public Subnets across 2 AZs.
- **Load Balancer**: Network Load Balancer (NLB) forwarding TCP port 80 to gRPC port 50051.
- **Database**: Amazon RDS (PostgreSQL) - `db.t3.micro`.
- **Secrets**: Database credentials managed via AWS Secrets Manager.

## Former Deployment Pipeline

Until 2026-12-12 the server was built once and promoted dev → staging → prod by six GitHub
workflows (`server-build`, `server-deploy-staging`, `server-deploy-prod`, `server-destroy`,
`server-rollback`, `release-server`) plus `scripts/release-server.sh`,
`scripts/promote-server.sh` and `scripts/deploy-status.sh`. All of them were removed with the
teardown; they were last on `main` at `cd19ea32` if they are ever needed again.

## IAM Permissions

The IAM policy is documented in `server/iam_policy.json`. This file is the source of truth but must be **manually synced to AWS Console** when updated. Key notes:

- ECR is managed outside Terraform (created by AWS CLI in build job, read via `data` source)
- Terraform tag operations require both `TagResource` and `UntagResource` permissions
- Inline IAM policies require `iam:PutRolePolicy`, `iam:GetRolePolicy`, `iam:DeleteRolePolicy`

## Terraform

### Configuration

Environment-specific settings are in `terraform/environments/`:
- `dev.tfvars` - Minimal resources for development
- `staging.tfvars` - Mid-tier for pre-production testing
- `prod.tfvars` - Production configuration

All currently use `db.t3.micro` for AWS free-tier compatibility.

### Manual Deployment (Local)

Requires [Terraform](https://developer.hashicorp.com/terraform/downloads) and AWS CLI (`aws configure`).

```bash
cd server/terraform
terraform init \
  -backend-config="bucket=YOUR_BUCKET" \
  -backend-config="key=server/dev/terraform.tfstate" \
  -backend-config="region=us-west-1" \
  -backend-config="dynamodb_table=battery-butler-tf-lock" \
  -backend-config="encrypt=true"

terraform apply -var-file=environments/dev.tfvars -var="image_tag=latest-dev"
```

## Docker (Jib)

This project uses [Jib](https://github.com/GoogleContainerTools/jib) to build optimized Docker images without a Docker daemon.

- **Check Configuration**: `server/app/build.gradle.kts`
- **Build to Daemon (Local)**: `./gradlew :server:app:jibDockerBuild`
- **Build to Registry (Remote)**: `./gradlew :server:app:jib`
- **Build to Tarball (Local Debug)**: `./gradlew :server:app:jibBuildTar`

## AWS Glossary

- **VPC (Virtual Private Cloud)**: A private network for your resources.
- **ECS (Elastic Container Service)**: Orchestrator that runs Docker containers.
- **Fargate**: Serverless compute engine for ECS.
- **ECR (Elastic Container Registry)**: Docker image storage.
- **RDS (Relational Database Service)**: Managed PostgreSQL database.
- **NLB (Network Load Balancer)**: Distributes TCP traffic to ECS tasks.
- **IAM (Identity and Access Management)**: Manages permissions.
- **AZ (Availability Zone)**: Distinct data centers within an AWS Region.
- **S3 (Simple Storage Service)**: Object storage for Terraform state.

## Tearing Down

Done on 2026-12-12 — see [TEARDOWN.md](TEARDOWN.md) for the procedure and the log. Lesson:
disabling workflows stops deploys, not spending.

## Restoring AWS

Nothing survives to restore from: the Terraform state bucket, lock table, ECR images, deploy
IAM user and the prod database (and its final snapshot) are all gone. Restoring means starting
fresh:

1. Create a new state bucket + lock table and deploy credentials, and set the GitHub secrets.
2. Recover the deploy workflows and scripts from git history (`git show cd19ea32:<path>`).
3. `terraform apply` dev from `server/terraform/`, then promote to prod.
4. Re-add a gRPC AWS data mode to the apps if they should use it (removed 2026-12-12).
