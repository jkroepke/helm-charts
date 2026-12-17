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
app.kubernetes.io/name: {{ include "kafka.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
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
{{- define "kafka.port.jmx" -}}5555{{- end }}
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
{{- end }}
{{- if $root.Values.tls.enabled }}
{{- $_ := set $config "ssl.keystore.type" "PKCS12" }}
{{- $_ := set $config "ssl.keystore.location" "/etc/kafka/tls/keystore.p12" }}
{{- $_ := set $config "ssl.truststore.type" "PKCS12" }}
{{- $_ := set $config "ssl.truststore.location" "/etc/kafka/tls/truststore.p12" }}
{{- $_ := set $config "ssl.client.auth" $root.Values.tls.clientAuth }}
{{- $_ := set $config "ssl.principal.mapping.rules" "RULE:^CN=([^,]+).*$/$1/,DEFAULT" }}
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
jmxUrl: service:jmx:rmi:///jndi/rmi://127.0.0.1:{{ include "kafka.port.jmx" . }}/jmxrmi
ssl: false
{{ if .Values.jmxExporter.config }}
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
