# kafka

![Version: 2.1.0](https://img.shields.io/badge/Version-2.1.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 4.4.0](https://img.shields.io/badge/AppVersion-4.4.0-informational?style=flat-square)

Apache Kafka in KRaft mode with dedicated controller and broker StatefulSets

**Homepage:** <https://kafka.apache.org/>

## Installing the Chart

### OCI Registry

```console
helm install kafka oci://ghcr.io/jkroepke/helm-charts/kafka
```

### HTTP Registry

```console
helm repo add jkroepke https://jkroepke.github.io/helm-charts/
helm install kafka jkroepke/kafka
```

## Architecture

The chart runs Kafka in KRaft mode with the official `apache/kafka` image:

* a StatefulSet of controllers (node IDs `0`, `1`, …) forming a static quorum,
* a StatefulSet of brokers (node IDs `1000`, `1001`, …),
* a client Service `<fullname>:9092` as bootstrap address, and headless Services for the pods,
* optionally the [Kafka exporter](https://github.com/danielqsj/kafka_exporter) and the
  [JMX exporter](https://github.com/prometheus/jmx_exporter) as Java agent in the Kafka JVM.

The JMX exporter agent is mounted read-only from the image `ghcr.io/jkroepke/helm-charts/jmx-exporter`
as [image volume](https://kubernetes.io/docs/tasks/configure-pod-container/image-volumes/), so it needs Kubernetes 1.35+
and a container runtime that supports image volumes (containerd 2.1+, CRI-O 1.31+). The image contains only the
official jar and is built from `images/jmx-exporter` in this repository. Nothing is downloaded at runtime;
mirror the image like any other image with `jmxExporter.agent.image`.
Without image volumes, set `jmxExporter.ociMount=false`: an init container then copies the jar from the same image
into an emptyDir (the default image has a static `cp` for that).

The [Docker Hardened Image](https://hub.docker.com/hardened-images/catalog/dhi/jmx-exporter) works too, but `dhi.io`
needs a Docker account and an image pull secret, and it has no `cp`, so only with `ociMount: true`:

```yaml
imagePullSecrets:
  - name: dhi-io
jmxExporter:
  enabled: true
  agent:
    image:
      registry: dhi.io
      repository: jmx-exporter
      tag: "1.5.0"
    path: /opt/jmx-exporter/jmx_prometheus_javaagent.jar
```

`apache/kafka-native` works too. It can't load the JMX exporter Java agent, so set `jmxExporter.enabled=false`.

The brokers listen on `CLIENT` (9092) for clients and `INTERNAL` (9094) for replication, the controllers on `CONTROLLER` (9093).
Kafka configuration goes into `configuration`, `controller.configuration` and `broker.configuration` with the
property names from the [Kafka documentation](https://kafka.apache.org/documentation/#configuration).
Replication factors default to `min(3, broker.replicas)`, and the minimum in-sync replicas to one less.

## TLS

With `tls.enabled`, all listeners use TLS with certificates from [cert-manager](https://cert-manager.io/) v1.17 or newer.
Without `tls.issuerRef.name`, the chart creates a self-signed root CA and an Issuer `<fullname>-ca`. Applications in the
same namespace can request client certificates from that Issuer:

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: my-app-kafka
spec:
  secretName: my-app-kafka
  commonName: my-app # Kafka principal User:my-app
  usages:
    - client auth
  issuerRef:
    name: kafka-ca
    kind: Issuer
```

Brokers reload a renewed certificate without a restart: the `tls.reloader` sidecar watches the mounted Secret and sets
the keystore and truststore location of the CLIENT and INTERNAL listeners and of the CONTROLLER client config again as
dynamic config, which makes Kafka re-read the files. Kafka before 4.5 keeps the old certificate for the broker's
connections to the controllers (KAFKA-20025), so with 4.4 restart the brokers within `renewBefore` as well.
Controllers only read their keystore at startup (KAFKA-20583), so roll them after a renewal, for example with
[Reloader](https://github.com/stakater/Reloader) (`reloader.stakater.com/auto: "true"` in `controller.annotations`).

## Rolling updates

A StatefulSet restarts the next pod once the previous one is ready. A broker opens its ports before its replicas have
caught up, so with a TCP check the next broker could go down while partitions are still under-replicated, and
`acks=all` producers would fail below `min.insync.replicas`. With `jmxExporter.enabled`, the broker startup probe
waits until the broker is running and its replica fetchers caught up (`broker.startupProbeCatchUp`). Without the JMX
exporter, or with `broker.startupProbeCatchUp.enabled=false`, it checks the client port.

## Topics and ACLs

Without an operator, the chart manages topics, ACLs and client certificates from the values. A Job applies `topics` and
`acls` with the Kafka command-line tools. It is named after a hash of its content, so Helm, Argo CD and Flux run it again whenever
the topics or ACLs change. It is additive: missing topics are created, partitions are only increased, topic `config` is
set, ACLs are added. Nothing is deleted, and fewer partitions or another replication factor only print a warning.

```yaml
tls:
  enabled: true
authorization:
  enabled: true
users:
  - name: app-a # Secret <fullname>-user-app-a with a client certificate for User:app-a
topics:
  - name: orders
    partitions: 6
    config:
      retention.ms: 604800000
acls:
  - principal: User:app-a
    resourceType: topic
    name: orders
    operations: [Read, Write, Describe]
  - principal: User:app-a
    resourceType: group
    name: app-a-
    patternType: prefixed
    operations: [Read]
```

`authorization.enabled` turns on the KRaft `StandardAuthorizer` and needs TLS with client certificates. The brokers,
controllers and the Job (`User:<fullname>-admin`) are super users, the Kafka exporter gets read-only Describe ACLs.
Clients without an ACL are denied, so add the ACLs before enabling authorization on an existing cluster. Remove ACLs
that are no longer in the values with `kafka-acls.sh --remove`. A failed Job is not retried after `backoffLimit`; delete it
and upgrade or sync again.

## Rack awareness

`rackAwareness.enabled` sets `broker.rack` of each broker to the zone of its node, so Kafka spreads the replicas of a
partition over zones. It uses the `PodTopologyLabels` admission of Kubernetes 1.35+ (beta, on by default), which copies
`topology.kubernetes.io/zone` and `region` from the node to the pod; no init container or RBAC is needed. Consumers that
set `client.rack` fetch from a replica in their zone (`rackAwareness.replicaSelector`).

## Alerts and dashboards

`prometheusRule.enabled` creates a PrometheusRule with alerts for the controller quorum, offline, under-replicated and
under-min-ISR partitions, offline log directories (these need `jmxExporter.enabled`), missing brokers and consumer group
lag (Kafka exporter) and filling volumes (kubelet volume metrics). Single alerts can be left out with
`prometheusRule.disabledAlerts`. `dashboards.enabled` adds a Grafana dashboard as a ConfigMap with the
`grafana_dashboard: "1"` label of the Grafana chart's dashboard sidecar.

## Network policies

`networkPolicy.enabled` restricts ingress: the controller port (9093) to controllers and brokers, the inter-broker port
(9094) to brokers, the client port (9092) to `networkPolicy.clientPeers` (all if empty) plus the Kafka exporter and the
provisioning Job, and the metrics ports to `networkPolicy.metricsPeers` (all if empty). Egress is not restricted.

## Scaling

Kafka does not move partitions to new brokers, and a removed broker takes its replicas with it. Reassign partitions with
`kafka-reassign-partitions.sh` before scaling brokers down. There is no HorizontalPodAutoscaler for this reason;
`verticalPodAutoscaler` is available for both roles.

### Resizing volumes

`volumeClaimTemplates` of a StatefulSet are immutable. With `controller.statefulSetRecreateJob.enabled` or
`broker.statefulSetRecreateJob.enabled`, a pre-upgrade Job (like in the Loki chart) patches the PVCs to the new
`persistence.size` and deletes the StatefulSet with `--cascade=orphan`; the upgrade recreates it, the pods keep running.
The StorageClass needs `allowVolumeExpansion: true`; otherwise the PVC patch is rejected and the upgrade fails before
anything is changed. The Job compares against the live StatefulSet with `lookup`, so it only works with `helm upgrade`,
not with `helm template` or Argo CD. If the pod template was changed outside of Helm (`kubectl rollout restart`, Reloader),
the recreated StatefulSet rolls the pods once.

## Upgrading

### 2.0.0

`values.schema.json` now rejects unknown keys at every level, not only at the top level.

* What is breaking: a misspelled or unsupported key, e.g. `broker.replica` or `tls.enable`, was silently ignored before.
  Now `helm install`, `helm upgrade`, `helm template` and `helm lint` fail with `additional properties '...' not allowed`.
  `persistence.retentionPolicy` accepts only `whenDeleted` and `whenScaled` with `Retain` or `Delete`.
* Who is affected: only releases whose values contain such keys. The rendered manifests are otherwise unchanged.
* How to proceed: run `helm template` with your values against the new version and remove or correct the reported keys.

Maps with free keys stay open, e.g. `configuration`, labels, annotations, `resources`, `affinity`, security contexts and
probes. `global` stays open too, for values from a parent chart.

## Maintainers

| Name | Email | URL |
| ---- | ------ | --- |
| jkroepke | <github@jkroepke.de> | <https://github.com/jkroepke> |

## Source Code

* <https://github.com/jkroepke/helm-charts/tree/main/charts/kafka>
* <https://github.com/apache/kafka>
* <https://github.com/danielqsj/kafka_exporter>

## Requirements

Kubernetes: `>=1.29.0-0`

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| acls | list | `[]` | ACLs added by the provisioning Job when `authorization.enabled`. `name` is the resource name (`*` for all, not used for `cluster`), `patternType` defaults to `literal`, `permission` to `allow` and `host` to `*`. ACLs removed from this list are not deleted, remove them with `kafka-acls.sh --remove`. |
| authorization | object | `{"enabled":false,"superUsers":[]}` | Authorization with the KRaft `StandardAuthorizer` on controllers and brokers. Needs `tls.enabled` and `tls.clientAuth: required`, because the principal comes from the client certificate. Clients without a matching ACL are denied. The brokers, controllers and the provisioning Job (`User:<fullname>-admin`) are super users; the Kafka exporter gets Describe ACLs on the cluster, all topics and all groups. |
| authorization.enabled | bool | `false` | Enable authorization. Clients without ACLs lose access, so add `acls` before enabling it on an existing cluster. |
| authorization.superUsers | list | `[]` | Extra super users, e.g. `["User:ops"]` |
| broker.affinity | object | `{}` | Affinity, replaces the `podAntiAffinity` preset |
| broker.annotations | object | `{}` | Annotations of the StatefulSet |
| broker.configuration | object | `{}` | Kafka configuration for brokers only, merged over `configuration` |
| broker.extraEnv | list | `[]` | Extra environment variables for the broker containers |
| broker.extraVolumeMounts | list | `[]` | Extra volume mounts for the Kafka container |
| broker.extraVolumes | list | `[]` | Extra volumes |
| broker.heapOpts | string | `"-XX:InitialRAMPercentage=50 -XX:MaxRAMPercentage=50"` | JVM heap options (`KAFKA_HEAP_OPTS`), relative to the memory limit. Kafka relies on the page cache, so keep the heap well below the limit. Ignored by the native image. |
| broker.hostUsers | string | `nil` | Set to `false` to run the pods in a user namespace (Kubernetes 1.33+, needs runtime and filesystem support), see https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/. Unset uses the cluster default. |
| broker.livenessProbe | object | `{"failureThreshold":3,"periodSeconds":10,"tcpSocket":{"port":"internal"},"timeoutSeconds":5}` | Liveness probe |
| broker.nodeSelector | object | `{}` | Node selector |
| broker.persistence | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"retentionPolicy":{},"size":"8Gi","storageClassName":""}` | Persistent volume for the log directory |
| broker.persistence.accessModes | list | `["ReadWriteOnce"]` | Access modes |
| broker.persistence.annotations | object | `{}` | Annotations of the PersistentVolumeClaims |
| broker.persistence.retentionPolicy | object | `{}` | `persistentVolumeClaimRetentionPolicy` of the StatefulSet |
| broker.persistence.size | string | `"8Gi"` | Size of the volume |
| broker.persistence.storageClassName | string | `""` | Storage class. Empty uses the cluster default. |
| broker.podAnnotations | object | `{}` | Extra pod annotations |
| broker.podAntiAffinity | string | `"soft"` | Pod anti-affinity preset that spreads the pods over nodes. Ignored if `affinity` is set. |
| broker.podDisruptionBudget | object | `{"maxUnavailable":1}` | PodDisruptionBudget, set to `null` to disable it |
| broker.podLabels | object | `{}` | Extra pod labels |
| broker.priorityClassName | string | `""` | Priority class name |
| broker.readinessProbe | object | `{"failureThreshold":3,"periodSeconds":10,"tcpSocket":{"port":"client"},"timeoutSeconds":5}` | Readiness probe |
| broker.replicas | int | `3` | Number of brokers. Broker node IDs are `100<pod index>` (1000, 1001, …), so they never collide with controller IDs. Kafka does not move partitions when brokers are added or removed; reassign them with `kafka-reassign-partitions.sh`. |
| broker.resources | object | `{"limits":{"memory":"2Gi"},"requests":{"cpu":"250m","memory":"2Gi"}}` | Resource requests and limits of the Kafka container |
| broker.service | object | `{"annotations":{},"labels":{}}` | Client Service, the bootstrap address for clients (`<fullname>:9092`) |
| broker.service.annotations | object | `{}` | Service annotations |
| broker.service.labels | object | `{}` | Service labels |
| broker.startupProbe | object | `{"failureThreshold":360,"periodSeconds":10,"timeoutSeconds":5}` | Startup probe. Log recovery after an unclean shutdown and catching up with the replicas can take long; the liveness probe only starts after this one, and a rolling update only restarts the next broker after it. Without a handler (`exec`, `httpGet`, `tcpSocket` or `grpc`) the chart adds one: the catch-up check, see `startupProbeCatchUp`, otherwise a TCP check of the client port. |
| broker.startupProbeCatchUp | object | `{"enabled":true,"maxLag":0}` | Catch-up check of the startup probe. Needs `jmxExporter.enabled`; without the JMX exporter the startup probe checks the client port. |
| broker.startupProbeCatchUp.enabled | bool | `true` | Let the startup probe pass only once the broker is running (BrokerState 3) and its replica fetchers caught up (`kafka.server:type=ReplicaFetcherManager,name=MaxLag`), so a rolling update waits for in-sync replicas |
| broker.startupProbeCatchUp.maxLag | int | `0` | Highest replica fetcher lag in messages at which the check passes |
| broker.statefulSetRecreateJob | object | `{"enabled":false}` | Pre-upgrade Job that resizes the volumes when `persistence.size` changes: it patches the PVCs and deletes the StatefulSet with `--cascade=orphan`, so the upgrade recreates it with the new size while the pods keep running. Needs a StorageClass with `allowVolumeExpansion` and only works with `helm upgrade`: `helm template` and Argo CD can not look up the current StatefulSet. |
| broker.statefulSetRecreateJob.enabled | bool | `false` | Enable the Job |
| broker.terminationGracePeriodSeconds | int | `120` | Grace period for the controlled shutdown, which moves partition leadership away before the broker stops |
| broker.tolerations | list | `[]` | Tolerations |
| broker.topologySpreadConstraints | list | `[]` | Topology spread constraints. `labelSelector` defaults to the pods of this role. |
| broker.verticalPodAutoscaler | object | `{"controlledResources":["cpu","memory"],"controlledValues":"RequestsAndLimits","enabled":false,"maxAllowed":{},"minAllowed":{},"updateMode":"Off"}` | VerticalPodAutoscaler, needs the VPA CRDs. The heap follows the memory limit through `heapOpts`. There is no HorizontalPodAutoscaler: Kafka does not rebalance partitions onto new brokers, and removing a broker without reassigning its partitions first loses replicas. |
| broker.verticalPodAutoscaler.controlledResources | list | `["cpu","memory"]` | Resources to control |
| broker.verticalPodAutoscaler.controlledValues | string | `"RequestsAndLimits"` | Which resource values to control |
| broker.verticalPodAutoscaler.enabled | bool | `false` | Create a VerticalPodAutoscaler |
| broker.verticalPodAutoscaler.maxAllowed | object | `{}` | Upper bound for the recommendation |
| broker.verticalPodAutoscaler.minAllowed | object | `{}` | Lower bound for the recommendation |
| broker.verticalPodAutoscaler.updateMode | string | `"Off"` | Update mode. `Off` only records recommendations. |
| clusterDomain | string | `"cluster.local"` | Cluster DNS domain, used for the advertised listeners, the controller quorum and the certificate DNS names |
| clusterID | string | `""` | Kafka cluster ID. Defaults to an ID derived from namespace and fullname. The data directories are formatted with it on the first start, so it must never change for an existing cluster. To set one, generate it with `/opt/kafka/bin/kafka-storage.sh random-uuid` in the `apache/kafka` image. |
| configuration | object | `{}` | Kafka configuration shared by controllers and brokers, rendered as `KAFKA_*` environment variables that the image writes to `server.properties`. Keys are Kafka property names. They take precedence over the chart defaults (listeners, node ID, `log.dirs`, and replication factors derived from `broker.replicas`). See https://kafka.apache.org/documentation/#configuration |
| containerSecurityContext | object | `{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"privileged":false,"readOnlyRootFilesystem":true}` | Container security context for all containers |
| controller.affinity | object | `{}` | Affinity, replaces the `podAntiAffinity` preset |
| controller.annotations | object | `{}` | Annotations of the StatefulSet |
| controller.configuration | object | `{}` | Kafka configuration for controllers only, merged over `configuration`. Topic creation defaults such as `num.partitions` and `default.replication.factor` belong here: since Kafka 4.4 brokers warn about them, and 5.0 ignores them on brokers. |
| controller.extraEnv | list | `[]` | Extra environment variables for the controller containers |
| controller.extraVolumeMounts | list | `[]` | Extra volume mounts for the Kafka container |
| controller.extraVolumes | list | `[]` | Extra volumes |
| controller.heapOpts | string | `"-XX:InitialRAMPercentage=75 -XX:MaxRAMPercentage=75"` | JVM heap options (`KAFKA_HEAP_OPTS`), relative to the memory limit. Ignored by the native image. |
| controller.hostUsers | string | `nil` | Set to `false` to run the pods in a user namespace (Kubernetes 1.33+, needs runtime and filesystem support), see https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/. Unset uses the cluster default. |
| controller.livenessProbe | object | `{"failureThreshold":3,"periodSeconds":10,"tcpSocket":{"port":"controller"},"timeoutSeconds":5}` | Liveness probe |
| controller.nodeSelector | object | `{}` | Node selector |
| controller.persistence | object | `{"accessModes":["ReadWriteOnce"],"annotations":{},"retentionPolicy":{},"size":"2Gi","storageClassName":""}` | Persistent volume for the metadata log |
| controller.persistence.accessModes | list | `["ReadWriteOnce"]` | Access modes |
| controller.persistence.annotations | object | `{}` | Annotations of the PersistentVolumeClaims |
| controller.persistence.retentionPolicy | object | `{}` | `persistentVolumeClaimRetentionPolicy` of the StatefulSet |
| controller.persistence.size | string | `"2Gi"` | Size of the volume |
| controller.persistence.storageClassName | string | `""` | Storage class. Empty uses the cluster default. |
| controller.podAnnotations | object | `{}` | Extra pod annotations |
| controller.podAntiAffinity | string | `"soft"` | Pod anti-affinity preset that spreads the pods over nodes. Ignored if `affinity` is set. |
| controller.podDisruptionBudget | object | `{"maxUnavailable":1}` | PodDisruptionBudget, set to `null` to disable it |
| controller.podLabels | object | `{}` | Extra pod labels |
| controller.priorityClassName | string | `""` | Priority class name |
| controller.readinessProbe | object | `{"failureThreshold":3,"periodSeconds":10,"tcpSocket":{"port":"controller"},"timeoutSeconds":5}` | Readiness probe |
| controller.replicas | int | `3` | Number of KRaft controllers. Use an odd number; 3 tolerates one and 5 tolerates two failed controllers. Changing it changes the static quorum and needs a restart of all pods. |
| controller.resources | object | `{"limits":{"memory":"1Gi"},"requests":{"cpu":"100m","memory":"1Gi"}}` | Resource requests and limits of the Kafka container |
| controller.startupProbe | object | `{"failureThreshold":30,"periodSeconds":10,"tcpSocket":{"port":"controller"}}` | Startup probe. Gives the controller time to replay the metadata log before the liveness probe starts. |
| controller.statefulSetRecreateJob | object | `{"enabled":false}` | Pre-upgrade Job that resizes the volumes when `persistence.size` changes: it patches the PVCs and deletes the StatefulSet with `--cascade=orphan`, so the upgrade recreates it with the new size while the pods keep running. Needs a StorageClass with `allowVolumeExpansion` and only works with `helm upgrade`: `helm template` and Argo CD can not look up the current StatefulSet. |
| controller.statefulSetRecreateJob.enabled | bool | `false` | Enable the Job |
| controller.terminationGracePeriodSeconds | int | `60` | Grace period for a clean shutdown |
| controller.tolerations | list | `[]` | Tolerations |
| controller.topologySpreadConstraints | list | `[]` | Topology spread constraints. `labelSelector` defaults to the pods of this role. |
| controller.verticalPodAutoscaler | object | `{"controlledResources":["cpu","memory"],"controlledValues":"RequestsAndLimits","enabled":false,"maxAllowed":{},"minAllowed":{},"updateMode":"Off"}` | VerticalPodAutoscaler, needs the VPA CRDs. The heap follows the memory limit through `heapOpts`. |
| controller.verticalPodAutoscaler.controlledResources | list | `["cpu","memory"]` | Resources to control |
| controller.verticalPodAutoscaler.controlledValues | string | `"RequestsAndLimits"` | Which resource values to control |
| controller.verticalPodAutoscaler.enabled | bool | `false` | Create a VerticalPodAutoscaler |
| controller.verticalPodAutoscaler.maxAllowed | object | `{}` | Upper bound for the recommendation |
| controller.verticalPodAutoscaler.minAllowed | object | `{}` | Lower bound for the recommendation |
| controller.verticalPodAutoscaler.updateMode | string | `"Off"` | Update mode. `Off` only records recommendations. |
| dashboards | object | `{"annotations":{},"enabled":false,"labels":{"grafana_dashboard":"1"},"namespace":""}` | Grafana dashboards as ConfigMaps for the dashboard sidecar of the Grafana chart |
| dashboards.annotations | object | `{}` | Annotations of the ConfigMaps, e.g. `{grafana_folder: Kafka}` |
| dashboards.enabled | bool | `false` | Create the dashboard ConfigMaps |
| dashboards.labels | object | `{"grafana_dashboard":"1"}` | Labels of the ConfigMaps, matched by the sidecar |
| dashboards.namespace | string | `""` | Namespace of the ConfigMaps, defaults to the release namespace |
| enabled | bool | `true` | Only for parent charts that enable or disable this chart as a dependency with `condition: kafka.enabled`. The chart itself ignores it. |
| exporter | object | `{"affinity":{},"enabled":true,"extraArgs":[],"hostUsers":null,"image":{"pullPolicy":"IfNotPresent","registry":"docker.io","repository":"danielqsj/kafka-exporter","tag":"v1.12.0"},"kafkaVersion":"4.0.0","labels":{},"livenessProbe":{"httpGet":{"path":"/healthz","port":"metrics"},"periodSeconds":30,"timeoutSeconds":10},"nodeSelector":{},"podAnnotations":{},"podLabels":{},"priorityClassName":"","readinessProbe":{"httpGet":{"path":"/healthz","port":"metrics"},"periodSeconds":10,"timeoutSeconds":10},"resources":{"limits":{"memory":"256Mi"},"requests":{"cpu":"10m","memory":"64Mi"}},"tolerations":[]}` | Kafka exporter (https://github.com/danielqsj/kafka_exporter) for topic, partition and consumer group metrics |
| exporter.affinity | object | `{}` | Affinity |
| exporter.enabled | bool | `true` | Deploy the Kafka exporter |
| exporter.extraArgs | list | `[]` | Extra arguments, e.g. `--topic.filter=^app-.*` |
| exporter.hostUsers | string | `nil` | Set to `false` to run the pods in a user namespace (Kubernetes 1.33+, needs runtime and filesystem support), see https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/. Unset uses the cluster default. |
| exporter.image | object | `{"pullPolicy":"IfNotPresent","registry":"docker.io","repository":"danielqsj/kafka-exporter","tag":"v1.12.0"}` | Image configuration |
| exporter.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| exporter.image.registry | string | `"docker.io"` | The image registry |
| exporter.image.repository | string | `"danielqsj/kafka-exporter"` | The image repository |
| exporter.image.tag | string | `"v1.12.0"` | Image tag |
| exporter.kafkaVersion | string | `"4.0.0"` | Kafka protocol version used by the exporter (`--kafka.version`). Kafka 4 dropped the protocol versions of Kafka older than 2.1, which is below the exporter default 2.0.0. |
| exporter.labels | object | `{}` | Labels added to all metrics (`--kafka.labels`), e.g. `{kafka_cluster: tempo}` |
| exporter.livenessProbe | object | `{"httpGet":{"path":"/healthz","port":"metrics"},"periodSeconds":30,"timeoutSeconds":10}` | Liveness probe |
| exporter.nodeSelector | object | `{}` | Node selector |
| exporter.podAnnotations | object | `{}` | Extra pod annotations |
| exporter.podLabels | object | `{}` | Extra pod labels |
| exporter.priorityClassName | string | `""` | Priority class name |
| exporter.readinessProbe | object | `{"httpGet":{"path":"/healthz","port":"metrics"},"periodSeconds":10,"timeoutSeconds":10}` | Readiness probe |
| exporter.resources | object | `{"limits":{"memory":"256Mi"},"requests":{"cpu":"10m","memory":"64Mi"}}` | Resource requests and limits |
| exporter.tolerations | list | `[]` | Tolerations |
| extraEnv | list | `[]` | Extra environment variables for the Kafka containers of both roles |
| extraLabels | object | `{}` | Extra labels added to all resources |
| extraManifests | list | `[]` | Extra manifests, rendered with `tpl` |
| fullnameOverride | string | `""` | Override the full name of the resources |
| image | object | `{"pullPolicy":"IfNotPresent","registry":"docker.io","repository":"apache/kafka","tag":""}` | Kafka image. `apache/kafka-native` works too. Its JMX server exposes no Kafka or JVM MBeans, so set `jmxExporter.enabled=false`. |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| image.registry | string | `"docker.io"` | The image registry |
| image.repository | string | `"apache/kafka"` | The image repository |
| image.tag | string | `""` | Image tag, defaults to the chart appVersion |
| imagePullSecrets | list | `[]` | Image pull secrets, e.g. `[{name: registry}]` |
| jmxExporter | object | `{"agent":{"image":{"pullPolicy":"IfNotPresent","registry":"ghcr.io","repository":"jkroepke/helm-charts/jmx-exporter","tag":"1.7.0"},"path":"/jmx_prometheus_javaagent.jar"},"config":"","enabled":false,"ociMount":true,"resources":{"limits":{"memory":"16Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}}` | Prometheus JMX exporter (https://github.com/prometheus/jmx_exporter) as Java agent in the Kafka JVM of every controller and broker, metrics on port 5556. The agent jar comes from an image volume, see `ociMount`. Kafka opens no remote JMX port. Needs the JVM image, `apache/kafka-native` can't load Java agents. With the exporter, the broker `startupProbe` waits until the broker caught up with its replicas, see `broker.startupProbe`. |
| jmxExporter.agent | object | `{"image":{"pullPolicy":"IfNotPresent","registry":"ghcr.io","repository":"jkroepke/helm-charts/jmx-exporter","tag":"1.7.0"},"path":"/jmx_prometheus_javaagent.jar"}` | Java agent jar. Nothing is downloaded at runtime. |
| jmxExporter.agent.image | object | `{"pullPolicy":"IfNotPresent","registry":"ghcr.io","repository":"jkroepke/helm-charts/jmx-exporter","tag":"1.7.0"}` | OCI image that contains the official `jmx_prometheus_javaagent` jar |
| jmxExporter.agent.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| jmxExporter.agent.image.registry | string | `"ghcr.io"` | The image registry |
| jmxExporter.agent.image.repository | string | `"jkroepke/helm-charts/jmx-exporter"` | The image repository |
| jmxExporter.agent.image.tag | string | `"1.7.0"` | Image tag or digest (`sha256:...`) |
| jmxExporter.agent.path | string | `"/jmx_prometheus_javaagent.jar"` | Path of the jar inside the image |
| jmxExporter.config | string | `""` | JMX exporter configuration. Defaults to rules for KRaft controllers and brokers in `files/jmx-exporter.yaml`, based on the Strimzi example metrics. The agent adds the JVM metrics itself. |
| jmxExporter.enabled | bool | `false` | Enable the JMX exporter |
| jmxExporter.ociMount | bool | `true` | Mount the agent image read-only as image volume (Kubernetes 1.35+, `ImageVolume` feature and a runtime that supports it). With `false` an init container copies the jar from the image into an emptyDir; that needs `cp` in the image, which the default image has. |
| jmxExporter.resources | object | `{"limits":{"memory":"16Mi"},"requests":{"cpu":"10m","memory":"16Mi"}}` | Resource requests and limits of the init container that copies the agent with `ociMount: false` |
| logging | object | `{"level":"INFO","loggers":{}}` | Kafka application logging (log4j2). Everything goes to stdout; the image default would write the controller, state change, log cleaner, request and authorizer logs only to files that are never rotated away. |
| logging.level | string | `"INFO"` | Root log level |
| logging.loggers | object | `{}` | Log levels per logger, e.g. `{org.apache.kafka.controller: DEBUG}` |
| nameOverride | string | `""` | Override the chart name |
| namespaceOverride | string | `""` | Override the namespace of the resources (defaults to the release namespace) |
| networkPolicy | object | `{"clientPeers":[],"enabled":false,"metricsPeers":[]}` | NetworkPolicies (ingress only) for controllers, brokers and the Kafka exporter. The controller port is only open to controllers and brokers, the inter-broker port only to brokers. The client port is open to `clientPeers` plus the Kafka exporter and the provisioning Job, the metrics ports to `metricsPeers`. |
| networkPolicy.clientPeers | list | `[]` | Peers (`from` entries of a NetworkPolicy) allowed to the client port 9092. Empty allows all. |
| networkPolicy.enabled | bool | `false` | Create the NetworkPolicies |
| networkPolicy.metricsPeers | list | `[]` | Peers allowed to the metrics ports of the JMX and Kafka exporters. Empty allows all. |
| podSecurityContext | object | `{"fsGroup":1000,"fsGroupChangePolicy":"OnRootMismatch","runAsGroup":1000,"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}}` | Pod security context for all pods. The Kafka images run as `appuser` (UID 1000). |
| prometheusRule | object | `{"annotations":{},"consumerGroupLagThreshold":1000,"disabledAlerts":[],"enabled":false,"extraRules":[],"labels":{},"volumeFreePercentWarning":15}` | PrometheusRule (Prometheus Operator) with alerts for the controller quorum, offline, under-replicated and under-min-ISR partitions (needs `jmxExporter.enabled`), missing brokers and consumer group lag (needs `exporter.enabled`) and full volumes (needs the kubelet volume metrics). |
| prometheusRule.annotations | object | `{}` | Annotations |
| prometheusRule.consumerGroupLagThreshold | int | `1000` | Lag of a consumer group per topic that fires `KafkaConsumerGroupLag` |
| prometheusRule.disabledAlerts | list | `[]` | Alerts to leave out, e.g. `[KafkaConsumerGroupLag]` |
| prometheusRule.enabled | bool | `false` | Create the PrometheusRule |
| prometheusRule.extraRules | list | `[]` | Extra rules added to the group |
| prometheusRule.labels | object | `{}` | Extra labels, e.g. to match the `ruleSelector` of Prometheus |
| prometheusRule.volumeFreePercentWarning | int | `15` | Free space of a broker volume in percent below which `KafkaVolumeFillingUp` fires |
| provisioning | object | `{"backoffLimit":6,"hostUsers":null,"image":{"pullPolicy":"IfNotPresent","registry":"docker.io","repository":"apache/kafka","tag":""},"nodeSelector":{},"podAnnotations":{},"resources":{"limits":{"memory":"384Mi"},"requests":{"cpu":"100m","memory":"384Mi"}},"tolerations":[],"waitTimeoutSeconds":600}` | Job that applies `topics` and `acls`. It is a plain Job named after a hash of its content, so Helm, Argo CD and Flux run it again when the content changes. It waits for the brokers and retries. To rerun a failed Job, delete it and upgrade (or sync) again. |
| provisioning.backoffLimit | int | `6` | Retries of the Job |
| provisioning.hostUsers | string | `nil` | Set to `false` to run the pods in a user namespace (Kubernetes 1.33+, needs runtime and filesystem support), see https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/. Unset uses the cluster default. |
| provisioning.image | object | `{"pullPolicy":"IfNotPresent","registry":"docker.io","repository":"apache/kafka","tag":""}` | Image with the Kafka command-line tools. Defaults to `apache/kafka` with the chart appVersion, also with `apache/kafka-native`. |
| provisioning.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| provisioning.image.registry | string | `"docker.io"` | The image registry |
| provisioning.image.repository | string | `"apache/kafka"` | The image repository |
| provisioning.image.tag | string | `""` | Image tag, defaults to the chart appVersion |
| provisioning.nodeSelector | object | `{}` | Node selector |
| provisioning.podAnnotations | object | `{}` | Extra pod annotations |
| provisioning.resources | object | `{"limits":{"memory":"384Mi"},"requests":{"cpu":"100m","memory":"384Mi"}}` | Resource requests and limits |
| provisioning.tolerations | list | `[]` | Tolerations |
| provisioning.waitTimeoutSeconds | int | `600` | Seconds the Job waits for the brokers before it fails |
| rackAwareness | object | `{"enabled":false,"replicaSelector":true,"topologyKey":"topology.kubernetes.io/zone"}` | Rack awareness: each broker gets its zone (or region) as `broker.rack`, so replicas of a partition are spread over zones. Uses the `PodTopologyLabels` admission of Kubernetes 1.35+ (beta, on by default), which copies the `topology.kubernetes.io/zone` and `region` labels of the node to the pod, read with the Downward API. |
| rackAwareness.enabled | bool | `false` | Enable rack awareness. Needs Kubernetes 1.35+ and nodes with the topology label. |
| rackAwareness.replicaSelector | bool | `true` | Let consumers that set `client.rack` fetch from a replica in their rack (`RackAwareReplicaSelector`) |
| rackAwareness.topologyKey | string | `"topology.kubernetes.io/zone"` | Node label used as rack |
| serviceAccount | object | `{"annotations":{},"create":true,"labels":{},"name":""}` | Service account shared by all pods |
| serviceAccount.annotations | object | `{}` | Annotations for the service account |
| serviceAccount.create | bool | `true` | Create the service account |
| serviceAccount.labels | object | `{}` | Labels for the service account |
| serviceAccount.name | string | `""` | Name of the service account. Defaults to the fullname when `create` is true, else `default`. |
| serviceMonitor | object | `{"annotations":{},"enabled":false,"interval":"","labels":{},"metricRelabelings":[],"relabelings":[],"scrapeTimeout":""}` | ServiceMonitors (Prometheus Operator) for the Kafka exporter and, if enabled, the JMX exporter of each role |
| serviceMonitor.annotations | object | `{}` | Annotations |
| serviceMonitor.enabled | bool | `false` | Create the ServiceMonitors |
| serviceMonitor.interval | string | `""` | Scrape interval, defaults to the Prometheus interval |
| serviceMonitor.labels | object | `{}` | Extra labels, e.g. to match the `serviceMonitorSelector` of Prometheus |
| serviceMonitor.metricRelabelings | list | `[]` | Metric relabelings |
| serviceMonitor.relabelings | list | `[]` | Relabelings |
| serviceMonitor.scrapeTimeout | string | `""` | Scrape timeout, defaults to the Prometheus timeout |
| statefulSetRecreateJob | object | `{"image":{"pullPolicy":"IfNotPresent","registry":"registry.k8s.io","repository":"kubectl","tag":""},"patchPVC":true}` | Settings of the `statefulSetRecreateJob` of the controllers and brokers |
| statefulSetRecreateJob.image | object | `{"pullPolicy":"IfNotPresent","registry":"registry.k8s.io","repository":"kubectl","tag":""}` | kubectl image |
| statefulSetRecreateJob.image.pullPolicy | string | `"IfNotPresent"` | Image pull policy |
| statefulSetRecreateJob.image.registry | string | `"registry.k8s.io"` | The image registry |
| statefulSetRecreateJob.image.repository | string | `"kubectl"` | The image repository |
| statefulSetRecreateJob.image.tag | string | `""` | Image tag, defaults to the Kubernetes version of the cluster |
| statefulSetRecreateJob.patchPVC | bool | `true` | Patch the PVC storage requests before the StatefulSet is recreated |
| tls | object | `{"ca":{"duration":"87600h","renewBefore":"720h"},"clientAuth":"required","duration":"2160h","enabled":false,"extraDnsNames":[],"issuerRef":{"group":"cert-manager.io","kind":"Issuer","name":""},"keystorePassword":"changeit","privateKey":{"algorithm":"ECDSA","size":384},"reloader":{"enabled":true,"interval":60,"resources":{"limits":{"memory":"320Mi"},"requests":{"cpu":"5m","memory":"64Mi"}}},"renewBefore":"360h"}` | TLS for all listeners (client, inter-broker and controller), issued by cert-manager v1.17+. Each role gets a certificate with a PKCS#12 keystore and truststore. Brokers reload a renewed certificate with `tls.reloader`. Controllers read it only at startup and need a rolling restart, e.g. with https://github.com/stakater/Reloader (`reloader.stakater.com/auto` in `controller.annotations`). With `clientAuth: required` clients authenticate with a certificate, and their principal is `User:<CN>` of that certificate. The brokers use `User:<fullname>-broker`, the controllers `User:<fullname>-controller` and the exporter `User:<fullname>-exporter`. |
| tls.ca | object | `{"duration":"87600h","renewBefore":"720h"}` | Root CA created when `issuerRef.name` is empty |
| tls.ca.duration | string | `"87600h"` | CA certificate duration |
| tls.ca.renewBefore | string | `"720h"` | Renew the CA certificate this long before it expires |
| tls.clientAuth | string | `"required"` | Client certificate authentication (`ssl.client.auth`) on all listeners |
| tls.duration | string | `"2160h"` | Certificate duration |
| tls.enabled | bool | `false` | Enable TLS on all listeners |
| tls.extraDnsNames | list | `[]` | Extra DNS names for the broker certificate, e.g. for an external listener |
| tls.issuerRef | object | `{"group":"cert-manager.io","kind":"Issuer","name":""}` | Issuer for all certificates. If `name` is empty, the chart creates a self-signed root CA and a CA Issuer `<fullname>-ca`, which can also issue client certificates for applications in the same namespace. |
| tls.issuerRef.group | string | `"cert-manager.io"` | Group of the issuer |
| tls.issuerRef.kind | string | `"Issuer"` | Kind of the issuer |
| tls.issuerRef.name | string | `""` | Name of an existing Issuer or ClusterIssuer |
| tls.keystorePassword | string | `"changeit"` | Password of the PKCS#12 keystores. Not a security boundary: the same Secret holds the private key in PEM form. |
| tls.privateKey | object | `{"algorithm":"ECDSA","size":384}` | Private key of the issued certificates |
| tls.privateKey.algorithm | string | `"ECDSA"` | Private key algorithm |
| tls.privateKey.size | int | `384` | Private key size; for ECDSA 256, 384 or 521 |
| tls.reloader | object | `{"enabled":true,"interval":60,"resources":{"limits":{"memory":"320Mi"},"requests":{"cpu":"5m","memory":"64Mi"}}}` | Sidecar in the broker pods that reloads a renewed certificate without a restart: when the mounted Secret changes, it sets the keystore and truststore location of the CLIENT and INTERNAL listeners and of the CONTROLLER client config again as dynamic config, which makes Kafka re-read the files. The connections to the controllers pick up the new certificate only with Kafka 4.5+ (KAFKA-20025). Controllers always need a restart after a renewal. Uses `provisioning.image` for the Kafka command-line tools. |
| tls.reloader.enabled | bool | `true` | Enable the sidecar in the broker pods |
| tls.reloader.interval | int | `60` | Seconds between checks of the mounted certificate |
| tls.reloader.resources | object | `{"limits":{"memory":"320Mi"},"requests":{"cpu":"5m","memory":"64Mi"}}` | Resource requests and limits. A reload starts a short-lived JVM. |
| tls.renewBefore | string | `"360h"` | Renew the certificate this long before it expires |
| topics | list | `[]` | Topics created by the provisioning Job. Existing topics are updated: more partitions and the given `config` are applied, fewer partitions or another replication factor only print a warning. Topics removed from this list are not deleted. `partitions` and `replicationFactor` default to the cluster defaults. |
| users | list | `[]` | Client certificates for applications, issued by the chart CA (needs `tls.enabled`). The principal is `User:<name>`, the Secret `<secretName>` (default `<fullname>-user-<name>`) holds `tls.crt`, `tls.key`, `ca.crt` and the PKCS#12 `keystore.p12`/`truststore.p12` with `tls.keystorePassword`. |
