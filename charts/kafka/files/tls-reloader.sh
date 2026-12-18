#!/usr/bin/env bash
# Reloads the broker certificate after cert-manager renewed it. The kubelet updates the mounted Secret; setting the
# same keystore and truststore location again as dynamic config makes Kafka re-read the files. Besides the CLIENT and
# INTERNAL listeners this updates the CONTROLLER client config, which Kafka 4.5+ uses for the broker's connections to
# the controllers (KAFKA-20025).
# Env: NODE_ID, BOOTSTRAP, KEYSTORE_PASSWORD, INTERVAL
set -uo pipefail
: "${NODE_ID:?}" "${BOOTSTRAP:?}" "${KEYSTORE_PASSWORD:?}" "${INTERVAL:?}"

TLS=/etc/kafka/tls
LISTENERS=(client internal controller)
mkdir -p /tmp/tls-reloader
cat > /tmp/tls-reloader/client.properties <<PROPERTIES
security.protocol=SSL
ssl.keystore.type=PKCS12
ssl.keystore.location=${TLS}/keystore.p12
ssl.keystore.password=${KEYSTORE_PASSWORD}
ssl.truststore.type=PKCS12
ssl.truststore.location=${TLS}/truststore.p12
ssl.truststore.password=${KEYSTORE_PASSWORD}
PROPERTIES

configs=()
for listener in "${LISTENERS[@]}"; do
  configs+=("listener.name.${listener}.ssl.keystore.location=${TLS}/keystore.p12")
  configs+=("listener.name.${listener}.ssl.truststore.location=${TLS}/truststore.p12")
done

checksum() { cat "${TLS}/keystore.p12" "${TLS}/truststore.p12" | sha256sum; }

# PID 1 gets no default signal handlers: exit on SIGTERM instead of holding up the pod shutdown
trap 'exit 0' TERM INT

last=$(checksum)
echo "Watching ${TLS} every ${INTERVAL}s for broker ${NODE_ID}"
while true; do
  sleep "$INTERVAL" &
  wait $!
  current=$(checksum)
  [[ "$current" == "$last" ]] && continue
  echo "Certificate changed, reloading listeners ${LISTENERS[*]}"
  if /opt/kafka/bin/kafka-configs.sh --bootstrap-server "$BOOTSTRAP" --command-config /tmp/tls-reloader/client.properties \
      --entity-type brokers --entity-name "$NODE_ID" --alter --add-config "$(IFS=,; echo "${configs[*]}")"; then
    last=$current
  else
    echo "Reload failed, retrying in ${INTERVAL}s" >&2
  fi
done
