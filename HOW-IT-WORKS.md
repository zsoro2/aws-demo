# How This Whole Thing Builds Up

If you're coming from DigitalOcean, think of this as going from one Droplet with everything on it to a multi-layer setup where networking, compute, database, and load balancing are all separate pieces. AWS makes you wire them together yourself.

Here's the order everything gets created and why.

---

## 1. VPC — Your own private network

On DigitalOcean you just create a Droplet and it gets an IP. On AWS, you first create a **VPC** (Virtual Private Cloud) — your own isolated network. Nothing exists outside of it. Nothing can get in or out unless you explicitly allow it.

We give it a CIDR block of `10.0.0.0/16`, which means we have ~65,000 private IP addresses to work with inside this network.

## 2. Subnets — Slicing the network into smaller pieces

Inside the VPC we carve out 4 smaller networks called **subnets**:

| Subnet | CIDR | AZ | Public? | What lives here |
|--------|------|----|---------|----------------|
| public-a | 10.0.1.0/24 | eu-north-1a | Yes | ALB, Bastion, App EC2 |
| public-b | 10.0.2.0/24 | eu-north-1b | Yes | ALB, App EC2 |
| private-a | 10.0.3.0/24 | eu-north-1a | No | RDS PostgreSQL |
| private-b | 10.0.4.0/24 | eu-north-1b | No | RDS PostgreSQL |

Why 2 of each? AWS requires resources like the ALB and RDS to span at least 2 Availability Zones (think: 2 different data centers). If one goes down, the other keeps running.

**Public** subnets give instances a public IP so they can talk to the internet.
**Private** subnets don't — anything in there is hidden from the outside world.

## 3. Internet Gateway + Route Table — Connecting to the internet

The VPC is completely isolated by default. We attach an **Internet Gateway** — this is the door between your VPC and the internet.

But just having a door isn't enough. We need a **Route Table** that says: "any traffic going to `0.0.0.0/0` (anywhere on the internet) should go through the Internet Gateway." We attach this route table to the two public subnets. That's literally what makes them "public."

The private subnets don't get this route table, so they have no path to the internet at all. That's why RDS is safe in there.

On DigitalOcean this is all invisible — every Droplet can reach the internet by default. On AWS you build the road yourself.

## 4. Security Groups — Bouncers at every door

A security group is a firewall, but it's not a wall around the whole VPC. It's a **bouncer standing at each individual resource's door**, deciding what traffic gets in.

We create 4 of them, chained together:

**ALB Security Group** — attached to the Load Balancer
- Lets in: TCP port 80 from `0.0.0.0/0` (HTTP from anywhere on the internet)
- This is the only thing directly facing the internet

**App Security Group** — attached to the EC2 instances running Node.js
- Lets in: TCP port 3000, but ONLY from the ALB security group
- Lets in: TCP port 22, but ONLY from the Bastion security group
- Random person on the internet cannot hit port 3000 directly — there's no rule for it

**DB Security Group** — attached to the RDS PostgreSQL instance
- Lets in: TCP port 5432, but ONLY from the App security group
- The database is double-protected: it's in a private subnet AND only accepts connections from the app instances

**Bastion Security Group** — attached to the bastion EC2
- Lets in: TCP port 22 from `0.0.0.0/0` (SSH from anywhere)
- This is your entry point for debugging

The chain looks like this:

```
Internet → ALB (port 80) → EC2 App (port 3000) → RDS (port 5432)
                              ↑
                Bastion (port 22) ← You (SSH)
```

Each layer only trusts the layer directly above it. There is no way to reach RDS from the internet — you'd have to go through the ALB, then through the EC2, and neither of those forwards database traffic.

## 5. RDS PostgreSQL — The database

First we create a **DB Subnet Group** — this tells AWS which subnets the database is allowed to live in. We point it at the two private subnets, so PostgreSQL is placed inside the private network with no public access.

Then we create the actual **RDS instance**:
- PostgreSQL 17 on `db.t3.micro` (free tier)
- 20GB storage
- Attached to the DB security group (only app instances can connect)
- `publicly_accessible = false` — belt and suspenders, even though it's already in a private subnet

On DigitalOcean this is like a Managed Database, except you also control which network it lives in and exactly who can connect.

## 6. SSH Key Pair — How you log in

Terraform generates an RSA key pair. The public key goes to AWS (so EC2 instances trust it), the private key gets saved as `metrics-demo-key.pem` in your project directory. Same key works for the bastion and app instances.

## 7. IAM — Who is allowed to do what

On DigitalOcean, a Droplet can't really talk to other DigitalOcean services unless you give it an API token. On AWS, the equivalent is **IAM** (Identity and Access Management). It's how you give EC2 instances (or any service) permission to use other AWS services.

There are three concepts:

**IAM Role** — an identity that a service can "wear." It doesn't belong to a person, it belongs to a service. Think of it as a badge that says "I'm allowed to do certain things."

**IAM Policy** — the actual list of permissions. "You can read from this S3 bucket." "You can write to CloudWatch." A policy gets attached to a role.

**Instance Profile** — a wrapper that lets EC2 actually use a role. EC2 can't reference a role directly, it references an instance profile which holds the role. It's annoying but that's how AWS works.

We create two roles:

**EC2 Role** — worn by the app instances. It has these policies attached:
- `CloudWatchAgentServerPolicy` — lets instances send logs/metrics to CloudWatch
- `AmazonSSMManagedInstanceCore` — lets instances use SSM Session Manager (an alternative way to connect without SSH)
- Custom S3 policy — lets instances run `aws s3 cp` to pull `app.zip` from our specific S3 bucket. Without this, the `aws s3 cp` command on the instance would get "Access Denied"

The role also has a **trust policy** that says "EC2 instances are allowed to assume this role." Without that, even if the permissions exist, EC2 wouldn't be allowed to use them.

**CodeDeploy Role** — worn by the CodeDeploy service. It has the AWS managed `AWSCodeDeployRole` policy which gives CodeDeploy permission to talk to EC2, ASG, ALB, and S3 during deployments. Without this role, CodeDeploy couldn't deregister instances from the ALB or tell the ASG what's happening.

Here's how it flows:

```
EC2 instance boots up
     │
     └── "I have instance profile metrics-demo-ec2-profile"
              │
              └── which contains role metrics-demo-ec2-role
                       │
                       ├── Policy: I can read from S3 bucket metrics-demo-artifacts-*
                       ├── Policy: I can write to CloudWatch
                       └── Policy: I can use SSM
                       
                       So when the instance runs:
                         aws s3 cp s3://bucket/app.zip /tmp/app.zip
                       AWS checks the role → finds the S3 policy → allows it
```

If you removed the S3 policy, that same `aws s3 cp` command would return "Access Denied." The instance can only do what its policies explicitly allow.

## 8. Bastion Host — Your SSH entry point

A tiny `t3.micro` EC2 in public subnet A. Its only job is to let you SSH in, then hop to the app instances. It has a public IP and port 22 open to the world.

On DigitalOcean you'd just SSH straight into your Droplet. Here, the app instances only allow SSH from the bastion's security group, so you have to go through it:

```
Your laptop → Bastion (public) → App EC2 (port 22 from bastion only)
```

## 9. EC2 Instances — Where the Node.js app runs

We don't create EC2 instances directly. Instead we create two things:

**Launch Template** — a blueprint that says: use this AMI (Amazon Linux 2023), this instance type (t3.micro), this security group, this key pair, and run this startup script (user_data).

The `user_data` script runs once on first boot:
1. Installs Node.js 20
2. Installs the CodeDeploy agent
3. Writes the `.env` file with DB credentials (Terraform injects the real values)
4. Starts a placeholder health server on port 3000

**Auto Scaling Group (ASG)** — uses the launch template to create and manage instances. We tell it: keep 2 running, never go below 1, never go above 3. If one dies, it launches a replacement automatically.

On DigitalOcean this is like having 2 Droplets with a script that recreates them if they crash — except AWS handles it for you.

## 10. Application Load Balancer (ALB) — Distributing traffic

The ALB sits in both public subnets and is the single entry point from the internet. When someone hits `http://metrics-demo-alb-xxx.eu-north-1.elb.amazonaws.com`, the ALB receives the request.

Three pieces make it work:

**Application Load Balancer(ALB)** itself — lives in public subnets, attached to the ALB security group (port 80 from internet).

**Target Group** — the bridge between the ALB and the EC2 instances. It knows to send traffic to port 3000. It also runs health checks: every 30 seconds it pings `GET /health` on each instance. If an instance fails 3 checks in a row, the ALB stops sending it traffic.

But how does the target group know which instances to send traffic to? It doesn't find them by subnet or tag — the **Auto Scaling Group registers them automatically**. In the ASG config there's a `target_group_arns` setting that says "every instance I create, register it in this target group." So the target group ends up with a list of specific instance IPs (e.g. `10.0.1.47:3000`, `10.0.2.193:3000`). When a request comes in, it picks whichever healthy instance is next (round-robin). If an instance dies, the ASG deregisters it and creates a replacement, which gets registered automatically.

**Listener** — watches port 80 on the ALB and forwards everything to the target group.

On DigitalOcean this is like a Load Balancer pointing at two Droplets. Same concept, more pieces to configure.

## 11. S3 Bucket — Where your app code lives

An S3 bucket stores the zipped app artifact (`app.zip`). The EC2 instances have an IAM policy that lets them pull files from this bucket. All public access is blocked.

You zip your app, upload to S3, then CodeDeploy pulls it to each instance.

## 12. CodeDeploy — Automated deployments

Instead of SSH-ing into every instance to update the code, CodeDeploy does it for you:

1. You upload `app.zip` to S3
2. You tell CodeDeploy "deploy this"
3. CodeDeploy goes to each EC2 instance one at a time:
   - Takes it out of the ALB (no traffic)
   - Stops the running app
   - Copies the new code from S3
   - Runs `npm install`
   - Starts the app
   - Checks `/health` returns 200
   - Puts it back in the ALB
4. If anything fails, it rolls back automatically

The app stays available the whole time because CodeDeploy only touches one instance at a time — the other one keeps serving traffic.

---

## The full picture

```
You ──── terraform apply ────→  Creates everything below
                                         │
                                    ┌────┴────┐
                                    │   VPC   │
                                    └────┬────┘
                              ┌──────────┼──────────┐
                         Public Subnets          Private Subnets
                        ┌─────┴─────┐           ┌─────┴─────┐
                        │           │           │           │
                     ┌──┴──┐   ┌──┴──┐     ┌──┴──┐   ┌──┴──┐
                     │ 1a  │   │ 1b  │     │ 1a  │   │ 1b  │
                     └──┬──┘   └──┬──┘     └──┬──┘   └──┬──┘
                        │         │           │         │
Internet ── IGW ── ALB (port 80)──┘           │         │
                    │                    RDS PostgreSQL  │
                    ├── EC2 App 1 ────── (port 5432) ───┘
                    └── EC2 App 2 ───────────┘
                         │
You ── SSH ── Bastion ───┘


You ──── zip + upload ────→ S3 Bucket
You ──── create-deployment → CodeDeploy → pulls from S3 → deploys to each EC2
```
