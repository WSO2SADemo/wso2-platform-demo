import React from 'react';
import ReactDOM from 'react-dom/client';
import { BrowserRouter } from 'react-router-dom';
import { AsgardeoProvider } from '@asgardeo/react';
import App from './App';
import config from './config';
import { isCurityCallback, completeCurityLogin } from './auth/curityAuth';
import './index.css';

// Curity login return (/curity-callback?code=...&state=...): redeem the code and
// reset the URL to "/" BEFORE rendering, so <AsgardeoProvider> below never sees a
// ?code= that isn't its own. Any error is handed to App.jsx to show on the login card.
async function boot() {
  let curityLoginError = null;
  if (isCurityCallback()) {
    try {
      const result = await completeCurityLogin();
      if (!result.ok) curityLoginError = result.error;
    } catch (e) {
      curityLoginError = `Curity login failed: ${e.message}`;
    }
  }
  render(curityLoginError);
}

const render = (curityLoginError) => ReactDOM.createRoot(document.getElementById('root')).render(
    <React.StrictMode>
        <BrowserRouter>
            {/* Login via RetailPortalApp — see the customer portal's
                main.jsx for the full rationale (dedicated public/PKCE-only
                app shared by both portals, no clientSecret needed).
                list_assessments (nvk_employee_role) and update_assessment
                (nvk_manager_role) MUST be requested explicitly — same
                900910 "Scope validation failed" issue as the customer
                portal otherwise. Requesting both regardless of which role
                the signed-in user actually has is safe: Asgardeo silently
                drops whichever one they aren't role-bound to rather than
                erroring, and EmployeeDashboard.jsx's own scope check
                (hasEmployeeAccess/hasManagerAccess) already gates the UI
                correctly either way. */}
            <AsgardeoProvider
                clientId={config.isClientId}
                baseUrl={config.isBaseUrl}
                scopes="openid profile email list_assessments update_assessment"
                enablePKCE={true}
                syncSession={true}
                >
                <App curityLoginError={curityLoginError} />
            </AsgardeoProvider>
        </BrowserRouter>
    </React.StrictMode>
);

boot();
