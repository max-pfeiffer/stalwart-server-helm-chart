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
Whether the chart manages a Secret.
*/}}
{{- define "stalwart.createSecret" -}}
{{- if or (and .Values.recoveryAdmin.enabled (not .Values.recoveryAdmin.existingSecret)) .Values.extraSecretEnv -}}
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
{{- $type := index .Values.config "@type" | default "" | lower }}
{{- if and (gt (int .Values.replicaCount) 1) (has $type (list "rocksdb" "sqlite")) }}
{{- fail (printf "replicaCount=%d requires a shared DataStore (PostgreSql, MySql, FoundationDb). '%s' is local to each pod and cannot be clustered." (int .Values.replicaCount) (index .Values.config "@type")) }}
{{- end }}
{{- if and (not .Values.persistence.enabled) (has $type (list "rocksdb" "sqlite")) }}
{{- fail "persistence.enabled=false with a local RocksDb/Sqlite DataStore would lose all mail on pod restart. Enable persistence or use an external DataStore." }}
{{- end }}
{{- if contains ":" .Values.recoveryAdmin.username }}
{{- fail "recoveryAdmin.username must not contain ':'" }}
{{- end }}
{{- if and .Values.podDisruptionBudget.enabled .Values.podDisruptionBudget.minAvailable .Values.podDisruptionBudget.maxUnavailable }}
{{- fail "podDisruptionBudget: set either minAvailable or maxUnavailable, not both" }}
{{- end }}
{{- end }}
