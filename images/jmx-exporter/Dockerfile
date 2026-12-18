# syntax=docker/dockerfile:1
# The official Prometheus JMX exporter Java agent, for charts that mount it as image volume or copy it with an init
# container. Contains only the jar and a static cp.
FROM busybox:1.38.0-musl AS busybox

FROM scratch

# Static busybox called as cp, for the init container that copies the jar when image volumes aren't available
COPY --from=busybox /bin/busybox /bin/cp

# renovate: datasource=github-release-attachments depName=prometheus/jmx_exporter
ARG VERSION=1.7.0
ARG SHA256=0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9

ADD --chmod=0644 --checksum=sha256:${SHA256} \
    https://github.com/prometheus/jmx_exporter/releases/download/${VERSION}/jmx_prometheus_javaagent-${VERSION}.jar \
    /jmx_prometheus_javaagent.jar
