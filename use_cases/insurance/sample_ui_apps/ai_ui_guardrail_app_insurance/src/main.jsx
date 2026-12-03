import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App.jsx'

// No login wrapper needed — the "Guardrail Agent Chat" tab (the only
// thing that used AsgardeoProvider/user login) was removed 2026-09-13;
// every remaining panel authenticates its own requests directly (a plain
// API key, or InsuranceGuardrailApp's client_credentials-minted token —
// see config.js/api.js), no user session required. See
// use_cases/insurance/TODO.md's 2026-09-13 entry.
ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
)
