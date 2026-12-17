{{/*
StatefulSet of a Kafka role. Input: (dict "root" $ "component" "broker")
*/}}
{{- define "kafka.statefulset" -}}
{{- $root := .root }}
{{- $component := .component }}
{{- $values := index $root.Values $component }}
{{- $ctx := dict "root" $root "component" $component }}
{{- $name := include "kafka.componentName" $ctx }}
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: {{ $name }}
  namespace: {{ include "kafka.namespace" $root }}
  labels:
    {{- include "kafka.componentLabels" $ctx | nindent 4 }}
  {{- with $values.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  replicas: {{ $values.replicas }}
  serviceName: {{ include "kafka.headlessServiceName" $ctx }}
  podManagementPolicy: Parallel
  updateStrategy:
    type: RollingUpdate
  selector:
    matchLabels:
      {{- include "kafka.componentSelectorLabels" $ctx | nindent 6 }}
  {{- with $values.persistence.retentionPolicy }}
  persistentVolumeClaimRetentionPolicy:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  template:
    metadata:
      labels:
        {{- include "kafka.componentLabels" $ctx | nindent 8 }}
        {{- with $values.podLabels }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      annotations:
        checksum/log4j2: {{ tpl ($root.Files.Get "files/log4j2.yaml") $root | sha256sum }}
        {{- if $root.Values.jmxExporter.enabled }}
        checksum/jmx-exporter-config: {{ include "kafka.jmxExporterConfig" $root | sha256sum }}
        {{- end }}
        {{- with $values.podAnnotations }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
    spec:
      serviceAccountName: {{ include "kafka.serviceAccountName" $root }}
      automountServiceAccountToken: false
      enableServiceLinks: false
      terminationGracePeriodSeconds: {{ $values.terminationGracePeriodSeconds }}
      {{- with $root.Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $values.priorityClassName }}
      priorityClassName: {{ . }}
      {{- end }}
      {{- with $root.Values.podSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      containers:
        - name: kafka
          image: {{ include "kafka.image" (dict "image" $root.Values.image "defaultTag" $root.Chart.AppVersion) | quote }}
          imagePullPolicy: {{ $root.Values.image.pullPolicy }}
          env:
            - name: POD_NAME
              valueFrom:
                fieldRef:
                  fieldPath: metadata.name
            - name: POD_INDEX
              valueFrom:
                fieldRef:
                  fieldPath: metadata.labels['apps.kubernetes.io/pod-index']
            - name: CLUSTER_ID
              value: {{ required "clusterID is required, generate one with 'kafka-storage.sh random-uuid'" $root.Values.clusterID | quote }}
            {{- with $values.heapOpts }}
            - name: KAFKA_HEAP_OPTS
              value: {{ . | quote }}
            {{- end }}
            {{- if $root.Values.jmxExporter.enabled }}
            - name: KAFKA_JMX_PORT
              value: {{ include "kafka.port.jmx" $root | quote }}
            - name: KAFKA_JMX_HOSTNAME
              value: 127.0.0.1
            - name: KAFKA_JMX_OPTS
              value: "-Dcom.sun.management.jmxremote=true -Dcom.sun.management.jmxremote.authenticate=false -Dcom.sun.management.jmxremote.ssl=false -Dcom.sun.management.jmxremote.host=127.0.0.1"
            {{- end }}
            {{- if $root.Values.tls.enabled }}
            - name: KAFKA_SSL_KEYSTORE_PASSWORD
              value: {{ $root.Values.tls.keystorePassword | quote }}
            - name: KAFKA_SSL_TRUSTSTORE_PASSWORD
              value: {{ $root.Values.tls.keystorePassword | quote }}
            {{- end }}
            {{- range $key, $value := (include "kafka.configuration" $ctx | fromYaml) }}
            - name: {{ include "kafka.propertyEnvName" $key }}
              value: {{ include "kafka.propertyValue" $value | quote }}
            {{- end }}
            {{- with $root.Values.extraEnv }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
            {{- with $values.extraEnv }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
          ports:
            {{- if eq $component "controller" }}
            - name: controller
              containerPort: {{ include "kafka.port.controller" $root }}
              protocol: TCP
            {{- else }}
            - name: client
              containerPort: {{ include "kafka.port.client" $root }}
              protocol: TCP
            - name: internal
              containerPort: {{ include "kafka.port.internal" $root }}
              protocol: TCP
            {{- end }}
          {{- with $values.resources }}
          resources:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $root.Values.containerSecurityContext }}
          securityContext:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $values.startupProbe }}
          startupProbe:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $values.livenessProbe }}
          livenessProbe:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $values.readinessProbe }}
          readinessProbe:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          volumeMounts:
            - name: tmp
              mountPath: /tmp
            - name: config
              mountPath: /opt/kafka/config
            - name: logs
              mountPath: /opt/kafka/logs
            - name: log4j2
              mountPath: /mnt/shared/config
              readOnly: true
            - name: data
              mountPath: /var/lib/kafka/data
            {{- if $root.Values.tls.enabled }}
            - name: tls
              mountPath: /etc/kafka/tls
              readOnly: true
            {{- end }}
            {{- with $values.extraVolumeMounts }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
        {{- if $root.Values.jmxExporter.enabled }}
        - name: jmx-exporter
          image: {{ include "kafka.image" (dict "image" $root.Values.jmxExporter.image) | quote }}
          imagePullPolicy: {{ $root.Values.jmxExporter.image.pullPolicy }}
          args:
            - {{ include "kafka.port.jmxExporter" $root | quote }}
            - /etc/jmx-exporter/config.yaml
          ports:
            - name: metrics
              containerPort: {{ include "kafka.port.jmxExporter" $root }}
              protocol: TCP
          {{- with $root.Values.jmxExporter.resources }}
          resources:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $root.Values.containerSecurityContext }}
          securityContext:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          livenessProbe:
            tcpSocket:
              port: metrics
            periodSeconds: 10
            timeoutSeconds: 5
          readinessProbe:
            tcpSocket:
              port: metrics
            periodSeconds: 10
            timeoutSeconds: 5
          volumeMounts:
            - name: jmx-exporter-config
              mountPath: /etc/jmx-exporter
              readOnly: true
            - name: tmp
              mountPath: /tmp
        {{- end }}
      {{- with $values.nodeSelector }}
      nodeSelector:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if $values.affinity }}
      affinity:
        {{- toYaml $values.affinity | nindent 8 }}
      {{- else if $values.podAntiAffinity }}
      affinity:
        podAntiAffinity:
          {{- if eq $values.podAntiAffinity "hard" }}
          requiredDuringSchedulingIgnoredDuringExecution:
            - topologyKey: kubernetes.io/hostname
              labelSelector:
                matchLabels:
                  {{- include "kafka.componentSelectorLabels" $ctx | nindent 18 }}
          {{- else }}
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100
              podAffinityTerm:
                topologyKey: kubernetes.io/hostname
                labelSelector:
                  matchLabels:
                    {{- include "kafka.componentSelectorLabels" $ctx | nindent 20 }}
          {{- end }}
      {{- end }}
      {{- with $values.tolerations }}
      tolerations:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with $values.topologySpreadConstraints }}
      topologySpreadConstraints:
        {{- range . }}
        - {{ toYaml (mergeOverwrite (dict "labelSelector" (dict "matchLabels" (include "kafka.componentSelectorLabels" $ctx | fromYaml))) .) | nindent 10 | trim }}
        {{- end }}
      {{- end }}
      volumes:
        - name: tmp
          emptyDir: {}
        - name: config
          emptyDir: {}
        - name: logs
          emptyDir: {}
        - name: log4j2
          configMap:
            name: {{ include "kafka.componentName" (dict "root" $root "component" "log4j2") }}
        {{- if $root.Values.tls.enabled }}
        - name: tls
          secret:
            secretName: {{ printf "%s-tls" $name }}
        {{- end }}
        {{- if $root.Values.jmxExporter.enabled }}
        - name: jmx-exporter-config
          configMap:
            name: {{ include "kafka.componentName" (dict "root" $root "component" "jmx-exporter") }}
        {{- end }}
        {{- with $values.extraVolumes }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
  volumeClaimTemplates:
    - apiVersion: v1
      kind: PersistentVolumeClaim
      metadata:
        name: data
        labels:
          {{- include "kafka.componentSelectorLabels" $ctx | nindent 10 }}
        {{- with $values.persistence.annotations }}
        annotations:
          {{- toYaml . | nindent 10 }}
        {{- end }}
      spec:
        accessModes:
          {{- toYaml $values.persistence.accessModes | nindent 10 }}
        {{- with $values.persistence.storageClassName }}
        storageClassName: {{ . | quote }}
        {{- end }}
        resources:
          requests:
            storage: {{ $values.persistence.size | quote }}
{{- end }}
