#!/usr/bin/env bash
# Applies the topics and ACLs of the chart values. Rendered by Helm; values are shell-quoted.
set -uo pipefail

BOOTSTRAP={{ include "kafka.shellQuote" (include "kafka.bootstrapServer" .) }}
WAIT_TIMEOUT={{ int .Values.provisioning.waitTimeoutSeconds }}
ARGS=(--bootstrap-server "$BOOTSTRAP")
{{- if .Values.tls.enabled }}
cat > /tmp/client.properties <<PROPERTIES
security.protocol=SSL
ssl.keystore.type=PKCS12
ssl.keystore.location=/etc/kafka/tls/keystore.p12
ssl.keystore.password=${KEYSTORE_PASSWORD}
ssl.truststore.type=PKCS12
ssl.truststore.location=/etc/kafka/tls/truststore.p12
ssl.truststore.password=${KEYSTORE_PASSWORD}
PROPERTIES
ARGS+=(--command-config /tmp/client.properties)
{{- end }}
BIN=/opt/kafka/bin
FAILED=0

echo "Waiting for $BOOTSTRAP"
deadline=$((SECONDS + WAIT_TIMEOUT))
until TOPICS=$("$BIN/kafka-topics.sh" "${ARGS[@]}" --describe --exclude-internal 2>/tmp/describe.err); do
  if (( SECONDS >= deadline )); then
    cat /tmp/describe.err >&2
    echo "Kafka not reachable after ${WAIT_TIMEOUT}s" >&2
    exit 1
  fi
  sleep 10
done

# ensure_topic NAME PARTITIONS REPLICATION_FACTOR [CONFIG...]; empty PARTITIONS/REPLICATION_FACTOR use the cluster defaults
ensure_topic() {
  local name=$1 partitions=$2 rf=$3
  shift 3
  local summary current current_rf
  summary=$(grep -E "^Topic: ${name//./\\.}[[:space:]]" <<<"$TOPICS" | head -n 1)
  if [[ -z "$summary" ]]; then
    echo "Creating topic $name"
    local create=(--create --if-not-exists --topic "$name")
    [[ -n "$partitions" ]] && create+=(--partitions "$partitions")
    [[ -n "$rf" ]] && create+=(--replication-factor "$rf")
    "$BIN/kafka-topics.sh" "${ARGS[@]}" "${create[@]}" || { FAILED=1; return; }
  else
    current=$(sed -nE 's/.*PartitionCount: ([0-9]+).*/\1/p' <<<"$summary")
    current_rf=$(sed -nE 's/.*ReplicationFactor: ([0-9]+).*/\1/p' <<<"$summary")
    if [[ -n "$partitions" && "$partitions" -gt "$current" ]]; then
      echo "Increasing partitions of $name from $current to $partitions"
      "$BIN/kafka-topics.sh" "${ARGS[@]}" --alter --topic "$name" --partitions "$partitions" || FAILED=1
    elif [[ -n "$partitions" && "$partitions" -lt "$current" ]]; then
      echo "WARNING: topic $name has $current partitions, Kafka can not reduce them to $partitions" >&2
    fi
    if [[ -n "$rf" && "$rf" != "$current_rf" ]]; then
      echo "WARNING: topic $name has replication factor $current_rf, changing it to $rf needs kafka-reassign-partitions.sh" >&2
    fi
  fi
  if (( $# > 0 )); then
    local IFS=,
    echo "Setting config of $name: $*"
    "$BIN/kafka-configs.sh" "${ARGS[@]}" --alter --entity-type topics --entity-name "$name" --add-config "$*" || FAILED=1
  fi
}

# add_acl PERMISSION PRINCIPAL HOST PATTERN_TYPE RESOURCE_TYPE RESOURCE_NAME OPERATION...
add_acl() {
  local permission=$1 principal=$2 host=$3 pattern=$4 type=$5 name=$6
  shift 6
  local acl=(--add --force --resource-pattern-type "$pattern")
  if [[ "$permission" == "deny" ]]; then
    acl+=(--deny-principal "$principal" --deny-host "$host")
  else
    acl+=(--allow-principal "$principal" --allow-host "$host")
  fi
  case "$type" in
    topic) acl+=(--topic "$name") ;;
    group) acl+=(--group "$name") ;;
    transactionalId) acl+=(--transactional-id "$name") ;;
    cluster) acl+=(--cluster) ;;
  esac
  local op
  for op in "$@"; do acl+=(--operation "$op"); done
  echo "Adding ACL: $permission $principal $* on $type $name ($pattern)"
  "$BIN/kafka-acls.sh" "${ARGS[@]}" "${acl[@]}" >/dev/null || FAILED=1
}

{{- range .Values.topics }}
ensure_topic {{ include "kafka.shellQuote" .name }} {{ include "kafka.shellQuote" (.partitions | default "") }} {{ include "kafka.shellQuote" (.replicationFactor | default "") }}
{{- range $key, $value := .config }}
{{- $value = include "kafka.propertyValue" $value }} {{ include "kafka.shellQuote" (printf "%s=%s" $key (ternary (printf "[%s]" $value) $value (contains "," $value))) }}
{{- end }}
{{- end }}

{{- if .Values.authorization.enabled }}
{{- if .Values.exporter.enabled }}
{{- $exporter := printf "User:%s" (include "kafka.componentName" (dict "root" . "component" "exporter")) }}
# Kafka exporter: read-only metadata, offsets and consumer groups
add_acl allow {{ include "kafka.shellQuote" $exporter }} '*' literal cluster kafka-cluster Describe
add_acl allow {{ include "kafka.shellQuote" $exporter }} '*' literal topic '*' Describe
add_acl allow {{ include "kafka.shellQuote" $exporter }} '*' literal group '*' Describe
{{- end }}
{{- range .Values.acls }}
add_acl {{ .permission | default "allow" }} {{ include "kafka.shellQuote" .principal }} {{ include "kafka.shellQuote" (.host | default "*") }} {{ .patternType | default "literal" }} {{ .resourceType }} {{ include "kafka.shellQuote" (.name | default "kafka-cluster") }}{{ range .operations }} {{ . }}{{ end }}
{{- end }}
{{- end }}

exit $FAILED
