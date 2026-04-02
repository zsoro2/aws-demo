#!/bin/bash
# Hit the health endpoint and verify it returns 200
sleep 3
response=$(curl -s -o /dev/null -w "%{http_code}" http://localhost:3000/health)
if [ "$response" = "200" ]; then
  echo "Health check passed"
  exit 0
else
  echo "Health check failed with status $response"
  exit 1
fi