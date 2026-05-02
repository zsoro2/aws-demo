# ============================================================
# PROVIDERS
# ============================================================
provider "aws" {
  region = var.aws_region
}

# ============================================================
# SSH KEY PAIR
# Generates an RSA key pair so you can SSH into the bastion
# and app instances. The private key is saved to a local file.
# ============================================================
resource "tls_private_key" "ssh" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "main" {
  key_name   = "${var.project_name}-key"
  public_key = tls_private_key.ssh.public_key_openssh
}

resource "local_file" "private_key" {
  content         = tls_private_key.ssh.private_key_pem
  filename        = "${path.module}/${var.project_name}-key.pem"
  file_permission = "0400"
}

# ============================================================
# VPC
# This is your private isolated network inside AWS.
# Nothing can reach anything inside here unless you
# explicitly allow it.
#
# cidr_block 10.0.0.0/16 gives us ~65k private IP addresses
# to carve up into subnets.
#
# enable_dns_support + enable_dns_hostnames are required
# for RDS and other AWS services to resolve their internal
# DNS hostnames (e.g. mydb.xxxx.eu-north-1.rds.amazonaws.com)
# ============================================================
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name    = "${var.project_name}-vpc"
    Project = var.project_name
  }
}

# ============================================================
# INTERNET GATEWAY
# The door between your VPC and the internet.
# Without this, nothing inside the VPC can reach the outside
# world and nothing outside can reach in.
# It connects to the VPC via vpc_id.
# ============================================================
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name    = "${var.project_name}-igw"
    Project = var.project_name
  }
}

# ============================================================
# SUBNETS
# We carve the VPC into 4 smaller networks:
#   - 2 public  (ALB lives here, faces the internet)
#   - 2 private (EC2 + RDS live here, hidden from internet)
#
# We always create one in eu-north-1a and one in eu-north-1b
# so that if one AWS data center goes down, the other keeps
# running. AWS also requires 2 subnets in 2 AZs for ALB and RDS.
# ============================================================

# --- Public Subnets ---
# map_public_ip_on_launch = true means any resource launched
# here automatically gets a public IP address.

resource "aws_subnet" "public_a" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true

  tags = {
    Name    = "${var.project_name}-public-a"
    Project = var.project_name
  }
}

resource "aws_subnet" "public_b" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = "${var.aws_region}b"
  map_public_ip_on_launch = true

  tags = {
    Name    = "${var.project_name}-public-b"
    Project = var.project_name
  }
}

# --- Private Subnets ---
# No map_public_ip_on_launch here — resources in these subnets
# get only a private IP and are unreachable from the internet.

resource "aws_subnet" "private_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "${var.aws_region}a"

  tags = {
    Name    = "${var.project_name}-private-a"
    Project = var.project_name
  }
}

resource "aws_subnet" "private_b" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.4.0/24"
  availability_zone = "${var.aws_region}b"

  tags = {
    Name    = "${var.project_name}-private-b"
    Project = var.project_name
  }
}

# ============================================================
# ROUTE TABLE — public subnets
# A route table is a set of rules that tells traffic where
# to go. This one has one rule:
#   "any traffic going to 0.0.0.0/0 (anywhere on internet)
#    should go through the internet gateway"
#
# We then associate it with both public subnets — that
# association is what actually makes a subnet "public".
# The private subnets have no such association, so they
# have no route to the internet.
# ============================================================
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name    = "${var.project_name}-public-rt"
    Project = var.project_name
  }
}

# Attach the route table to public-a
resource "aws_route_table_association" "public_a" {
  subnet_id      = aws_subnet.public_a.id
  route_table_id = aws_route_table.public.id
}

# Attach the route table to public-b
resource "aws_route_table_association" "public_b" {
  subnet_id      = aws_subnet.public_b.id
  route_table_id = aws_route_table.public.id
}

# ============================================================
# SECURITY GROUPS
# A security group is a firewall attached to a specific
# resource (ALB, EC2, RDS). It is NOT a gate at the VPC
# entrance — it is a bouncer standing at each resource's door.
#
# They are chained together:
#   internet → ALB (port 80) → EC2 (port 3000) → RDS (port 5432)
#
# Each layer only accepts traffic from the layer above it.
# This means RDS is completely unreachable from the internet
# — there is no direct path to it at all.
# ============================================================

# --- ALB Security Group ---
# The ALB is the only thing that faces the internet.
# It accepts HTTP on port 80 from anywhere (0.0.0.0/0).
# Egress (outbound) is fully open so the ALB can forward
# requests to EC2 instances.
resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb-sg"
  description = "Allow HTTP inbound to ALB from internet"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project_name}-alb-sg"
    Project = var.project_name
  }
}

# --- App Security Group (EC2) ---
# EC2 instances only accept traffic on port 3000 (Node.js)
# and only if it comes from the ALB security group.
# Direct access from the internet is impossible — there
# is no rule allowing it.
resource "aws_security_group" "app" {
  name        = "${var.project_name}-app-sg"
  description = "Allow port 3000 inbound from ALB only"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Node.js port from ALB only"
    from_port       = 3000
    to_port         = 3000
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description     = "SSH from bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project_name}-app-sg"
    Project = var.project_name
  }
}

# --- Database Security Group (RDS PostgreSQL) ---
# RDS only accepts traffic on port 5432 (PostgreSQL default)
# and only if it comes from the App security group (EC2).
# Note: Aurora used port 3306 (MySQL). PostgreSQL uses 5432.
resource "aws_security_group" "db" {
  name        = "${var.project_name}-db-sg"
  description = "Allow PostgreSQL inbound from app only"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "PostgreSQL from app only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project_name}-db-sg"
    Project = var.project_name
  }
}

# --- Bastion Security Group ---
# The bastion is a tiny EC2 in a public subnet that you
# SSH into first, then jump to the private app instances.
# Port 22 open to the internet (fine for learning).
resource "aws_security_group" "bastion" {
  name        = "${var.project_name}-bastion-sg"
  description = "Allow SSH inbound to bastion"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH from anywhere"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project_name}-bastion-sg"
    Project = var.project_name
  }
}

# ============================================================
# DB SUBNET GROUP
# This tells RDS which subnets it is allowed to live in.
# We pass both private subnets so RDS spans both AZs.
# AWS requires at least 2 subnets in 2 different AZs for RDS.
# ============================================================
resource "aws_db_subnet_group" "main" {
  name        = "${var.project_name}-db-subnet-group"
  description = "Private subnets for RDS PostgreSQL"
  subnet_ids = [
    aws_subnet.private_a.id,
    aws_subnet.private_b.id
  ]

  tags = {
    Name    = "${var.project_name}-db-subnet-group"
    Project = var.project_name
  }
}

# ============================================================
# DB PARAMETER GROUP
# A parameter group is a configuration profile for PostgreSQL.
# We create our own instead of using the AWS default so we
# have full control over it. Right now it uses all defaults
# but it's ready for us to tune later if needed.
# family = "postgres17" means PostgreSQL version 16.
# ============================================================
resource "aws_db_parameter_group" "main" {
  name        = "${var.project_name}-db-param-group"
  family      = "postgres17"
  description = "Parameter group for metrics-demo PostgreSQL"

  tags = {
    Name    = "${var.project_name}-db-param-group"
    Project = var.project_name
  }
}

# ============================================================
# RDS POSTGRESQL INSTANCE
# This is the actual database server.
#
# engine         = postgresql
# engine_version = 17.9 (latest stable)
# instance_class = db.t3.micro → free tier eligible ✅
# allocated_storage = 20GB → minimum, free tier allows up to 20GB
#
# db_subnet_group_name  → puts it in our private subnets
# vpc_security_group_ids → attaches our db security group
#                          (only accepts traffic from EC2)
#
# skip_final_snapshot = true means when you run
# terraform destroy it won't try to take a snapshot first.
# Fine for a learning project, not for production.
#
# multi_az = false → only one instance, no standby replica.
# Free tier does not support multi_az.
# ============================================================
resource "aws_db_instance" "main" {
  identifier        = "${var.project_name}-db"
  engine            = "postgres"
  engine_version    = "17.9"
  instance_class    = "db.t3.micro"
  allocated_storage = 20
  storage_type      = "gp2"

  db_name  = var.db_name
  username = var.db_username
  password = var.db_password

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.main.name

  # Not publicly accessible — only reachable from inside the VPC
  publicly_accessible = false

  # Fine for learning, not for production
  skip_final_snapshot = true

  # Free tier does not support multi AZ
  multi_az = false

  tags = {
    Name    = "${var.project_name}-db"
    Project = var.project_name
  }
}

# ============================================================
# AMI LOOKUP
# Instead of hardcoding an AMI ID (which changes per region
# and gets outdated), we ask AWS to find the latest
# Amazon Linux 2023 AMI automatically.
# This is a "data source" — it reads existing AWS data
# rather than creating something new.
# ============================================================
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ============================================================
# BASTION HOST
# A tiny EC2 in a public subnet that you SSH into first,
# then hop to the private app instances.
#
# Usage:
#   ssh -i metrics-demo-key.pem ec2-user@<bastion_public_ip>
# Then from the bastion:
#   ssh ec2-user@<app_instance_private_ip>
#
# Or in one command with ProxyJump (-J):
#   ssh -J ec2-user@<bastion_ip> ec2-user@<private_ip> -i metrics-demo-key.pem
# ============================================================
resource "aws_instance" "bastion" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public_a.id
  vpc_security_group_ids = [aws_security_group.bastion.id]
  key_name               = aws_key_pair.main.key_name

  tags = {
    Name    = "${var.project_name}-bastion"
    Project = var.project_name
  }
}

# ============================================================
# IAM ROLE FOR EC2
# EC2 instances need an IAM role to interact with other
# AWS services. For now this allows EC2 to write logs to
# CloudWatch. We attach the role via an instance profile
# — that is just a container that holds the IAM role
# and is the thing EC2 actually references.
# ============================================================
resource "aws_iam_role" "ec2_role" {
  name = "${var.project_name}-ec2-role"

  # This trust policy says: "allow EC2 instances to assume this role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action    = "sts:AssumeRole"
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
      }
    ]
  })

  tags = {
    Name    = "${var.project_name}-ec2-role"
    Project = var.project_name
  }
}

# Attach AWS managed policy for CloudWatch agent
resource "aws_iam_role_policy_attachment" "ec2_cloudwatch" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_role_policy_attachment" "ec2_ssm" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Instance profile — the wrapper EC2 uses to reference the IAM role
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${var.project_name}-ec2-profile"
  role = aws_iam_role.ec2_role.name
}



# ============================================================
# LAUNCH TEMPLATE
# The blueprint for every EC2 instance the ASG creates.
# Defines: OS image, instance size, security group,
# IAM role, and the startup script (user_data).
#
# user_data runs once when the instance first boots.
# It installs Node.js and starts our app.
# ============================================================
resource "aws_launch_template" "app" {
  name_prefix   = "${var.project_name}-lt-"
  image_id      = data.aws_ami.amazon_linux_2023.id
  instance_type = var.instance_type
  key_name      = aws_key_pair.main.key_name

  iam_instance_profile {
    name = aws_iam_instance_profile.ec2_profile.name
  }

  vpc_security_group_ids = [aws_security_group.app.id]

  # --------------------------------------------------------
  # User Data — runs once on first boot.
  # Installs Node.js, writes the .env with DB connection
  # details, and starts a placeholder so ALB health checks
  # pass while you deploy the real app.
  # --------------------------------------------------------
  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -e

    yum update -y

    curl -fsSL https://rpm.nodesource.com/setup_20.x | bash -
    yum install -y nodejs

    # Install CodeDeploy agent
    yum install -y ruby wget
    cd /home/ec2-user
    wget https://aws-codedeploy-${var.aws_region}.s3.${var.aws_region}.amazonaws.com/latest/install
    chmod +x ./install
    ./install auto
    systemctl start codedeploy-agent
    systemctl enable codedeploy-agent

    mkdir -p /app

    # Terraform injects the real DB values here at apply time
    cat > /app/.env << 'ENVEOF'
    DB_HOST=${aws_db_instance.main.address}
    DB_PORT=5432
    DB_NAME=${var.db_name}
    DB_USER=${var.db_username}
    DB_PASSWORD=${var.db_password}
    APP_PORT=3000
    ENVEOF

    # Placeholder so ALB health checks pass immediately.
    # Once you deploy the real app, kill this and start yours.
    cat > /app/placeholder.js << 'JSEOF'
    const http = require("http");
    http.createServer((req, res) => {
      res.writeHead(200, { "Content-Type": "application/json" });
      res.end('{"status":"ok","placeholder":true}');
    }).listen(3000);
    JSEOF
    nohup node /app/placeholder.js > /var/log/placeholder.log 2>&1 &
  EOF
  )

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.project_name}-ec2"
      Project = var.project_name
    }
  }

  tags = {
    Name    = "${var.project_name}-lt"
    Project = var.project_name
  }
}

# ============================================================
# APPLICATION LOAD BALANCER
# Sits in the public subnets and receives traffic from
# the internet. Forwards it to the Target Group.
# ============================================================
resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]

  # ALB spans both public subnets for high availability
  subnets = [
    aws_subnet.public_a.id,
    aws_subnet.public_b.id
  ]

  tags = {
    Name    = "${var.project_name}-alb"
    Project = var.project_name
  }
}

# ============================================================
# TARGET GROUP
# The bridge between the ALB and EC2 instances.
# The ALB forwards requests here, and the Target Group
# picks a healthy EC2 to send it to.
#
# Health check — the Target Group pings GET /health on
# each EC2 every 30 seconds. If an instance fails 3 checks
# in a row it is marked unhealthy and the ALB stops sending
# traffic to it.
# ============================================================
resource "aws_lb_target_group" "app" {
  name     = "${var.project_name}-tg"
  port     = 3000
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path                = "/health"
    protocol            = "HTTP"
    port                = "traffic-port"
    healthy_threshold   = 2  # 2 passing checks = healthy
    unhealthy_threshold = 3  # 3 failing checks = unhealthy
    interval            = 30 # check every 30 seconds
    timeout             = 5  # wait 5s for a response
  }

  tags = {
    Name    = "${var.project_name}-tg"
    Project = var.project_name
  }
}

# ============================================================
# ALB LISTENER
# Tells the ALB what to do with incoming traffic.
# This listener watches port 80 and forwards everything
# to the Target Group.
# ============================================================
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ============================================================
# AUTO SCALING GROUP
# Manages the EC2 instances. Creates them from the Launch
# Template and keeps the desired number running at all times.
#
# min_size         = never go below this many instances
# max_size         = never go above this many instances
# desired_capacity = try to keep this many running
#
# It lives in the private subnets — EC2s are never
# directly exposed to the internet.
#
# The target_group_arns line is what connects the ASG
# to the ALB — new instances are automatically registered
# in the Target Group when they start up.
# ============================================================
resource "aws_autoscaling_group" "app" {
  name                      = "${var.project_name}-asg"
  min_size                  = var.asg_min_size
  max_size                  = var.asg_max_size
  desired_capacity          = var.asg_desired_capacity
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 300 # seconds to wait after launch before checking health

  # Spread instances across both private subnets
  vpc_zone_identifier = [
    aws_subnet.public_a.id,
    aws_subnet.public_b.id
  ]

  # Use the launch template we defined above
  launch_template {
    id      = aws_launch_template.app.id
    version = "$Latest" # always use the latest version of the template
  }

  tag {
    key                 = "Name"
    value               = "${var.project_name}-ec2"
    propagate_at_launch = true # apply this tag to every EC2 it creates
  }

  tag {
    key                 = "Project"
    value               = var.project_name
    propagate_at_launch = true
  }
}

# ============================================================
# S3 BUCKET
# Upload your zipped app here, then pull it onto EC2.
# The name must be globally unique across all of AWS
# so we append the account ID.
# ============================================================
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "artifacts" {
  bucket = "${var.project_name}-artifacts-${data.aws_caller_identity.current.account_id}"

  tags = {
    Name    = "${var.project_name}-artifacts"
    Project = var.project_name
  }
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Let EC2 instances pull files from the S3 bucket
resource "aws_iam_role_policy" "ec2_s3_access" {
  name = "${var.project_name}-ec2-s3-policy"
  role = aws_iam_role.ec2_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          aws_s3_bucket.artifacts.arn,
          "${aws_s3_bucket.artifacts.arn}/*"
        ]
      }
    ]
  })
}

# ============================================================
# IAM ROLE FOR CODEDEPLOY
# CodeDeploy needs its own IAM role to talk to EC2, ASG,
# ALB and S3 during deployments.
# ============================================================
resource "aws_iam_role" "codedeploy_role" {
  name = "${var.project_name}-codedeploy-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action    = "sts:AssumeRole"
        Effect    = "Allow"
        Principal = { Service = "codedeploy.amazonaws.com" }
      }
    ]
  })

  tags = {
    Name    = "${var.project_name}-codedeploy-role"
    Project = var.project_name
  }
}

resource "aws_iam_role_policy_attachment" "codedeploy_policy" {
  role       = aws_iam_role.codedeploy_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSCodeDeployRole"
}

# ============================================================
# CODEDEPLOY APPLICATION
# ============================================================
resource "aws_codedeploy_app" "main" {
  name             = "${var.project_name}-app"
  compute_platform = "Server"
}

# ============================================================
# CODEDEPLOY DEPLOYMENT GROUP
# Points at our ASG so it deploys to all instances.
# IN_PLACE = deploy to existing instances one by one.
# WITH_TRAFFIC_CONTROL = deregister from ALB during deploy
# so users never hit an instance mid-deployment.
# ============================================================
resource "aws_codedeploy_deployment_group" "main" {
  app_name              = aws_codedeploy_app.main.name
  deployment_group_name = "${var.project_name}-deployment-group"
  service_role_arn      = aws_iam_role.codedeploy_role.arn

  autoscaling_groups = [aws_autoscaling_group.app.name]

  deployment_config_name = "CodeDeployDefault.OneAtATime"

  deployment_style {
    deployment_type   = "IN_PLACE"
    deployment_option = "WITH_TRAFFIC_CONTROL"
  }

  load_balancer_info {
    target_group_info {
      name = aws_lb_target_group.app.name
    }
  }

  auto_rollback_configuration {
    enabled = true
    events  = ["DEPLOYMENT_FAILURE"]
  }

  tags = {
    Name    = "${var.project_name}-deployment-group"
    Project = var.project_name
  }
}
