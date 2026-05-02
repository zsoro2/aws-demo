# Deployment Guide

## Architecture Overview

```
You (local machine)
 │
 ├─ 1. zip app + upload to S3
 │
 └─ 2. trigger CodeDeploy
         │
         ├── pulls zip from S3
         │
         ├── deploys to EC2 instance 1
         │     (deregisters from ALB first)
         │
         └── deploys to EC2 instance 2
               (deregisters from ALB first)
```

CodeDeploy deploys one instance at a time (`OneAtATime`). While an instance is being deployed, it is deregistered from the ApplicationLoadBalancer so users never hit it mid-deployment.

## Prerequisites

- `terraform apply` has been run and infrastructure is up
- EC2 instances have the CodeDeploy agent running (installed via user_data)
- The S3 artifact bucket exists (check with `terraform output s3_bucket_name`)

## Step 1 — Zip the app

From the project root:

```bash
cd app && zip -r ../app.zip . -x "node_modules/*" -x ".env" -x "terraform.tfstate" && cd ..
```

This bundles everything in `app/` except `node_modules` (reinstalled on the instance), `.env` (already on the instance from user_data), and the stale `terraform.tfstate`.

## Step 2 — Upload to S3

```bash
aws s3 cp app.zip s3://$(terraform output -raw s3_bucket_name)/app.zip
```

## Step 3 — Trigger deployment

```bash
aws deploy create-deployment \
  --application-name $(terraform output -raw codedeploy_app_name) \
  --deployment-group-name $(terraform output -raw codedeploy_deployment_group) \
  --s3-location bucket=$(terraform output -raw s3_bucket_name),key=app.zip,bundleType=zip \
  --region eu-north-1
```

This returns a deployment ID you can use to monitor progress.

## What happens on each EC2 instance

CodeDeploy runs the lifecycle hooks defined in `app/appspec.yml`. All scripts run as `root`.

| Step | Hook | Script | What it does |
|------|------|--------|-------------|
| 1 | BeforeInstall | `scripts/stop.sh` | Kills any running node process under `/app` |
| 2 | Install | _(CodeDeploy built-in)_ | Copies files from the zip to `/app` |
| 3 | AfterInstall | `scripts/install.sh` | Runs `npm install --production` |
| 4 | ApplicationStart | `scripts/start.sh` | Starts `node src/index.js` in background |
| 5 | ValidateService | `scripts/validate.sh` | Waits 3s, then checks `GET /health` returns 200 |

If any step fails, CodeDeploy automatically rolls back to the previous version.

## Monitoring a deployment

```bash
# Check status
aws deploy get-deployment --deployment-id <DEPLOYMENT_ID> --region eu-north-1 \
  --query 'deploymentInfo.status' --output text

# Watch it live in the console
# https://eu-north-1.console.aws.amazon.com/codesuite/codedeploy/deployments
```

Possible statuses: `Created` → `InProgress` → `Succeeded` (or `Failed`/`Stopped`)

## How the .env file works

The `.env` file is **not** in the deployment zip. It is written by the EC2 user_data script at boot time with the real database credentials (Terraform injects them). CodeDeploy's file copy does not touch it because it only overwrites files that exist in the zip.

## SSH access (for debugging)

If a deployment fails and you need to investigate:

```bash
# SSH to bastion
ssh -i metrics-demo-key.pem ec2-user@$(terraform output -raw bastion_public_ip)

# From bastion, hop to an app instance
ssh -i metrics-demo-key.pem ec2-user@<private-ip>

# Check CodeDeploy agent logs
less /var/log/aws/codedeploy-agent/codedeploy-agent.log

# Check app logs
less /var/log/metrics-demo.log

# Check deployment logs
less /opt/codedeploy-agent/deployment-root/deployment-logs/codedeploy-agent-deployments.log
```

## Quick reference

| Resource | Command |
|----------|---------|
| ALB URL | `terraform output alb_dns_name` |
| S3 bucket | `terraform output s3_bucket_name` |
| Bastion IP | `terraform output bastion_public_ip` |
| SSH command | `terraform output ssh_to_bastion` |
| CodeDeploy app | `terraform output codedeploy_app_name` |
| Deployment group | `terraform output codedeploy_deployment_group` |
