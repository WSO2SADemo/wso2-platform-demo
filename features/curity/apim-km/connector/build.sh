#!/usr/bin/env bash
# Builds the Curity key manager connector bundle against the jars of the APIM pack it will run in.
#
# Usage: ./build.sh [path-to-wso2am-pack.zip]
#   default pack: image_builders/am-arm-image-builder-aio/wso2am-4.7.0.14.zip (the AIO image's pack)
# Output: target/curity.key.manager-1.0.0.jar  -> copy into <APIM_HOME>/repository/components/dropins/
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$HERE/../../../.." && pwd)"
PACK="${1:-$ROOT_DIR/image_builders/am-arm-image-builder-aio/wso2am-4.7.0.14.zip}"
JARS="$HERE/.apim-jars"
OSGI_ANN="${OSGI_ANN:-$HOME/.m2/repository/org/osgi/org.osgi.service.component.annotations/1.4.0/org.osgi.service.component.annotations-1.4.0.jar}"

[ -f "$PACK" ] || { echo "APIM pack not found: $PACK" >&2; exit 1; }
[ -f "$OSGI_ANN" ] || { echo "OSGi component annotations jar not found: $OSGI_ANN (set OSGI_ANN)" >&2; exit 1; }

rm -rf "$JARS" && mkdir -p "$JARS"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# name-in-pom  glob-inside-pack
extract() {
  local name="$1" glob="$2" f
  unzip -q -o -j "$PACK" "$glob" -d "$TMP/$name" >/dev/null 2>&1 || true
  f="$(ls "$TMP/$name"/*.jar 2>/dev/null | sort | tail -1 || true)"
  [ -n "$f" ] || { echo "Not found in pack: $glob" >&2; exit 1; }
  cp "$f" "$JARS/$name.jar"
}
P='wso2am-4.7.0/repository/components/plugins'
extract apimgt-api       "$P/org.wso2.carbon.apimgt.api_*.jar"
extract apimgt-impl      "$P/org.wso2.carbon.apimgt.impl_*.jar"
extract gson             "$P/com.google.gson_2.11.0.jar"
extract httpclient       "$P/httpclient_*.jar"
extract httpcore         "$P/httpcore_*.jar"
extract commons-lang     "$P/commons-lang_*.jar"
extract carbon-utils     "$P/org.wso2.carbon.utils_*.jar"
extract carbon-user-core "$P/org.wso2.carbon.user.core_*.jar"
extract commons-logging  "wso2am-4.7.0/lib/commons-logging-*.jar"
cp "$OSGI_ANN" "$JARS/osgi-annotations.jar"

cd "$HERE"
mvn -q -B clean package -Dapim.jars.dir="$JARS"

ls -l "$HERE"/target/curity.key.manager-*.jar
