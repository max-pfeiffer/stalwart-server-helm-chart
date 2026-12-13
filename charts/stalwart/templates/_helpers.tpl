{{/*
Chart name.
*/}}
{{- define "stalwart.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fully qualified app name. Truncated to 63 chars (DNS label limit).
*/}}
{{- define "stalwart.fullname" -}}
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

{{- define "stalwart.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "stalwart.labels" -}}
helm.sh/chart: {{ include "stalwart.chart" . }}
{{ include "stalwart.selectorLabels" . }}
app.kubernetes.io/version: {{ include "stalwart.imageTag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: stalwart
{{- end }}

{{- define "stalwart.selectorLabels" -}}
app.kubernetes.io/name: {{ include "stalwart.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "stalwart.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "stalwart.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- define "stalwart.headlessServiceName" -}}
{{- printf "%s-headless" (include "stalwart.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "stalwart.httpServiceName" -}}
{{- printf "%s-http" (include "stalwart.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "stalwart.imageTag" -}}
{{- default .Chart.AppVersion .Values.image.tag }}
{{- end }}

{{- define "stalwart.image" -}}
{{- $repo := .Values.image.repository }}
{{- if .Values.image.registry }}
{{- $repo = printf "%s/%s" .Values.image.registry .Values.image.repository }}
{{- end }}
{{- if .Values.image.digest }}
{{- printf "%s@%s" $repo .Values.image.digest }}
{{- else }}
{{- printf "%s:%s" $repo (include "stalwart.imageTag" .) }}
{{- end }}
{{- end }}

{{/*
Ordered list of public port names (stable output order).
*/}}
{{- define "stalwart.publicPortNames" -}}
smtp submissions submission imap imaps pop3 pop3s sieve https
{{- end }}

{{/*
Settings of the external database (postgresql/mysql), or an empty dict.
*/}}
{{- define "stalwart.externalDb" -}}
{{- if has .Values.dataStore.type (list "postgresql" "mysql") -}}
{{- toJson (index .Values.dataStore .Values.dataStore.type) -}}
{{- else -}}
{}
{{- end -}}
{{- end }}

{{/*
Whether the chart stores the database password in its own Secret.
*/}}
{{- define "stalwart.dbPasswordInChartSecret" -}}
{{- $db := include "stalwart.externalDb" . | fromJson -}}
{{- if and $db $db.password (not $db.existingSecret) -}}
true
{{- end -}}
{{- end }}

{{/*
Whether the STALWART_DB_PASSWORD variable is set at all.
*/}}
{{- define "stalwart.dbPasswordEnabled" -}}
{{- $db := include "stalwart.externalDb" . | fromJson -}}
{{- if and $db (or $db.password $db.existingSecret) -}}
true
{{- end -}}
{{- end }}

{{- define "stalwart.dbTlsMountPath" -}}
/etc/stalwart-db-tls
{{- end }}

{{/*
The DataStore object rendered into config.json (as JSON).
*/}}
{{- define "stalwart.dataStoreConfig" -}}
{{- $ds := .Values.dataStore -}}
{{- $cfg := dict -}}
{{- if eq $ds.type "rocksdb" -}}
{{- $cfg = dict "@type" "RocksDb" "path" $ds.rocksdb.path -}}
{{- $cfg = mergeOverwrite $cfg (deepCopy ($ds.rocksdb.extraConfig | default dict)) -}}
{{- else if has $ds.type (list "postgresql" "mysql") -}}
{{- $db := index $ds $ds.type -}}
{{- $cfg = dict "@type" (eq $ds.type "postgresql" | ternary "PostgreSql" "MySql") "host" $db.host "port" (int $db.port) "database" $db.database "authUsername" $db.username -}}
{{- if include "stalwart.dbPasswordEnabled" . -}}
{{- $_ := set $cfg "authSecret" (dict "@type" "EnvironmentVariable" "variableName" "STALWART_DB_PASSWORD") -}}
{{- end -}}
{{- if and (eq $ds.type "postgresql") $db.options -}}
{{- $_ := set $cfg "options" $db.options -}}
{{- end -}}
{{- if $db.poolMaxConnections -}}
{{- $_ := set $cfg "poolMaxConnections" (int $db.poolMaxConnections) -}}
{{- end -}}
{{- if $db.tls.enabled -}}
{{- $_ := set $cfg "useTls" true -}}
{{- $_ := set $cfg "allowInvalidCerts" (default false $db.tls.allowInvalidCerts) -}}
{{- $verifyHostname := ternary true $db.tls.verifyHostname (kindIs "invalid" $db.tls.verifyHostname) -}}
{{- if or $db.tls.caSecret.name $db.tls.clientCertSecret.name (not $verifyHostname) -}}
{{- $tls := dict "@type" "Custom" -}}
{{- if eq $ds.type "postgresql" -}}
{{- $_ := set $tls "verifyHostname" $verifyHostname -}}
{{- end -}}
{{- $base := include "stalwart.dbTlsMountPath" . -}}
{{- if $db.tls.caSecret.name -}}
{{- $_ := set $tls "caCertificates" (dict "@type" "File" "filePath" (printf "%s/ca/%s" $base $db.tls.caSecret.key)) -}}
{{- end -}}
{{- if $db.tls.clientCertSecret.name -}}
{{- $_ := set $tls "certificate" (dict "@type" "File" "filePath" (printf "%s/client/tls.crt" $base)) -}}
{{- $_ := set $tls "privateKey" (dict "@type" "File" "filePath" (printf "%s/client/tls.key" $base)) -}}
{{- end -}}
{{- $_ := set $cfg "tlsSettings" $tls -}}
{{- end -}}
{{- end -}}
{{- $cfg = mergeOverwrite $cfg (deepCopy ($db.extraConfig | default dict)) -}}
{{- else if eq $ds.type "custom" -}}
{{- $cfg = deepCopy $ds.custom -}}
{{- end -}}
{{- toJson $cfg -}}
{{- end }}

{{/*
Whether the DataStore lives on the pod's filesystem.
*/}}
{{- define "stalwart.isLocalStore" -}}
{{- $type := index (include "stalwart.dataStoreConfig" . | fromJson) "@type" | default "" | lower -}}
{{- if has $type (list "rocksdb" "sqlite") -}}
true
{{- end -}}
{{- end }}

{{/*
Whether a PVC is created (persistence.enabled: true | false | auto).
*/}}
{{- define "stalwart.persistenceEnabled" -}}
{{- $p := .Values.persistence.enabled -}}
{{- if or (eq (toString $p) "true") (and (eq (toString $p) "auto") (include "stalwart.isLocalStore" .)) -}}
true
{{- end -}}
{{- end }}

{{/*
Prometheus metrics: whether a password is configured, and whether the chart
stores it.
*/}}
{{- define "stalwart.metricsAuthEnabled" -}}
{{- $m := .Values.features.prometheusMetrics -}}
{{- if and (eq (toString $m.enabled) "true") $m.username (or $m.password $m.existingSecret) -}}
true
{{- end -}}
{{- end }}

{{- define "stalwart.metricsPasswordInChartSecret" -}}
{{- if and (include "stalwart.metricsAuthEnabled" .) .Values.features.prometheusMetrics.password (not .Values.features.prometheusMetrics.existingSecret) -}}
true
{{- end -}}
{{- end }}

{{/*
NetworkListener definitions per chart port name.
*/}}
{{- define "stalwart.listenerDefs" -}}
{{- toJson (dict
  "smtp"        (dict "protocol" "smtp"        "implicitTls" false)
  "submissions" (dict "protocol" "smtp"        "implicitTls" true)
  "submission"  (dict "protocol" "smtp"        "implicitTls" false)
  "imap"        (dict "protocol" "imap"        "implicitTls" false)
  "imaps"       (dict "protocol" "imap"        "implicitTls" true)
  "pop3"        (dict "protocol" "pop3"        "implicitTls" false)
  "pop3s"       (dict "protocol" "pop3"        "implicitTls" true)
  "sieve"       (dict "protocol" "manageSieve" "implicitTls" false)
  "https"       (dict "protocol" "http"        "implicitTls" true)
) -}}
{{- end }}

{{/*
Mount path of a certificate from `certificates` (called with the list entry).
*/}}
{{- define "stalwart.certificateMountPath" -}}
/etc/stalwart/certs/{{ .name }}
{{- end }}

{{/*
Declarative plan (NDJSON) applied by the config Job. One operation per line.
Empty when nothing is managed.
*/}}
{{- define "stalwart.configPlan" -}}
{{- $f := .Values.features -}}
{{- $ops := list -}}
{{- /* Default domain first, so SystemSettings can reference it as #default-domain.
       upsert with only the name creates it if missing and leaves an existing
       domain's settings untouched. */ -}}
{{- with $f.defaultDomain -}}
{{- $ops = append $ops (dict "@type" "upsert" "object" "Domain" "matchOn" (list "name") "value" (dict "default-domain" (dict "name" .))) -}}
{{- end -}}
{{- /* Singleton toggles */ -}}
{{- if kindIs "bool" $f.spamFilter -}}
{{- $ops = append $ops (dict "@type" "update" "object" "SpamSettings" "value" (dict "enable" $f.spamFilter)) -}}
{{- end -}}
{{- if kindIs "bool" $f.exchange -}}
{{- $ops = append $ops (dict "@type" "update" "object" "Exchange" "value" (dict "enable" $f.exchange)) -}}
{{- end -}}
{{- if kindIs "bool" $f.imapPlainTextAuth -}}
{{- $ops = append $ops (dict "@type" "update" "object" "Imap" "value" (dict "allowPlainTextAuth" $f.imapPlainTextAuth)) -}}
{{- end -}}
{{- $http := dict -}}
{{- if kindIs "bool" $f.hsts -}}
{{- $_ := set $http "enableHsts" $f.hsts -}}
{{- end -}}
{{- with $f.http.clientIpSource -}}
{{- $_ := set $http "clientIpSource" . -}}
{{- end -}}
{{- if $f.http.forwardedHops -}}
{{- $_ := set $http "forwardedHops" (int $f.http.forwardedHops) -}}
{{- end -}}
{{- if $http -}}
{{- $ops = append $ops (dict "@type" "update" "object" "Http" "value" $http) -}}
{{- end -}}
{{- /* Prometheus metrics */ -}}
{{- $m := $f.prometheusMetrics -}}
{{- if kindIs "bool" $m.enabled -}}
{{- $prom := dict "@type" "Disabled" -}}
{{- if $m.enabled -}}
{{- $prom = dict "@type" "Enabled" -}}
{{- if include "stalwart.metricsAuthEnabled" . -}}
{{- $_ := set $prom "authUsername" $m.username -}}
{{- $_ := set $prom "authSecret" (dict "@type" "EnvironmentVariable" "variableName" "STALWART_METRICS_PASSWORD") -}}
{{- end -}}
{{- end -}}
{{- $ops = append $ops (dict "@type" "update" "object" "Metrics" "value" (dict "prometheus" $prom)) -}}
{{- end -}}
{{- /* Certificates from mounted Secrets. Matched on the file reference of
       the certificate, which is stable, so every run updates the same
       object. Stalwart reads the files when it loads the certificates. */ -}}
{{- $defaultCert := "" -}}
{{- range .Values.certificates -}}
{{- $path := include "stalwart.certificateMountPath" . -}}
{{- $cert := dict "certificate" (dict "@type" "File" "filePath" (printf "%s/tls.crt" $path)) "privateKey" (dict "@type" "File" "filePath" (printf "%s/tls.key" $path)) -}}
{{- $ops = append $ops (dict "@type" "upsert" "object" "Certificate" "matchOn" (list "certificate") "value" (dict (printf "certificate-%s" .name) $cert)) -}}
{{- if .default -}}
{{- $defaultCert = printf "#certificate-%s" .name -}}
{{- end -}}
{{- end -}}
{{- /* SystemSettings is validated as a whole: defaultHostname and
       defaultDomainId are required, so they go into the same update. */ -}}
{{- $sys := dict -}}
{{- with $defaultCert -}}
{{- $_ := set $sys "defaultCertificateId" . -}}
{{- end -}}
{{- with $f.hostname -}}
{{- $_ := set $sys "defaultHostname" . -}}
{{- end -}}
{{- if $f.defaultDomain -}}
{{- $_ := set $sys "defaultDomainId" "#default-domain" -}}
{{- end -}}
{{- /* PROXY protocol trusted networks (a Set is encoded as {"member": true}) */ -}}
{{- if $f.proxyTrustedNetworks -}}
{{- $nets := dict -}}
{{- range $f.proxyTrustedNetworks -}}
{{- $_ := set $nets . true -}}
{{- end -}}
{{- $_ := set $sys "proxyTrustedNetworks" $nets -}}
{{- end -}}
{{- if $sys -}}
{{- $ops = append $ops (dict "@type" "update" "object" "SystemSettings" "value" $sys) -}}
{{- end -}}
{{- /* Listeners: reconcile = enabled ports exist, everything else is deleted */ -}}
{{- if $f.manageListeners -}}
{{- $defs := include "stalwart.listenerDefs" . | fromJson -}}
{{- $listeners := dict -}}
{{- range $name := splitList " " (include "stalwart.publicPortNames" .) -}}
{{- $p := index $.Values.ports $name -}}
{{- if $p.enabled -}}
{{- $d := index $defs $name -}}
{{- $_ := set $listeners $name (dict "name" $name "protocol" $d.protocol "bind" (dict (printf "[::]:%d" (int $p.containerPort)) true) "useTls" true "implicitTls" $d.implicitTls) -}}
{{- end -}}
{{- end -}}
{{- /* The plain HTTP listener backs probes, metrics and the Ingress: always keep it. */ -}}
{{- $_ := set $listeners "http" (dict "name" "http" "protocol" "http" "bind" (dict (printf "[::]:%d" (int .Values.ports.http.containerPort)) true) "useTls" false "implicitTls" false) -}}
{{- $ops = append $ops (dict "@type" "reconcile" "object" "NetworkListener" "matchOn" (list "name") "value" $listeners) -}}
{{- end -}}
{{- range .Values.configPlan.extraOperations -}}
{{- $ops = append $ops . -}}
{{- end -}}
{{- range $ops }}
{{ toJson . }}
{{- end -}}
{{- end }}

{{/*
Whether the config Job runs: a rendered plan or at least one extra plan Secret.
*/}}
{{- define "stalwart.configJobEnabled" -}}
{{- if and .Values.configPlan.enabled (or (trim (include "stalwart.configPlan" .)) .Values.configPlan.extraPlanSecrets) -}}
true
{{- end -}}
{{- end }}

{{/*
Mount path of the extra plan Secret with the given index.
*/}}
{{- define "stalwart.extraPlanPath" -}}
{{- printf "/plan-extra/%d" (int .) -}}
{{- end }}

{{/*
Whether more than one replica can run (static replicas or autoscaling).
*/}}
{{- define "stalwart.multiReplica" -}}
{{- if or (gt (int .Values.replicaCount) 1) .Values.autoscaling.enabled -}}
true
{{- end -}}
{{- end }}

{{/*
Whether the chart manages a Secret.
*/}}
{{- define "stalwart.createSecret" -}}
{{- if or (and .Values.recoveryAdmin.enabled (not .Values.recoveryAdmin.existingSecret)) .Values.extraSecretEnv (include "stalwart.dbPasswordInChartSecret" .) (include "stalwart.metricsAuthEnabled" .) -}}
true
{{- end -}}
{{- end }}

{{/*
Recovery admin credential (username:password). Reuses the previously generated
value on upgrade so the password does not rotate on every `helm upgrade`.
*/}}
{{- define "stalwart.recoveryAdminValue" -}}
{{- if .Values.recoveryAdmin.password }}
{{- printf "%s:%s" .Values.recoveryAdmin.username .Values.recoveryAdmin.password }}
{{- else }}
{{- $existing := lookup "v1" "Secret" .Release.Namespace (include "stalwart.fullname" .) }}
{{- $prev := "" }}
{{- if and $existing $existing.data }}
{{- $prev = index $existing.data "STALWART_RECOVERY_ADMIN" | default "" | b64dec }}
{{- end }}
{{- if and $prev (hasPrefix (printf "%s:" .Values.recoveryAdmin.username) $prev) }}
{{- $prev }}
{{- else }}
{{- printf "%s:%s" .Values.recoveryAdmin.username (randAlphaNum 32) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Gateway API: mail ports routed per route kind, as JSON {"tcp": [...], "tls": [...]}.
Only ports enabled in .Values.ports are included.
*/}}
{{- define "stalwart.gatewayRoutedPorts" -}}
{{- $g := .Values.gatewayApi }}
{{- $out := dict "tcp" (list) "tls" (list) }}
{{- if $g.enabled }}
{{- range $kind := list "tcp" "tls" }}
{{- $route := index $g (printf "%sRoute" $kind) }}
{{- if $route.enabled }}
{{- range $name := $route.ports }}
{{- $p := index $.Values.ports $name }}
{{- if and $p $p.enabled }}
{{- $_ := set $out $kind (append (index $out $kind) $name) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- toJson $out }}
{{- end }}

{{/*
Gateway listener name for a mail port. Args: ctx, port.
*/}}
{{- define "stalwart.gatewayListenerName" -}}
{{- index .ctx.Values.gatewayApi.listenerNames .port | default .port }}
{{- end }}

{{/*
parentRefs of a route. Args: ctx, refs (route override), section (listener
name, or "" to leave the parentRefs untouched).
*/}}
{{- define "stalwart.gatewayParentRefs" -}}
{{- $g := .ctx.Values.gatewayApi }}
{{- $out := list }}
{{- if $g.gateway.create }}
{{- $ref := dict "name" (include "stalwart.fullname" .ctx) }}
{{- if .section }}{{- $_ := set $ref "sectionName" .section }}{{- end }}
{{- $out = append $out $ref }}
{{- else }}
{{- range (.refs | default $g.parentRefs) }}
{{- $ref := deepCopy . }}
{{- if and $.section (not (hasKey $ref "sectionName")) (not (hasKey $ref "port")) }}
{{- $_ := set $ref "sectionName" $.section }}
{{- end }}
{{- $out = append $out $ref }}
{{- end }}
{{- end }}
{{- toYaml $out }}
{{- end }}

{{/*
API version of an experimental route kind. Args: ctx, kind, override.
Picks the newest version the cluster serves, else v1alpha2.
*/}}
{{- define "stalwart.gatewayRouteApiVersion" -}}
{{- if .override }}
{{- .override }}
{{- else }}
{{- $v := "gateway.networking.k8s.io/v1alpha2" }}
{{- range (list "v1alpha3" "v1") }}
{{- $gv := printf "gateway.networking.k8s.io/%s" . }}
{{- if $.ctx.Capabilities.APIVersions.Has (printf "%s/%s" $gv $.kind) }}
{{- $v = $gv }}
{{- end }}
{{- end }}
{{- $v }}
{{- end }}
{{- end }}

{{/*
Validate values that would otherwise produce a broken deployment.
*/}}
{{- define "stalwart.validate" -}}
{{- $ds := .Values.dataStore }}
{{- if not (has $ds.type (list "rocksdb" "postgresql" "mysql" "custom")) }}
{{- fail (printf "dataStore.type must be one of rocksdb, postgresql, mysql, custom (got %q)" $ds.type) }}
{{- end }}
{{- if and (eq $ds.type "custom") (not (index $ds.custom "@type")) }}
{{- fail "dataStore.type=custom requires dataStore.custom with an \"@type\" field" }}
{{- end }}
{{- $db := include "stalwart.externalDb" . | fromJson }}
{{- if $db }}
{{- if not $db.host }}
{{- fail (printf "dataStore.%s.host is required" $ds.type) }}
{{- end }}
{{- if and $db.password $db.existingSecret }}
{{- fail (printf "dataStore.%s: set either password or existingSecret, not both" $ds.type) }}
{{- end }}
{{- if and (eq $ds.type "mysql") $db.tls.enabled (hasKey $db.tls "verifyHostname") (not $db.tls.verifyHostname) }}
{{- fail "dataStore.mysql.tls.verifyHostname=false is not supported by Stalwart's MySQL driver" }}
{{- end }}
{{- end }}
{{- $type := index (include "stalwart.dataStoreConfig" . | fromJson) "@type" | default "" }}
{{- if and (gt (int .Values.replicaCount) 1) (include "stalwart.isLocalStore" .) }}
{{- fail (printf "replicaCount=%d requires a shared DataStore (PostgreSQL, MySQL, FoundationDB). '%s' is local to each pod and cannot be clustered." (int .Values.replicaCount) $type) }}
{{- end }}
{{- if and .Values.autoscaling.enabled (include "stalwart.isLocalStore" .) }}
{{- fail (printf "autoscaling requires a shared DataStore (PostgreSQL, MySQL, FoundationDB); '%s' is local to each pod." $type) }}
{{- end }}
{{- if and .Values.autoscaling.enabled (gt (int .Values.autoscaling.minReplicas) (int .Values.autoscaling.maxReplicas)) }}
{{- fail "autoscaling.minReplicas must not be greater than autoscaling.maxReplicas" }}
{{- end }}
{{- if and .Values.autoscaling.enabled .Values.stalwart.pushShard }}
{{- fail "autoscaling must not be used with stalwart.pushShard: each push shard must be served by exactly one node, otherwise notifications are sent more than once." }}
{{- end }}
{{- if ge (int .Values.preStopSleepSeconds) (int .Values.terminationGracePeriodSeconds) }}
{{- fail "preStopSleepSeconds must be lower than terminationGracePeriodSeconds, or Stalwart is killed without a graceful shutdown" }}
{{- end }}
{{- if and (include "stalwart.isLocalStore" .) (not (include "stalwart.persistenceEnabled" .)) }}
{{- fail (printf "persistence.enabled=false with the local '%s' DataStore would lose all mail on pod restart. Enable persistence or use an external database." $type) }}
{{- end }}
{{- if and (include "stalwart.multiReplica" .) (eq (toString .Values.persistence.enabled) "true") (not (include "stalwart.isLocalStore" .)) }}
{{- fail "persistence.enabled=true with replicaCount>1 gives every node its own volume; a filesystem blob store would not be shared. Use an S3/database blob store and persistence.enabled=auto." }}
{{- end }}
{{- if and (include "stalwart.configJobEnabled" .) (not .Values.configPlan.auth.existingSecret) (or (not .Values.recoveryAdmin.enabled) .Values.recoveryAdmin.existingSecret) }}
{{- fail "configPlan: the feature Job needs credentials. Set configPlan.auth.existingSecret (STALWART_TOKEN, or STALWART_USER and STALWART_PASSWORD), or use the chart-managed recovery admin (recoveryAdmin.enabled=true without existingSecret)." }}
{{- end }}
{{- with .Values.features.http.clientIpSource }}
{{- if not (has . (list "peer" "xForwardedFor" "forwarded")) }}
{{- fail (printf "features.http.clientIpSource must be peer, xForwardedFor or forwarded (got %q)" .) }}
{{- end }}
{{- end }}
{{- $names := list -}}
{{- $defaults := 0 -}}
{{- range .Values.certificates }}
{{- if has .name $names }}
{{- fail (printf "certificates: name %q is used more than once" .name) }}
{{- end }}
{{- $names = append $names .name -}}
{{- if .default }}{{ $defaults = add1 $defaults }}{{ end -}}
{{- end }}
{{- if gt $defaults 1 }}
{{- fail "certificates: only one certificate can be the default" }}
{{- end }}
{{- if and (gt $defaults 0) (not .Values.features.hostname) }}
{{- fail "certificates: a default certificate needs features.hostname and features.defaultDomain, Stalwart validates SystemSettings as a whole" }}
{{- end }}
{{- if or (and .Values.features.hostname (not .Values.features.defaultDomain)) (and .Values.features.defaultDomain (not .Values.features.hostname)) }}
{{- fail "features.hostname and features.defaultDomain must be set together: Stalwart requires both in SystemSettings." }}
{{- end }}
{{- if and .Values.features.prometheusMetrics.password .Values.features.prometheusMetrics.existingSecret }}
{{- fail "features.prometheusMetrics: set either password or existingSecret, not both" }}
{{- end }}
{{- if contains ":" .Values.recoveryAdmin.username }}
{{- fail "recoveryAdmin.username must not contain ':'" }}
{{- end }}
{{- if and .Values.podDisruptionBudget.enabled .Values.podDisruptionBudget.minAvailable .Values.podDisruptionBudget.maxUnavailable }}
{{- fail "podDisruptionBudget: set either minAvailable or maxUnavailable, not both" }}
{{- end }}
{{- include "stalwart.validateExtraEnv" . }}
{{- include "stalwart.validateGatewayApi" . }}
{{- end }}

{{/*
extraEnv / extraSecretEnv must not redefine what the chart manages: a second
definition of the same variable or Secret key has an undefined winner.
*/}}
{{- define "stalwart.validateExtraEnv" -}}
{{- $chartSecretKeys := list "STALWART_RECOVERY_ADMIN" "STALWART_USER" "STALWART_PASSWORD" "STALWART_DB_PASSWORD" "METRICS_USERNAME" "STALWART_METRICS_PASSWORD" }}
{{- $chartEnv := concat $chartSecretKeys (list "CONFIG_PATH" "STALWART_HOSTNAME" "STALWART_PUBLIC_URL" "STALWART_ROLE" "STALWART_PUSH_SHARD" "STALWART_UPDATE_ROLE_PERMISSIONS" "TOKIO_WORKER_THREADS" "STALWART_RECOVERY_MODE" "STALWART_RECOVERY_MODE_PORT" "STALWART_RECOVERY_MODE_LOG_LEVEL") }}
{{- range $key, $_ := .Values.extraSecretEnv }}
{{- if has $key $chartSecretKeys }}
{{- fail (printf "extraSecretEnv.%s is managed by the chart. Use the dedicated value instead (dataStore.<type>.password/existingSecret, recoveryAdmin.*, features.prometheusMetrics.*)." $key) }}
{{- end }}
{{- if has $key $chartEnv }}
{{- fail (printf "extraSecretEnv.%s is set by the chart from its own values (stalwart.*, recoveryMode.*); set it there instead." $key) }}
{{- end }}
{{- end }}
{{- range .Values.extraEnv }}
{{- if has .name $chartEnv }}
{{- fail (printf "extraEnv: %s is managed by the chart. Use the dedicated value instead (stalwart.*, recoveryMode.*, dataStore.<type>.password/existingSecret, recoveryAdmin.*, features.prometheusMetrics.*)." .name) }}
{{- end }}
{{- if hasKey $.Values.extraSecretEnv .name }}
{{- fail (printf "extraEnv: %s is also set in extraSecretEnv; define it once." .name) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Shared container settings for the config Job (stalwart-cli).
*/}}
{{- define "stalwart.configJobContainerCommon" -}}
image: {{ printf "%s:%s" .Values.configPlan.image.repository .Values.configPlan.image.tag }}
imagePullPolicy: {{ .Values.configPlan.image.pullPolicy }}
env:
  - name: STALWART_URL
    value: {{ printf "http://%s:%d" (include "stalwart.httpServiceName" .) (int .Values.httpService.port) | quote }}
  - name: NO_COLOR
    value: "1"
  {{- if not .Values.configPlan.auth.existingSecret }}
  - name: STALWART_USER
    valueFrom:
      secretKeyRef:
        name: {{ include "stalwart.fullname" . }}
        key: STALWART_USER
  - name: STALWART_PASSWORD
    valueFrom:
      secretKeyRef:
        name: {{ include "stalwart.fullname" . }}
        key: STALWART_PASSWORD
  {{- end }}
{{- with .Values.configPlan.auth.existingSecret }}
envFrom:
  - secretRef:
      name: {{ . }}
{{- end }}
securityContext:
  runAsNonRoot: true
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop:
      - ALL
{{- with .Values.configPlan.resources }}
resources:
  {{- toYaml . | nindent 2 }}
{{- end }}
volumeMounts:
  - name: plan
    mountPath: /plan
    readOnly: true
  - name: cli-home
    mountPath: /home/nonroot/.cache
    subPath: cache
  - name: cli-home
    mountPath: /home/nonroot/.local/share
    subPath: share
  - name: tmp
    mountPath: /tmp
  {{- range $index, $_ := .Values.configPlan.extraPlanSecrets }}
  - name: extra-plan-{{ $index }}
    mountPath: {{ include "stalwart.extraPlanPath" $index }}
    readOnly: true
  {{- end }}
{{- end }}

{{/*
Gateway API validation.
*/}}
{{- define "stalwart.validateGatewayApi" -}}
{{- $g := .Values.gatewayApi }}
{{- if $g.enabled }}
{{- $public := splitList " " (include "stalwart.publicPortNames" .) }}
{{- $implicitTls := list "submissions" "imaps" "pop3s" "https" }}
{{- range $name := concat $g.tcpRoute.ports $g.tlsRoute.ports }}
{{- if not (has $name $public) }}
{{- fail (printf "gatewayApi: unknown mail port %q (valid: %s)" $name (join ", " $public)) }}
{{- end }}
{{- end }}
{{- if and $g.tcpRoute.enabled $g.tlsRoute.enabled }}
{{- range $name := $g.tlsRoute.ports }}
{{- if has $name $g.tcpRoute.ports }}
{{- fail (printf "gatewayApi: port %q is in both tcpRoute.ports and tlsRoute.ports; route it one way only" $name) }}
{{- end }}
{{- end }}
{{- end }}
{{- if $g.tlsRoute.enabled }}
{{- range $name := $g.tlsRoute.ports }}
{{- if not (has $name $implicitTls) }}
{{- fail (printf "gatewayApi.tlsRoute: %q is not an implicit-TLS port, so it has no SNI to route by. Use tcpRoute for it (TLS ports: %s)" $name (join ", " $implicitTls)) }}
{{- end }}
{{- end }}
{{- if not $g.tlsRoute.hostnames }}
{{- fail "gatewayApi.tlsRoute.hostnames is required: TLSRoutes are matched by SNI" }}
{{- end }}
{{- end }}
{{- $routed := include "stalwart.gatewayRoutedPorts" . | fromJson }}
{{- if and (or $routed.tcp $routed.tls) (not .Values.service.enabled) }}
{{- fail "gatewayApi: TCP/TLS routes send traffic to the public Service; set service.enabled=true (type ClusterIP is enough behind a Gateway)" }}
{{- end }}
{{- if $g.gateway.create }}
{{- if not $g.gateway.gatewayClassName }}
{{- fail "gatewayApi.gateway.gatewayClassName is required when gatewayApi.gateway.create=true" }}
{{- end }}
{{- if $g.httpRoute.enabled }}
{{- if not $g.gateway.web.certificateRefs }}
{{- fail "gatewayApi.gateway.web.certificateRefs is required for the HTTPS listener of the HTTPRoute" }}
{{- end }}
{{- range $name := concat $routed.tcp $routed.tls }}
{{- if eq (int (index $.Values.ports $name).servicePort) (int $g.gateway.web.port) }}
{{- fail (printf "gatewayApi: mail port %q and the web listener both use port %d on the Gateway" $name (int $g.gateway.web.port)) }}
{{- end }}
{{- end }}
{{- end }}
{{- else }}
{{- if and $g.httpRoute.enabled (not ($g.httpRoute.parentRefs | default $g.parentRefs)) }}
{{- fail "gatewayApi.httpRoute needs a Gateway: set gatewayApi.parentRefs (or httpRoute.parentRefs), or gatewayApi.gateway.create=true" }}
{{- end }}
{{- if and $routed.tcp (not ($g.tcpRoute.parentRefs | default $g.parentRefs)) }}
{{- fail "gatewayApi.tcpRoute needs a Gateway: set gatewayApi.parentRefs (or tcpRoute.parentRefs), or gatewayApi.gateway.create=true" }}
{{- end }}
{{- if and $routed.tls (not ($g.tlsRoute.parentRefs | default $g.parentRefs)) }}
{{- fail "gatewayApi.tlsRoute needs a Gateway: set gatewayApi.parentRefs (or tlsRoute.parentRefs), or gatewayApi.gateway.create=true" }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
