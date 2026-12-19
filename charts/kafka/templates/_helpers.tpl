{{/* vim: set filetype=mustache: */}}
{{/*
Expand the name of the chart.
*/}}
{{- define "kafka.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "kafka.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Name of a component: fullname shortened so that "<fullname>-<component>-headless" stays within 63 characters.
Input: (dict "root" $ "component" "broker")
*/}}
{{- define "kafka.componentName" -}}
{{- printf "%s-%s" (include "kafka.fullname" .root | trunc 41 | trimSuffix "-") .component }}
{{- end }}

{{/*
Name of the headless Service of a role. Input: (dict "root" $ "component" "broker")
*/}}
{{- define "kafka.headlessServiceName" -}}
{{- printf "%s-headless" (include "kafka.componentName" .) }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "kafka.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Allow the release namespace to be overridden for multi-namespace deployments in combined charts
*/}}
{{- define "kafka.namespace" -}}
{{- default .Release.Namespace .Values.namespaceOverride }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "kafka.labels" -}}
helm.sh/chart: {{ include "kafka.chart" . }}
{{ include "kafka.selectorLabels" . }}
app.kubernetes.io/version: {{ include "kafka.imageTag" . | trunc 63 | trimSuffix "-" | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: kafka
{{- with .Values.extraLabels }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "kafka.selectorLabels" -}}
app.kubernetes.io/name: {{ include "kafka.name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end }}

{{/*
Common labels of a component. Input: (dict "root" $ "component" "broker")
*/}}
{{- define "kafka.componentLabels" -}}
{{ include "kafka.labels" .root }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
Selector labels of a component. Input: (dict "root" $ "component" "broker")
*/}}
{{/*
Pod template labels: the component labels without helm.sh/chart, so that a chart upgrade alone does not roll the pods.
*/}}
{{- define "kafka.componentPodLabels" -}}
{{- omit (include "kafka.componentLabels" . | fromYaml) "helm.sh/chart" | toYaml }}
{{- end }}

{{- define "kafka.componentSelectorLabels" -}}
{{ include "kafka.selectorLabels" .root }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "kafka.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "kafka.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Kafka image tag, without a digest
*/}}
{{- define "kafka.imageTag" -}}
{{- mustRegexReplaceAllLiteral "@sha.*" (.Values.image.tag | default .Chart.AppVersion | toString) "" }}
{{- end }}

{{/*
Image reference. Input: an image dict with registry, repository and tag, plus an optional default tag
(dict "image" .Values.image "defaultTag" .Chart.AppVersion)
*/}}
{{- define "kafka.image" -}}
{{- $tag := .image.tag | default .defaultTag | toString }}
{{- $separator := ternary "@" ":" (hasPrefix "sha256:" $tag) }}
{{- if .image.registry }}
{{- printf "%s/%s%s%s" .image.registry .image.repository $separator $tag }}
{{- else }}
{{- printf "%s%s%s" .image.repository $separator $tag }}
{{- end }}
{{- end }}

{{/*
Ports
*/}}
{{- define "kafka.port.client" -}}9092{{- end }}
{{- define "kafka.port.controller" -}}9093{{- end }}
{{- define "kafka.port.internal" -}}9094{{- end }}
{{- define "kafka.port.jmxExporter" -}}5556{{- end }}
{{- define "kafka.port.exporter" -}}9308{{- end }}

{{/*
Bootstrap address of the brokers
*/}}
{{- define "kafka.bootstrapServer" -}}
{{- printf "%s.%s.svc.%s:%s" (include "kafka.fullname" .) (include "kafka.namespace" .) .Values.clusterDomain (include "kafka.port.client" .) }}
{{- end }}

{{/*
Static controller quorum (controller.quorum.voters)
*/}}
{{- define "kafka.quorumVoters" -}}
{{- $root := . }}
{{- $name := include "kafka.componentName" (dict "root" $root "component" "controller") }}
{{- $headless := include "kafka.headlessServiceName" (dict "root" $root "component" "controller") }}
{{- $voters := list }}
{{- range $i := until (int .Values.controller.replicas) }}
{{- $voters = append $voters (printf "%d@%s-%d.%s.%s.svc.%s:%s" $i $name $i $headless (include "kafka.namespace" $root) $root.Values.clusterDomain (include "kafka.port.controller" $root)) }}
{{- end }}
{{- join "," $voters }}
{{- end }}

{{/*
Kafka configuration of a role as a YAML dict: chart defaults, then .Values.configuration, then .Values.<role>.configuration.
Input: (dict "root" $ "component" "broker")
*/}}
{{- define "kafka.configuration" -}}
{{- $root := .root }}
{{- $values := index $root.Values .component }}
{{- $ns := include "kafka.namespace" $root }}
{{- $headless := include "kafka.headlessServiceName" . }}
{{- $protocol := ternary "SSL" "PLAINTEXT" $root.Values.tls.enabled }}
{{- $rf := min 3 (int $root.Values.broker.replicas) }}
{{- $isr := max 1 (sub $rf 1) }}
{{- $config := dict
  "process.roles" .component
  "log.dirs" "/var/lib/kafka/data/logs"
  "controller.listener.names" "CONTROLLER"
  "controller.quorum.voters" (include "kafka.quorumVoters" $root)
  "listener.security.protocol.map" (printf "CLIENT:%s,INTERNAL:%s,CONTROLLER:%s" $protocol $protocol $protocol)
  "offsets.topic.replication.factor" $rf
  "transaction.state.log.replication.factor" $rf
  "share.coordinator.state.topic.replication.factor" $rf
  "min.insync.replicas" $isr
  "transaction.state.log.min.isr" $isr
  "share.coordinator.state.topic.min.isr" $isr
}}
{{- if eq .component "controller" }}
{{- /* Kafka 4.4+ only reads default.replication.factor on controllers */}}
{{- $_ := set $config "default.replication.factor" $rf }}
{{- $_ := set $config "node.id" "$(POD_INDEX)" }}
{{- $_ := set $config "listeners" (printf "CONTROLLER://:%s" (include "kafka.port.controller" $root)) }}
{{- else }}
{{- $_ := set $config "node.id" "100$(POD_INDEX)" }}
{{- $_ := set $config "listeners" (printf "CLIENT://:%s,INTERNAL://:%s" (include "kafka.port.client" $root) (include "kafka.port.internal" $root)) }}
{{- $host := printf "$(POD_NAME).%s.%s.svc.%s" $headless $ns $root.Values.clusterDomain }}
{{- $_ := set $config "advertised.listeners" (printf "CLIENT://%s:%s,INTERNAL://%s:%s" $host (include "kafka.port.client" $root) $host (include "kafka.port.internal" $root)) }}
{{- $_ := set $config "inter.broker.listener.name" "INTERNAL" }}
{{- if and $root.Values.rackAwareness.enabled $root.Values.rackAwareness.replicaSelector }}
{{- $_ := set $config "replica.selector.class" "org.apache.kafka.common.replica.RackAwareReplicaSelector" }}
{{- end }}
{{- end }}
{{- if $root.Values.tls.enabled }}
{{- $_ := set $config "ssl.keystore.type" "PKCS12" }}
{{- $_ := set $config "ssl.keystore.location" "/etc/kafka/tls/keystore.p12" }}
{{- $_ := set $config "ssl.truststore.type" "PKCS12" }}
{{- $_ := set $config "ssl.truststore.location" "/etc/kafka/tls/truststore.p12" }}
{{- $_ := set $config "ssl.client.auth" $root.Values.tls.clientAuth }}
{{- $_ := set $config "ssl.principal.mapping.rules" "RULE:^CN=([^,]+).*$/$1/,DEFAULT" }}
{{- end }}
{{- if $root.Values.authorization.enabled }}
{{- if not (and $root.Values.tls.enabled (eq $root.Values.tls.clientAuth "required")) }}
{{- fail "authorization.enabled needs tls.enabled and tls.clientAuth=required, the principals come from the client certificates" }}
{{- end }}
{{- $_ := set $config "authorizer.class.name" "org.apache.kafka.metadata.authorizer.StandardAuthorizer" }}
{{- $_ := set $config "super.users" (include "kafka.superUsers" $root) }}
{{- end }}
{{- $config = mergeOverwrite $config (deepCopy ($root.Values.configuration | default dict)) (deepCopy ($values.configuration | default dict)) }}
{{- toYaml $config }}
{{- end }}

{{/*
Environment variable name of a Kafka property, the inverse of the conversion in the apache/kafka image:
"_" becomes "__", "-" becomes "___" and "." becomes "_".
*/}}
{{- define "kafka.propertyEnvName" -}}
{{- printf "KAFKA_%s" (. | replace "_" "__" | replace "-" "___" | replace "." "_" | upper) }}
{{- end }}

{{/*
JMX exporter configuration
*/}}
{{- define "kafka.jmxExporterConfig" -}}
{{- if .Values.jmxExporter.config }}
{{- tpl .Values.jmxExporter.config . }}
{{- else }}
{{- .Files.Get "files/jmx-exporter.yaml" }}
{{- end }}
{{- end }}

{{/*
Kafka property value as string. Helm reads YAML numbers as float64, print whole numbers without exponent.
*/}}
{{- define "kafka.propertyValue" -}}
{{- if and (kindIs "float64" .) (eq . (float64 (int64 .))) }}
{{- int64 . }}
{{- else }}
{{- toString . }}
{{- end }}
{{- end }}

{{/*
Kafka cluster ID: .Values.clusterID, else derived from namespace and fullname, so it is stable across upgrades and
renders without lookup. Kafka expects 16 bytes encoded as base64url without padding (22 characters).
*/}}
{{- define "kafka.clusterID" -}}
{{- if .Values.clusterID }}
{{- .Values.clusterID }}
{{- else }}
{{- printf "%s/%s" (include "kafka.namespace" .) (include "kafka.fullname" .) | sha256sum | trunc 16 | b64enc | trimSuffix "==" | replace "+" "-" | replace "/" "_" }}
{{- end }}
{{- end }}

{{/*
Super users when authorization is enabled: the brokers, the controllers, the provisioning Job and authorization.superUsers
*/}}
{{- define "kafka.superUsers" -}}
{{- $users := list }}
{{- range list "broker" "controller" "admin" }}
{{- $users = append $users (printf "User:%s" (include "kafka.componentName" (dict "root" $ "component" .))) }}
{{- end }}
{{- join ";" (concat $users .Values.authorization.superUsers) }}
{{- end }}

{{/*
Whether the provisioning Job is needed: topics, ACLs, or the exporter ACLs when authorization is enabled
*/}}
{{- define "kafka.provisioningEnabled" -}}
{{- if or .Values.topics .Values.acls (and .Values.authorization.enabled .Values.exporter.enabled) }}true{{ end }}
{{- end }}

{{/*
Shell-quote a string with single quotes
*/}}
{{- define "kafka.shellQuote" -}}
'{{ toString . | replace "'" "'\\''" }}'
{{- end }}

{{/*
Pod template of the provisioning Job. Its hash names the Job.
*/}}
{{- define "kafka.provisioningPodTemplate" -}}
{{- $ctx := dict "root" . "component" "provisioning" }}
{{- $values := .Values.provisioning }}
metadata:
  labels:
    {{- include "kafka.componentPodLabels" $ctx | nindent 4 }}
  annotations:
    checksum/script: {{ print (.Files.Get "files/provisioning.sh") (include "kafka.provisioningPlan" .) | sha256sum }}
    {{- with $values.podAnnotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
spec:
  restartPolicy: Never
  serviceAccountName: {{ include "kafka.serviceAccountName" . }}
  automountServiceAccountToken: false
  enableServiceLinks: false
  {{- with .Values.imagePullSecrets }}
  imagePullSecrets:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- if kindIs "bool" $values.hostUsers }}
  hostUsers: {{ $values.hostUsers }}
  {{- end }}
  {{- with .Values.podSecurityContext }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  containers:
    - name: provisioning
      image: {{ include "kafka.image" (dict "image" $values.image "defaultTag" .Chart.AppVersion) | quote }}
      imagePullPolicy: {{ $values.image.pullPolicy }}
      command: [/bin/bash, /etc/kafka-provisioning/provisioning.sh]
      env:
        # The command-line tools start a JVM per call, optimize for startup time
        - name: KAFKA_HEAP_OPTS
          value: -XX:MaxRAMPercentage=75
        - name: KAFKA_JVM_PERFORMANCE_OPTS
          value: -XX:+UseSerialGC -XX:TieredStopAtLevel=1
        - name: LOG_DIR
          value: /tmp
        - name: BOOTSTRAP
          value: {{ include "kafka.bootstrapServer" . | quote }}
        - name: WAIT_TIMEOUT
          value: {{ int .Values.provisioning.waitTimeoutSeconds | quote }}
        - name: TLS_ENABLED
          value: {{ .Values.tls.enabled | quote }}
        {{- if .Values.tls.enabled }}
        - name: KEYSTORE_PASSWORD
          value: {{ .Values.tls.keystorePassword | quote }}
        {{- end }}
      {{- with $values.resources }}
      resources:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.containerSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      volumeMounts:
        - name: tmp
          mountPath: /tmp
        - name: script
          mountPath: /etc/kafka-provisioning
          readOnly: true
        {{- if .Values.tls.enabled }}
        - name: tls
          mountPath: /etc/kafka/tls
          readOnly: true
        {{- end }}
  {{- with $values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with $values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  volumes:
    - name: tmp
      emptyDir: {}
    - name: script
      configMap:
        name: {{ include "kafka.componentName" $ctx }}
    {{- if .Values.tls.enabled }}
    - name: tls
      secret:
        secretName: {{ printf "%s-tls" (include "kafka.componentName" (dict "root" . "component" "admin")) }}
    {{- end }}
{{- end }}

{{/*
Fail on unknown keys in the items of a list, so a typo does not silently change what the Job applies.
Input: (dict "items" .Values.acls "allowed" (list ...) "path" "acls")
*/}}
{{- define "kafka.validateKeys" -}}
{{- range $i, $item := .items }}
{{- range $key, $_ := $item }}
{{- if not (has $key $.allowed) }}
{{- fail (printf "%s[%d]: unknown key %q, allowed: %s" $.path $i $key (join ", " $.allowed)) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Path of the JMX exporter agent jar in the Kafka container
*/}}
{{- define "kafka.jmxExporterAgentPath" -}}
{{- if .Values.jmxExporter.ociMount }}
{{- printf "/opt/jmx-exporter/%s" (trimPrefix "/" .Values.jmxExporter.agent.path) }}
{{- else -}}
/opt/jmx-exporter/jmx_prometheus_javaagent.jar
{{- end }}
{{- end }}


{{/*
Topics and ACLs as calls of the functions in files/provisioning.sh, sourced by it
*/}}
{{- define "kafka.provisioningPlan" -}}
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
{{- end }}
