#!/bin/sh -ex

VERSION=${1}
DISTRO=${2}

if [ -z "$VERSION" ]; then
  echo "VERSION is not set"
  exit 1
fi
if [ -z "$DISTRO" ]; then
  echo "DISTRO is not set"
  exit 1
fi

# Local Maven repository with the artifacts of the image, prepared by resolve-dependencies.sh in CI
MAVEN_REPO=/tmp/m2-repository
if ! grep -qx "RESOLVED_FOR=\"${VERSION} ${SNAPSHOT}\"" "${MAVEN_REPO}/versions.env" 2>/dev/null; then
    MAVEN_REPO="${MAVEN_REPO}" /tmp/resolve-dependencies.sh "${VERSION}"
fi
. "${MAVEN_REPO}/versions.env"

# Copies an artifact from the local Maven repository to /tmp, resolving it if it is missing there
copy_artifact() { # groupId artifactId version
    jar="${MAVEN_REPO}/$(echo "$1" | tr . /)/$2/$3/$2-$3.jar"
    if [ ! -f "${jar}" ]; then
        mvn -B -ntp -Dmaven.repo.local="${MAVEN_REPO}" dependency:get -Dtransitive=false -Dartifact="$1:$2:$3"
    fi
    cp "${jar}" /tmp/
}

# "run" is the legacy name of the "operaton" distribution
if [ "$DISTRO" = "run" ]; then
  echo "DISTRO 'run' is deprecated, use 'operaton' instead"
  DISTRO="operaton"
fi

echo "Downloading Operaton ${VERSION} for ${DISTRO}"

if [ "$DISTRO" = "operaton" ]; then
  ARTIFACT="operaton-bpm"
else
  ARTIFACT="operaton-bpm-${DISTRO}"
fi

ARTIFACT_VERSION="${VERSION}"
ARTIFACT_BASE_URL="https://github.com/operaton/operaton/releases/download/v${VERSION}/"

# Determine if SNAPSHOT version should be used
if [ "${SNAPSHOT}" = "true" ]; then
    ARTIFACT_VERSION="${VERSION}-SNAPSHOT"
    ARTIFACT_BASE_URL="https://github.com/operaton/operaton/releases/download/${ARTIFACT_VERSION}/"
fi

# Swagger UI is not part of the operaton distribution, so the image provides it.
# The static files are served by Spring Boot below /swaggerui when operaton.sh is started with --swaggerui.
install_swaggerui() {
    SWAGGERUI_DIR=/operaton/internal/swaggerui/swaggerui
    copy_artifact org.webjars swagger-ui "${SWAGGER_UI_VERSION}"
    copy_artifact org.operaton.bpm operaton-engine-rest-openapi "${OPENAPI_VERSION}"

    mkdir -p /tmp/swagger-ui "${SWAGGERUI_DIR}"
    unzip -q /tmp/swagger-ui-"${SWAGGER_UI_VERSION}".jar -d /tmp/swagger-ui
    cp -r /tmp/swagger-ui/META-INF/resources/webjars/swagger-ui/"${SWAGGER_UI_VERSION}"/. "${SWAGGERUI_DIR}"

    # Add the REST API of the running instance as first (default) server, relative to the Swagger UI origin
    unzip -p /tmp/operaton-engine-rest-openapi-"${OPENAPI_VERSION}".jar openapi.json \
        | jq -c '.servers = [{"url": "/engine-rest", "description": "The REST API of this Operaton instance"}] + .servers' \
        > "${SWAGGERUI_DIR}/openapi.json"
    jq -e .openapi "${SWAGGERUI_DIR}/openapi.json" > /dev/null
    sed -i 's#url: "https://petstore.swagger.io/v2/swagger.json"#url: "./openapi.json"#' "${SWAGGERUI_DIR}/swagger-initializer.js"
    grep -q '"./openapi.json"' "${SWAGGERUI_DIR}/swagger-initializer.js"
}

# Determine artifact group, all wildfly version have the same group
case ${DISTRO} in
    wildfly*) GROUP="wildfly" ;;
    *) GROUP="${DISTRO}" ;;
esac

distro_file_name="${ARTIFACT}-${ARTIFACT_VERSION}.tar.gz"
distro_file_url="${ARTIFACT_BASE_URL}${ARTIFACT}-${ARTIFACT_VERSION}.tar.gz"

wget -q "$distro_file_url"

# Unpack distro to /operaton directory
mkdir -p /operaton

# Would contain the application files temporarily, to add them in a separate docker layer (please see the second stage of Dockerfile)
mkdir -p /tmp/operaton-app
case ${DISTRO} in
    operaton) tar xzf "$distro_file_name" -C /operaton;;
    *)    tar xzf "$distro_file_name" -C /operaton server --strip 2;;
esac
cp /tmp/operaton-"${GROUP}".sh /operaton/operaton.sh

# download and register database drivers
copy_artifact com.mysql mysql-connector-j "${MYSQL_VERSION}"
copy_artifact org.postgresql postgresql "${POSTGRESQL_VERSION}"

case ${DISTRO} in
    wildfly*)
        cat <<-EOF > batch.cli
batch
embed-server --std-out=echo

module add --name=com.mysql.mysql-connector-j --slot=main --resources=/tmp/mysql-connector-j-${MYSQL_VERSION}.jar --dependencies=javax.api,javax.transaction.api
/subsystem=datasources/jdbc-driver=mysql:add(driver-name="mysql",driver-module-name="com.mysql.mysql-connector-j",driver-xa-datasource-class-name=com.mysql.cj.jdbc.MysqlXADataSource)

module add --name=org.postgresql.postgresql --slot=main --resources=/tmp/postgresql-${POSTGRESQL_VERSION}.jar --dependencies=javax.api,javax.transaction.api
/subsystem=datasources/jdbc-driver=postgresql:add(driver-name="postgresql",driver-module-name="org.postgresql.postgresql",driver-xa-datasource-class-name=org.postgresql.xa.PGXADataSource)

run-batch
EOF
        /operaton/bin/jboss-cli.sh --file=batch.cli
        rm -rf /operaton/standalone/configuration/standalone_xml_history/current/*
        # move application files temporarily, to add them again in a separate docker layer (please see the second stage of Dockerfile)
        mkdir -p /tmp/operaton-app/standalone
        mkdir -p /tmp/operaton-app/modules/org
        mv /operaton/standalone/deployments /tmp/operaton-app/standalone/deployments
        mv /operaton/modules/org/operaton /tmp/operaton-app/modules/org/operaton
        ;;
    operaton)
        cp /tmp/mysql-connector-j-"${MYSQL_VERSION}".jar /operaton/configuration/userlib
        cp /tmp/postgresql-"${POSTGRESQL_VERSION}".jar /operaton/configuration/userlib
        # move application files temporarily, to add them again in a separate docker layer  (please see the second stage of Dockerfile)
        mkdir -p /tmp/operaton-app/internal
        mkdir -p /tmp/operaton-app/internal/webapps
        mv /operaton/internal/operaton-bpm.jar /tmp/operaton-app/internal/operaton-bpm.jar
        mv /operaton/internal/webapps/operaton-* /tmp/operaton-app/internal/webapps/
        install_swaggerui
        ;;
    tomcat*)
        cp /tmp/mysql-connector-j-"${MYSQL_VERSION}".jar /operaton/lib
        cp /tmp/postgresql-"${POSTGRESQL_VERSION}".jar /operaton/lib
        # remove default CATALINA_OPTS from environment settings
        echo "" > /operaton/bin/setenv.sh
        # move application files temporarily, to add them again in a separate docker layer  (please see the second stage of Dockerfile)
        mkdir -p /tmp/operaton-app/lib
        mv /operaton/webapps /tmp/operaton-app/webapps
        mv /operaton/lib/operaton-* /tmp/operaton-app/lib/
        ;;
esac

# download Prometheus JMX Exporter. 
copy_artifact io.prometheus.jmx jmx_prometheus_javaagent "${JMX_PROMETHEUS_VERSION}"

mkdir -p /operaton/javaagent
cp /tmp/jmx_prometheus_javaagent-"${JMX_PROMETHEUS_VERSION}".jar /operaton/javaagent/jmx_prometheus_javaagent.jar
