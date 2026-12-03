package org.wso2.curity.client;

import org.osgi.service.component.annotations.Component;
import org.wso2.carbon.apimgt.api.model.ConfigurationDto;
import org.wso2.carbon.apimgt.api.model.KeyManagerConnectorConfiguration;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/**
 * Registers the Curity connector with API Manager. Defines the fields shown in the Admin portal
 * (connection) and in the Developer Portal when generating keys (application).
 */
@Component(
        name = "curity.configuration.component",
        immediate = true,
        service = KeyManagerConnectorConfiguration.class
)
public class CurityConnectorConfiguration implements KeyManagerConnectorConfiguration {

    @Override
    public String getImplementation() {
        return CurityKeyManager.class.getName();
    }

    @Override
    public String getJWTValidator() {
        return null;
    }

    @Override
    public List<ConfigurationDto> getConnectionConfigurations() {
        List<ConfigurationDto> list = new ArrayList<>();
        list.add(new ConfigurationDto(CurityConstants.CLIENT_ID, "Client ID", "input",
                "Curity client used by API Manager: client_credentials, scope for DCR, introspection capability",
                "", true, false, Collections.emptyList(), false));
        list.add(new ConfigurationDto(CurityConstants.CLIENT_SECRET, "Client Secret", "input",
                "Secret of the API Manager client in Curity", "", true, true, Collections.emptyList(), false));
        list.add(new ConfigurationDto(CurityConstants.DCR_SCOPE, "DCR Scope", "input",
                "Scope the API Manager client requests to call the Curity DCR endpoint",
                CurityConstants.DEFAULT_DCR_SCOPE, false, false, Collections.emptyList(), false));
        list.add(new ConfigurationDto(CurityConstants.DEFAULT_APP_SCOPES, "Default Application Scopes", "input",
                "Space-separated scopes registered for new applications when the developer gives none",
                "", false, false, Collections.emptyList(), false));
        return list;
    }

    @Override
    public List<ConfigurationDto> getApplicationConfigurations() {
        List<ConfigurationDto> list = new ArrayList<>();
        list.add(new ConfigurationDto(CurityConstants.APP_SCOPES, "Scopes", "input",
                "Space-separated scopes this client may request from Curity", "", false, false,
                Collections.emptyList(), false));
        list.add(new ConfigurationDto(CurityConstants.TOKEN_ENDPOINT_AUTH_METHOD,
                "Token Endpoint Authentication Method", "select", "How the client authenticates to Curity",
                "client_secret_basic", true, false,
                Arrays.asList("client_secret_basic", "client_secret_post"), false));
        return list;
    }

    @Override
    public String getType() {
        return CurityConstants.CURITY_TYPE;
    }

    @Override
    public String getDisplayName() {
        return CurityConstants.CURITY_DISPLAY_NAME;
    }

    @Override
    public String getDefaultScopesClaim() {
        return "scope";
    }

    @Override
    public String getDefaultConsumerKeyClaim() {
        return "client_id";
    }
}
