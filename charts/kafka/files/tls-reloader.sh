#!/usr/bin/env bash
# Reloads the keystore and truststore of the Kafka listeners when cert-manager renewed the certificate. The kubelet
# updates the mounted Secret; setting the same keystore location again as dynamic config makes Kafka re-read the files.
# Env: ROLE (broker or controller), NODE_ID, BOOTSTRAP, LISTENERS (comma separated), KEYSTORE_PASSWORD, INTERVAL
set -uo pipefail
: "${ROLE:?}" "${NODE_ID:?}" "${BOOTSTRAP:?}" "${LISTENERS:?}" "${KEYSTORE_PASSWORD:?}" "${INTERVAL:?}"

TLS=/etc/kafka/tls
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

if [[ "$ROLE" == "controller" ]]; then
  TARGET=(--bootstrap-controller "$BOOTSTRAP")
else
  TARGET=(--bootstrap-server "$BOOTSTRAP")
fi

checksum() { cat "${TLS}/keystore.p12" "${TLS}/truststore.p12" | sha256sum; }

last=$(checksum)
echo "Watching ${TLS} every ${INTERVAL}s for node ${NODE_ID} (${ROLE})"
while sleep "$INTERVAL"; do
  current=$(checksum)
  [[ "$current" == "$last" ]] && continue
  configs=()
  IFS=, read -ra listeners <<<"$LISTENERS"
  for listener in "${listeners[@]}"; do
    configs+=("listener.name.${listener,,}.ssl.keystore.location=${TLS}/keystore.p12")
    configs+=("listener.name.${listener,,}.ssl.truststore.location=${TLS}/truststore.p12")
  done
  echo "Certificate changed, reloading listeners ${LISTENERS}"
  if /opt/kafka/bin/kafka-configs.sh "${TARGET[@]}" --command-config /tmp/tls-reloader/client.properties \
      --entity-type brokers --entity-name "$NODE_ID" --alter --add-config "$(IFS=,; echo "${configs[*]}")"; then
    last=$current
  else
    echo "Reload failed, retrying in ${INTERVAL}s" >&2
  fi
done
