import React from 'react';
import ReactDOM from 'react-dom/client';
import { BrowserRouter } from 'react-router-dom';
import { AsgardeoProvider } from '@asgardeo/react';
import App from './App';
import config from './config';
import './index.css';

ReactDOM.createRoot(document.getElementById('root')).render(
    <React.StrictMode>
        <BrowserRouter>
            {/* Login via InsurancePortalApp (Asgardeo) — a dedicated public/
                PKCE-only app shared by both portals (created by
                scripts/06-deploy-sample-ui-apps.sh once the org's app quota
                was lifted, replacing the earlier insuranceServiceApp reuse
                that shipped a confidential app's real clientSecret into this
                bundle). No clientSecret prop needed: publicClient:true +
                PKCE is sufficient at the token endpoint.
                `user_action` MUST be requested explicitly here — confirmed
                live that omitting it (previously just "openid profile
                email") issues a token that 403s every
                /insurance/customer/* call with 900910 "Scope validation
                failed", even for a correctly role-bound user
                (insu_customer_role grants user_action — see
                scripts/asgardeo-authz-model.md). Asgardeo silently drops
                any requested scope the signed-in user isn't actually
                role-bound to rather than erroring, so it's safe to request
                scopes a given user might not have. */}
            <AsgardeoProvider
                clientId={config.isClientId}
                baseUrl={config.isBaseUrl}
                scopes="openid profile email user_action"
                enablePKCE={true}
                syncSession={true}
            >
                <App />
            </AsgardeoProvider>
        </BrowserRouter>
    </React.StrictMode>
);
