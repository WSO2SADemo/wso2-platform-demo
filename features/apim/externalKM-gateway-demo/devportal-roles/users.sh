# Runs INSIDE the APIM pod (apply.sh pipes it in): roles internal/external, users dev_int/dev_ext via the Carbon
# admin service RemoteUserStoreManagerService (APIM has no SCIM2). Password from $PW. Idempotent.
U=https://localhost:9443/services/RemoteUserStoreManagerService
soap() { curl -sk -u admin:admin -H 'Content-Type: text/xml' -H "SOAPAction: urn:$1" -d "<soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:ser=\"http://service.ws.um.carbon.wso2.org\" xmlns:xsd=\"http://common.mgt.user.carbon.wso2.org/xsd\"><soapenv:Body>$2</soapenv:Body></soapenv:Envelope>" -o /tmp/um.out -w "$1 %{http_code}\n" $U; grep -o -E "faultstring>[^<]*|<ns:return>[^<]*" /tmp/um.out | head -2; }
for r in internal external; do
  soap isExistingRole "<ser:isExistingRole><ser:roleName>$r</ser:roleName></ser:isExistingRole>"
  grep -q ">true<" /tmp/um.out || soap addRole "<ser:addRole><ser:roleName>$r</ser:roleName></ser:addRole>"
done
add_user() { # user email role
  soap isExistingUser "<ser:isExistingUser><ser:userName>$1</ser:userName></ser:isExistingUser>"
  grep -q ">true<" /tmp/um.out && { echo "$1 exists"; return; }
  soap addUser "<ser:addUser><ser:userName>$1</ser:userName><ser:credential>$4</ser:credential><ser:roleList>Internal/subscriber</ser:roleList><ser:roleList>$3</ser:roleList><ser:claims><xsd:claimURI>http://wso2.org/claims/emailaddress</xsd:claimURI><xsd:value>$2</xsd:value></ser:claims><ser:claims><xsd:claimURI>http://wso2.org/claims/givenname</xsd:claimURI><xsd:value>$1</xsd:value></ser:claims><ser:claims><xsd:claimURI>http://wso2.org/claims/lastname</xsd:claimURI><xsd:value>Developer</xsd:value></ser:claims><ser:profileName>default</ser:profileName><ser:requirePasswordChange>false</ser:requirePasswordChange></ser:addUser>"
}
add_user dev_int dev@int.choreolabs.com internal "$PW"
add_user dev_ext dev@ext.choreolabs.com external "$PW"
soap getRoleListOfUser "<ser:getRoleListOfUser><ser:userName>dev_ext</ser:userName></ser:getRoleListOfUser>"; grep -o "<ns:return>[^<]*" /tmp/um.out | tr '\n' ' '; echo
