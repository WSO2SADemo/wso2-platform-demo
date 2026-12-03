import React from 'react';
import ReactDOM from 'react-dom/client';
import { AsgardeoProvider } from '@asgardeo/react';
import App from './App';
import config from './config';
import './index.css';

ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode>
    {/* GovIdPortalApp on WSO2 IS: public client + PKCE, username/password only (no TOTP, no Google)
        — stands in for a national eID login. profile + email release the name/email shown on the
        citizen's ID page (ticked under the app's User Attributes). citizenship_status rides in the `profile` scope
        (setup-is-verifiable-credentials.sh adds it to gov's profile OIDC scope). */}
    <AsgardeoProvider
      clientId={config.isClientId}
      baseUrl={config.isBaseUrl}
      scopes="openid profile email"
      enablePKCE={true}
      syncSession={true}
    >
      <App />
    </AsgardeoProvider>
  </React.StrictMode>
);
