#!/bin/bash
# .env is already on the instance (written by user_data at boot)
cd /app
nohup node src/index.js > /var/log/metrics-demo.log 2>&1 &
echo "App started"
