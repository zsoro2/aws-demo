#!/bin/bash
# Stop any node process running from /app (the real app or the placeholder)
if pgrep -f "node /app" > /dev/null; then
  pkill -f "node /app"
  sleep 2
  echo "App stopped"
else
  echo "App was not running"
fi
