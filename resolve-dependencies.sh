#!/bin/sh -e

# Resolves the Maven artifacts that go into the images into the local Maven repository
# MAVEN_REPO (default: ./m2-repository) and writes their versions to MAVEN_REPO/versions.env.
#
# CI runs it once before the parallel image builds. They copy the repository into the
# build context and do not access Maven Central, which rate limits parallel downloads (HTTP 429).
# Without a prepared repository, download.sh runs it during the image build.

VERSION=${1:?VERSION is not set}
SNAPSHOT=${SNAPSHOT:-true}
MAVEN_REPO=${MAVEN_REPO:-$(pwd)/m2-repository}
MAVEN_CENTRAL="https://repo1.maven.org/maven2"

# Defaults come from the Dockerfile's build args, which set them during the image build
SWAGGER_UI_VERSION=${SWAGGER_UI_VERSION:-$(sed -n 's/^ARG SWAGGER_UI_VERSION=//p' Dockerfile)}
JMX_PROMETHEUS_VERSION=${JMX_PROMETHEUS_VERSION:-$(sed -n 's/^ARG JMX_PROMETHEUS_VERSION=//p' Dockerfile)}

mvn_get() { # groupId:artifactId:version[:packaging]
    mvn -B -ntp -Dmaven.repo.local="${MAVEN_REPO}" dependency:get -Dtransitive=false -Dartifact="$1"
}

xml_value() { # element name, reads XML from stdin
    sed -n "s:.*<$1>\(.*\)</$1>.*:\1:p" | head -n 1
}

if [ "${SNAPSHOT}" = "true" ]; then
    ARTIFACT_VERSION="${VERSION}-SNAPSHOT"
    # Snapshots are not published, take the database settings from the main repo
    db_settings_pom=$(wget -q -O - https://raw.githubusercontent.com/operaton/operaton/refs/heads/main/database/pom.xml)
else
    ARTIFACT_VERSION="${VERSION}"
    mvn_get "org.operaton.bpm:operaton-database-settings:${VERSION}:pom"
    db_settings_pom=$(cat "${MAVEN_REPO}/org/operaton/bpm/operaton-database-settings/${VERSION}/operaton-database-settings-${VERSION}.pom")
fi
MYSQL_VERSION=${MYSQL_VERSION:-$(echo "${db_settings_pom}" | xml_value version.mysql)}
POSTGRESQL_VERSION=${POSTGRESQL_VERSION:-$(echo "${db_settings_pom}" | xml_value version.postgresql)}

# SNAPSHOT versions are not published to Maven Central, fall back to the latest published version
OPENAPI_URL="${MAVEN_CENTRAL}/org/operaton/bpm/operaton-engine-rest-openapi"
OPENAPI_VERSION="${ARTIFACT_VERSION}"
if ! wget -q --spider "${OPENAPI_URL}/${OPENAPI_VERSION}/operaton-engine-rest-openapi-${OPENAPI_VERSION}.jar"; then
    OPENAPI_VERSION=$(wget -q -O - "${OPENAPI_URL}/maven-metadata.xml" | xml_value latest)
    echo "OpenAPI specification for ${ARTIFACT_VERSION} not available, using ${OPENAPI_VERSION}"
fi

mvn_get "com.mysql:mysql-connector-j:${MYSQL_VERSION}"
mvn_get "org.postgresql:postgresql:${POSTGRESQL_VERSION}"
mvn_get "io.prometheus.jmx:jmx_prometheus_javaagent:${JMX_PROMETHEUS_VERSION}"
mvn_get "org.webjars:swagger-ui:${SWAGGER_UI_VERSION}"
mvn_get "org.operaton.bpm:operaton-engine-rest-openapi:${OPENAPI_VERSION}"

# ":=" keeps versions passed as build args. download.sh resolves those it does not find.
cat > "${MAVEN_REPO}/versions.env" <<EOF
RESOLVED_FOR="${VERSION} ${SNAPSHOT}"
: "\${MYSQL_VERSION:=${MYSQL_VERSION}}"
: "\${POSTGRESQL_VERSION:=${POSTGRESQL_VERSION}}"
: "\${JMX_PROMETHEUS_VERSION:=${JMX_PROMETHEUS_VERSION}}"
: "\${SWAGGER_UI_VERSION:=${SWAGGER_UI_VERSION}}"
: "\${OPENAPI_VERSION:=${OPENAPI_VERSION}}"
EOF
cat "${MAVEN_REPO}/versions.env"
