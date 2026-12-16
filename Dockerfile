FROM alpine:3.25 AS builder

ARG VERSION
ARG DISTRO=operaton
ARG SNAPSHOT=true

ARG POSTGRESQL_VERSION
ARG MYSQL_VERSION

ARG JMX_PROMETHEUS_VERSION=0.12.0
ARG SWAGGER_UI_VERSION=5.32.0

RUN apk add -q --no-cache \
        bash \
        ca-certificates \
        jq \
        maven \
        tar \
        wget

COPY download.sh resolve-dependencies.sh operaton-operaton.sh operaton-tomcat.sh operaton-wildfly.sh  /tmp/
# The local Maven repository that CI prepares with resolve-dependencies.sh. The wildcard makes it optional.
COPY m2-repositor[y] /tmp/m2-repository/

RUN /tmp/download.sh ${VERSION} ${DISTRO}
COPY operaton-lib.sh /operaton/


##### FINAL IMAGE #####

FROM alpine:3.25

ARG VERSION=7.23.0
ARG DISTRO=operaton
# Alpine package suffix, e.g. 17, 21 or 25
ARG JAVA_VERSION=17

ENV OPERATON_DB_VERSION=${VERSION}
ENV DB_DRIVER=
ENV DB_URL=
ENV DB_USERNAME=
ENV DB_PASSWORD=
ENV DB_CONN_MAXACTIVE=20
ENV DB_CONN_MINIDLE=5
ENV DB_CONN_MAXIDLE=20
ENV DB_VALIDATE_ON_BORROW=false
ENV DB_VALIDATION_QUERY="SELECT 1"
ENV SKIP_DB_CONFIG=
ENV WAIT_FOR=
ENV WAIT_FOR_TIMEOUT=30
ENV TZ=UTC
ENV DEBUG=false
ENV JAVA_OPTS=""
ENV JAVA_HOME=/usr/lib/jvm/java-${JAVA_VERSION}-openjdk
ENV JMX_PROMETHEUS=false
ENV JMX_PROMETHEUS_CONF=/operaton/javaagent/prometheus-jmx.yml
ENV JMX_PROMETHEUS_PORT=9404

EXPOSE 8080 8000 9404

# Downgrading wait-for-it is necessary until this PR is merged
# https://github.com/vishnubob/wait-for-it/pull/68
# The minimum JRE versions contain the fix for CVE-2026-114938. They also
# keep a cached layer with an older JRE from being reused.
RUN case "$JAVA_VERSION" in \
        17) JRE_MIN_VERSION=17.0.21.1_p2-r0 ;; \
        21) JRE_MIN_VERSION=21.0.13.1_p2-r0 ;; \
        25) JRE_MIN_VERSION=25.0.5.1_p2-r0 ;; \
        *) echo "Unsupported JAVA_VERSION: $JAVA_VERSION" && exit 1 ;; \
    esac && \
    apk add -q --no-cache \
        bash \
        ca-certificates \
        curl \
        "openjdk${JAVA_VERSION}-jre-headless>=${JRE_MIN_VERSION}" \
        tzdata \
        tini \
        xmlstarlet \
    && curl -o /usr/local/bin/wait-for-it.sh \
      "https://raw.githubusercontent.com/vishnubob/wait-for-it/a454892f3c2ebbc22bd15e446415b8fcb7c1cfa4/wait-for-it.sh" \
    && chmod +x /usr/local/bin/wait-for-it.sh

RUN addgroup -g 1000 -S operaton && \
    adduser -u 1000 -S operaton -G operaton -h /operaton -s /bin/bash -D operaton
WORKDIR /operaton
USER operaton

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["./operaton.sh"]

COPY --chown=operaton:operaton --from=builder /operaton .

COPY --chown=operaton:operaton --from=builder /tmp/operaton-app /tmp/operaton-app

RUN case "$DISTRO" in \
    wildfly) \
        mv /tmp/operaton-app/standalone/deployments /operaton/standalone/deployments && \
        mv /tmp/operaton-app/modules/org/operaton /operaton/modules/org/operaton ;; \
    tomcat) \
        mv /tmp/operaton-app/webapps /operaton/webapps && \
        mv /tmp/operaton-app/lib/operaton-* /operaton/lib/ ;; \
    operaton | run) \
        mv /tmp/operaton-app/internal/operaton-bpm.jar /operaton/internal/operaton-bpm.jar && \
        mv /tmp/operaton-app/internal/webapps/operaton-* /operaton/internal/webapps/ ;; \
    *) \
        echo "Unknown DISTRO: $DISTRO" && exit 1 ;; \
esac && \
    rm -rf /tmp/operaton-app