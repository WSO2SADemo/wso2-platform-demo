#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$SCRIPT_DIR/tax-customer-portal"

echo "--- Installing dependencies for tax-customer-portal ---"
cd "$APP_DIR"
npm install

echo "--- Done! ---"
echo "Run 'npm run dev' inside tax-customer-portal to start the app on port 3002"
