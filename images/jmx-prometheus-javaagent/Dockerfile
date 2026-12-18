# syntax=docker/dockerfile:1
# The official Prometheus JMX exporter Java agent, for charts that mount it as image volume. Contains only the jar.
FROM scratch

# renovate: datasource=github-release-attachments depName=prometheus/jmx_exporter
ARG VERSION=1.7.0
ARG SHA256=0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9

ADD --checksum=sha256:${SHA256} \
    https://github.com/prometheus/jmx_exporter/releases/download/${VERSION}/jmx_prometheus_javaagent-${VERSION}.jar \
    /jmx_prometheus_javaagent.jar
