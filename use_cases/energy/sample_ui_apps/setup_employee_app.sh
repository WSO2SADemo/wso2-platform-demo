#!/bin/bash

# Setup Energy Employee Portal
echo "Setting up Energy Employee Portal..."
cd energy-employee-portal
npm install
echo ""
echo "Energy Employee Portal ready!"
echo "Run 'npm run dev' inside energy-employee-portal to start on http://localhost:3003"
echo ""
echo "IMPORTANT: Update src/main.jsx with your clientId before running."
