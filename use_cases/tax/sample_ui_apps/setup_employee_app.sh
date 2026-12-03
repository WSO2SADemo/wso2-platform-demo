#!/bin/bash

# Setup Tax Employee Portal
echo "Setting up Tax Employee Portal..."
cd tax-employee-portal
npm install
echo ""
echo "Tax Employee Portal ready!"
echo "Run 'npm run dev' inside tax-employee-portal to start on http://localhost:3003"
echo ""
echo "IMPORTANT: Update src/main.jsx with your clientId before running."
