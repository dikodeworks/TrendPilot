#!/bin/sh
# Tulis config.js dari environment variable saat container start.
if [ -n "$TP_API_BASE" ]; then
  printf 'window.TP_CONFIG = { API_BASE: "%s" };\n' "$TP_API_BASE" > /usr/share/nginx/html/config.js
  echo "TrendPilot: API_BASE = $TP_API_BASE"
fi
