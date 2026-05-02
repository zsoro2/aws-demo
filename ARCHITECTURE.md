# Architecture

## Overview

A Node.js API running on AWS, fully provisioned with Terraform. The app serves data from a PostgreSQL database through a load-balanced pair of EC2 instances, with automated deployments via CodeDeploy.

```
         ┌─────────────────────────────────────────────────────────┐
         │                        VPC (10.0.0.0/16)                │
         │                                                         │
         │   Public Subnets                Private Subnets         │
         │   ┌──────────────┐              ┌──────────────┐        │
         │   │  10.0.1.0/24 │              │  10.0.3.0/24 │        │
         │   │  (eu-north-1a)│              │  (eu-north-1a)│        │
         │   │              │              │              │        │
         │   │  ALB ────────┼──────────┐   │  RDS         │        │
         │   │  Bastion     │          │   │  PostgreSQL  │        │
         │   │  EC2 App 1   │          │   │              │        │
         │   └──────────────┘          │   └──────────────┘        │
         │   ┌──────────────┐          │   ┌──────────────┐        │
         │   │  10.0.2.0/24 │          │   │  10.0.4.0/24 │        │
         │   │  (eu-north-1b)│          │   │  (eu-north-1b)│        │
         │   │              │          │   │              │        │
         │   │  EC2 App 2   │──────────┘   │              │        │
         │   │              │              │              │        │
         │   └──────────────┘              └──────────────┘        │
         └─────────────────────────────────────────────────────────┘
                     │
              Internet Gateway
                     │
                 Internet
```

## Network

| Resource | CIDR | AZ | Purpose |
|----------|------|----|---------|
| VPC | 10.0.0.0/16 | - | Isolated network, ~65k IPs |
| Public Subnet A | 10.0.1.0/24 | eu-north-1a | ALB, Bastion, EC2 app instances |
| Public Subnet B | 10.0.2.0/24 | eu-north-1b | ALB, EC2 app instances |
| Private Subnet A | 10.0.3.0/24 | eu-north-1a | RDS |
| Private Subnet B | 10.0.4.0/24 | eu-north-1b | RDS |

Public subnets have a route to the Internet Gateway. EC2 instances live in public subnets so they can reach the internet (install packages, phone home to CodeDeploy) without a NAT Gateway.

Private subnets have no internet route. RDS lives here and is only reachable from within the VPC.

## Traffic Flow

```
User's browser
     │
     │  HTTP :80
     ▼
┌─────────┐
│   ALB   │  Application Load Balancer (public subnets)
└────┬────┘  Only accepts port 80 from 0.0.0.0/0
     │
     │  :3000 (from ALB SG only)
     ▼
┌─────────┐
│   EC2   │  Node.js app (public subnets, managed by ASG)
└────┬────┘  Only accepts port 3000 from ALB + port 22 from Bastion
     │
     │  :5432 (from App SG only)
     ▼
┌─────────┐
│   RDS   │  PostgreSQL 17 (private subnets)
└─────────┘  Only accepts port 5432 from EC2
```

Each layer only accepts traffic from the layer above it. RDS has no path from the internet at all.

## Security Groups (firewall chain)

| Security Group | Inbound | From |
|---------------|---------|------|
| ALB SG | TCP 80 | 0.0.0.0/0 (internet) |
| App SG | TCP 3000 | ALB SG |
| App SG | TCP 22 | Bastion SG |
| DB SG | TCP 5432 | App SG |
| Bastion SG | TCP 22 | 0.0.0.0/0 (internet) |

All security groups allow unrestricted egress (outbound).

## Compute

**Auto Scaling Group** manages 1-3 EC2 instances (default: 2) using a launch template. Instances run Amazon Linux 2023 on t3.micro.

On first boot, `user_data` runs:
1. Installs Node.js 20
2. Installs the CodeDeploy agent
3. Writes `/app/.env` with DB credentials (injected by Terraform)
4. Starts a placeholder health server on port 3000

The placeholder keeps instances healthy in the ALB until a real deployment happens.

**Bastion host** is a standalone t3.micro in public subnet A. Used to SSH into app instances for debugging.

## Database

RDS PostgreSQL 17 on db.t3.micro with 20GB storage. Single-AZ (no standby replica). Lives in private subnets, only reachable from EC2 instances via the App security group.

Credentials are set via `terraform.tfvars` and injected into the EC2 `.env` file at boot time.

## Storage

S3 bucket (`metrics-demo-artifacts-<account-id>`) stores the zipped app artifact. All public access is blocked. EC2 instances have an IAM policy allowing `s3:GetObject` and `s3:ListBucket`.

## Deployment (CodeDeploy)

CodeDeploy is configured for in-place deployments with ALB traffic control. During a deployment, each instance is:

1. Deregistered from the ALB (no traffic sent to it)
2. Stopped (`scripts/stop.sh`)
3. Updated (files copied from S3 zip to `/app`)
4. Dependencies installed (`scripts/install.sh`)
5. Started (`scripts/start.sh`)
6. Health-checked (`scripts/validate.sh`)
7. Re-registered in the ALB

Instances are deployed one at a time (`OneAtATime`), so the app stays available throughout. Automatic rollback triggers on failure.

See [DEPLOYMENT.md](DEPLOYMENT.md) for step-by-step deploy instructions.

## SSH Access

```
Your machine
     │
     │  SSH :22 (metrics-demo-key.pem)
     ▼
┌──────────┐
│ Bastion  │  Public subnet A
└────┬─────┘
     │
     │  SSH :22 (same key)
     ▼
┌──────────┐
│  EC2 App │  Public subnets (port 22 only from Bastion SG)
└──────────┘
```

The SSH key pair is generated by Terraform and saved as `metrics-demo-key.pem` in the project directory.

## IAM Roles

| Role | Attached To | Permissions |
|------|------------|-------------|
| EC2 Role | App instances (via instance profile) | CloudWatch agent, SSM core, S3 read (artifact bucket) |
| CodeDeploy Role | CodeDeploy service | AWS managed `AWSCodeDeployRole` |

## File Structure

```
terraform-aws/
├── main.tf              # All infrastructure resources
├── variables.tf         # Input variables with defaults
├── terraform.tfvars     # Variable values (not in git)
├── outputs.tf           # Useful values after apply
├── ARCHITECTURE.md      # This file
├── DEPLOYMENT.md        # How to deploy
├── metrics-demo-key.pem # SSH key (not in git)
└── app/
    ├── appspec.yml      # CodeDeploy lifecycle config
    ├── package.json     # Node.js dependencies
    ├── src/
    │   ├── index.js     # Express API (GET /health, GET /instances)
    │   └── seed.js      # Creates table + sample data
    └── scripts/
        ├── stop.sh      # Kill running node process
        ├── install.sh   # npm install --production
        ├── start.sh     # Start the app
        └── validate.sh  # Check /health returns 200
```
