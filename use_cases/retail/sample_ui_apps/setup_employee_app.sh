#!/bin/bash

# Setup Retail Employee Portal
echo "Setting up Retail Employee Portal..."
cd retail-employee-portal
npm install
echo ""
echo "Retail Employee Portal ready!"
echo "Run 'npm run dev' inside retail-employee-portal to start on http://localhost:3003"
echo ""
echo "IMPORTANT: Update src/main.jsx with your clientId before running."
