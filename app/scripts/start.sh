#!/bin/bash
set -e

# Fetch the EC2's region from the instance metadata service
REGION=$(curl -s http://169.254.169.254/latest/meta-data/placement/region)

# Pull DB credentials from SSM Parameter Store
# These were created by Terraform (aws_ssm_parameter resources)
DB_HOST=$(aws ssm get-parameter \
  --name "/metrics-demo/db/host" \
  --region "$REGION" \
  --query 'Parameter.Value' \
  --output text)

DB_PASSWORD=$(aws ssm get-parameter \
  --name "/metrics-demo/db/password" \
  --region "$REGION" \
  --with-decryption \
  --query 'Parameter.Value' \
  --output text)

cat > /app/.env << EOF
DB_HOST=$DB_HOST
DB_PORT=5432
DB_NAME=metricsdb
DB_USER=metricsadmin
DB_PASSWORD=$DB_PASSWORD
APP_PORT=3000
EOF

nohup node /app/src/index.js > /var/log/metrics-demo.log 2>&1 &
echo "App started"
