

Deployment:

cd app && zip -r ../app.zip . -x "node_modules/*" -x ".env" -x "terraform.tfstate" && cd ..
aws s3 cp app.zip s3://metrics-demo-artifacts-347685737511/app.zip



# 1. Copy your key to bastion
scp -i metrics-demo-key.pem metrics-demo-key.pem ec2-user@16.170.221.73:~/
# 2. SSH to bastion
ssh -i metrics-demo-key.pem ec2-user@16.170.221.73
# 3. From bastion, SSH to app instance
ssh -i metrics-demo-key.pem ec2-user@10.0.2.193
ssh -i metrics-demo-key.pem ec2-user@10.0.1.47


aws s3 cp s3://metrics-demo-artifacts-347685737511/app.zip /tmp/app.zip

# 4. On the app instance — deploy your app
sudo chown -R ec2-user:ec2-user /app
sudo pkill -f "node /app"
aws s3 cp s3://metrics-demo-artifacts-347685737511/app.zip /tmp/app.zip
unzip -o /tmp/app.zip -d /app
cd /app
npm install --production
nohup node src/index.js > ~/metrics-demo.log 2>&1 &
curl http://localhost:3000/health