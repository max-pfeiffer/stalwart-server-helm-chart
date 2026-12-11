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
Whether the chart manages a Secret.
*/}}
{{- define "stalwart.createSecret" -}}
{{- if or (and .Values.recoveryAdmin.enabled (not .Values.recoveryAdmin.existingSecret)) .Values.extraSecretEnv (include "stalwart.dbPasswordInChartSecret" .) -}}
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
{{- if and (include "stalwart.isLocalStore" .) (not (include "stalwart.persistenceEnabled" .)) }}
{{- fail (printf "persistence.enabled=false with the local '%s' DataStore would lose all mail on pod restart. Enable persistence or use an external database." $type) }}
{{- end }}
{{- if and (gt (int .Values.replicaCount) 1) (eq (toString .Values.persistence.enabled) "true") (not (include "stalwart.isLocalStore" .)) }}
{{- fail "persistence.enabled=true with replicaCount>1 gives every node its own volume; a filesystem blob store would not be shared. Use an S3/database blob store and persistence.enabled=auto." }}
{{- end }}
{{- if contains ":" .Values.recoveryAdmin.username }}
{{- fail "recoveryAdmin.username must not contain ':'" }}
{{- end }}
{{- if and .Values.podDisruptionBudget.enabled .Values.podDisruptionBudget.minAvailable .Values.podDisruptionBudget.maxUnavailable }}
{{- fail "podDisruptionBudget: set either minAvailable or maxUnavailable, not both" }}
{{- end }}
{{- end }}
