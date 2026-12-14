{{/*
Expand the name of the chart.
*/}}
{{- define "ravenhold.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "ravenhold.fullname" -}}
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
Chart name and version as used by the chart label.
*/}}
{{- define "ravenhold.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels. Call with (dict "ctx" . "component" "api").
*/}}
{{- define "ravenhold.labels" -}}
app.kubernetes.io/name: {{ include "ravenhold.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/version: {{ .ctx.Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .ctx.Release.Service }}
helm.sh/chart: {{ include "ravenhold.chart" .ctx }}
{{- end }}

{{/*
Selector labels. Call with (dict "ctx" . "component" "api").
*/}}
{{- define "ravenhold.selectorLabels" -}}
app.kubernetes.io/name: {{ include "ravenhold.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
Image reference; an empty tag falls back to the Chart appVersion. Call with (dict "image" .Values.api.image "ctx" .).
*/}}
{{- define "ravenhold.image" -}}
{{- $repo := .image.repository | default (printf "%s/%s" .ctx.Values.registry .component) }}
{{- printf "%s:%s" $repo (default .ctx.Chart.AppVersion .image.tag) }}
{{- end }}

{{/*
The migration Job's image: its own repository/tag when set, otherwise exactly the api image.
*/}}
{{- define "ravenhold.migrationsImage" -}}
{{- $img := dict "repository" (.Values.migrations.image.repository | default .Values.api.image.repository) "tag" (.Values.migrations.image.tag | default .Values.api.image.tag) }}
{{- include "ravenhold.image" (dict "image" $img "ctx" . "component" "api") }}
{{- end }}

{{/*
Database credentials as env vars, for the $(DB_USER)/$(DB_PASSWORD) references below. Empty without database.existingSecret.
*/}}
{{- define "ravenhold.dbCreds" -}}
{{- with .Values.database.existingSecret }}
- name: DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ . }}
      key: {{ $.Values.database.usernameKey }}
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ . }}
      key: {{ $.Values.database.passwordKey }}
{{- end }}
{{- end }}

{{/*
The KEYRING__* environment (how data keys are wrapped), the only template that builds it. Call with
(dict "ctx" . "component" "api"); the component picks the OpenBao role "<keyring.vault.auth.role>-<component>". The KEYRING__VAULT__* entries are emitted only for the vault-transit provider.
*/}}
{{- define "ravenhold.keyringEnv" -}}
{{- $k := .ctx.Values.keyring }}
{{- if not (has $k.provider (list "local" "vault-transit")) }}
{{- fail (printf "keyring.provider must be local or vault-transit, got %q" (toString $k.provider)) }}
{{- end -}}
- name: KEYRING__PROVIDER
  value: {{ $k.provider | quote }}
- name: KEYRING__KEYPREFIX
  value: {{ $k.keyPrefix | quote }}
{{- if and (eq .component "api") $k.cache $k.cache.ttlSeconds }}
- name: KEYRING__CACHE__TTLSECONDS
  value: {{ $k.cache.ttlSeconds | quote }}
{{- end }}
{{- if eq $k.provider "vault-transit" }}
{{- $v := $k.vault }}
- name: KEYRING__VAULT__ADDRESS
  value: {{ required "keyring.vault.address is required when keyring.provider is vault-transit" $v.address | quote }}
- name: KEYRING__VAULT__MOUNT
  value: {{ $v.mount | quote }}
{{- with $v.namespace }}
- name: KEYRING__VAULT__NAMESPACE
  value: {{ . | quote }}
{{- end }}
- name: KEYRING__VAULT__AUTH__METHOD
  value: {{ $v.auth.method | quote }}
- name: KEYRING__VAULT__AUTH__ROLE
  value: {{ printf "%s-%s" (required "keyring.vault.auth.role is required when keyring.provider is vault-transit" $v.auth.role) .component | quote }}
- name: KEYRING__VAULT__AUTH__MOUNT
  value: {{ $v.auth.mount | quote }}
- name: KEYRING__VAULT__AUTH__JWTPATH
  value: {{ $v.auth.jwtPath | quote }}
{{- with $v.caCertFile }}
- name: KEYRING__VAULT__CACERTFILE
  value: {{ . | quote }}
{{- end }}
- name: KEYRING__VAULT__TIMEOUTSECONDS
  value: {{ $v.timeoutSeconds | quote }}
{{- end }}
{{- end }}

{{/*
The projected service-account token OpenBao logs in with, under the vault-transit provider only. The mount
directory and the projected file name are both cut from keyring.vault.auth.jwtPath, so the file mounted is
exactly the one KEYRING__VAULT__AUTH__JWTPATH names. Call with the root context.
*/}}
{{- define "ravenhold.keyringTokenMount" -}}
{{- if eq .Values.keyring.provider "vault-transit" }}
- name: openbao-token
  mountPath: {{ dir .Values.keyring.vault.auth.jwtPath | quote }}
  readOnly: true
{{- end }}
{{- end }}

{{- define "ravenhold.keyringTokenVolume" -}}
{{- if eq .Values.keyring.provider "vault-transit" }}
- name: openbao-token
  projected:
    sources:
      - serviceAccountToken:
          audience: {{ .Values.keyring.vault.auth.audience | quote }}
          expirationSeconds: {{ .Values.keyring.vault.auth.expirationSeconds }}
          path: {{ base .Values.keyring.vault.auth.jwtPath | quote }}
{{- end }}
{{- end }}

{{/*
Environment of the api container and the migration Job: plain values, then every key of the existing Secret.
The Job deliberately never sets Migrations__RunOnBoot, so the boot block (migrations) runs in it.
*/}}
{{- define "ravenhold.apiEnv" -}}
{{- if .Values.database.existingSecret }}
{{- include "ravenhold.dbCreds" . }}
- name: ConnectionStrings__Default
  value: {{ printf "Host=%s;Port=%v;Database=%s;Username=$(DB_USER);Password=$(DB_PASSWORD);SSL Mode=%s;Maximum Pool Size=%v;Application Name=ravenhold-api" (required "database.host is required with database.existingSecret" .Values.database.host) .Values.database.port .Values.database.name (.Values.database.sslMode | title) .Values.database.api.maxPoolSize | quote }}
{{- end }}
{{- range $k, $v := .Values.api.env }}
- name: {{ $k }}
  value: {{ $v | quote }}
{{- end }}
{{- include "ravenhold.keyringEnv" (dict "ctx" . "component" "api") | nindent 0 }}
{{- if .Values.ibGateway.live.enabled }}
- name: GatewayScreen__Live__Host
  value: {{ include "ravenhold.fullname" . }}-ib-gateway
- name: GatewayScreen__Live__Port
  value: "5900"
{{- end }}
{{- if .Values.ibGateway.paper.enabled }}
- name: GatewayScreen__Paper__Host
  value: {{ include "ravenhold.fullname" . }}-ib-gateway-paper
- name: GatewayScreen__Paper__Port
  value: "5900"
{{- end }}
{{- end }}

{{/*
The analytics ServiceAccount: the identity Anthropic workload identity federation trusts (the rule's subject is
system:serviceaccount:<namespace>:<this name>). The api pod runs as it too when api.anthropicFederation.enabled.
*/}}
{{- define "ravenhold.analyticsServiceAccountName" -}}
{{- include "ravenhold.fullname" . }}-analytics
{{- end }}

{{/*
Anthropic workload identity federation, shared by analytics and the api so both use exactly the same token file,
audience and IDs (all from analytics.anthropicFederation). Env entries, the volumeMount and the projected volume.
*/}}
{{- define "ravenhold.anthropicFederationEnv" -}}
{{- with .Values.analytics.anthropicFederation -}}
- name: ANTHROPIC_IDENTITY_TOKEN_FILE
  value: /var/run/secrets/anthropic.com/token
- name: ANTHROPIC_FEDERATION_RULE_ID
  value: {{ required "analytics.anthropicFederation.ruleId is required when enabled" .ruleId | quote }}
- name: ANTHROPIC_ORGANIZATION_ID
  value: {{ required "analytics.anthropicFederation.organizationId is required when enabled" .organizationId | quote }}
{{- if .serviceAccountId }}
- name: ANTHROPIC_SERVICE_ACCOUNT_ID
  value: {{ .serviceAccountId | quote }}
{{- end }}
{{- if .workspaceId }}
- name: ANTHROPIC_WORKSPACE_ID
  value: {{ .workspaceId | quote }}
{{- end }}
{{- end }}
{{- end }}

{{- define "ravenhold.anthropicFederationMount" -}}
- name: anthropic-token
  mountPath: /var/run/secrets/anthropic.com
  readOnly: true
{{- end }}

{{- define "ravenhold.anthropicFederationVolume" -}}
- name: anthropic-token
  projected:
    sources:
      - serviceAccountToken:
          audience: {{ .Values.analytics.anthropicFederation.audience | quote }}
          expirationSeconds: {{ .Values.analytics.anthropicFederation.expirationSeconds }}
          path: token
{{- end }}

{{/*
DATABASE_URL (named for pg_stat_activity) and the analytics process's connection cap, rendered together wherever analytics code reads the database.
*/}}
{{- define "ravenhold.analyticsDatabaseEnv" }}
{{- $ctx := .ctx }}
- name: DATABASE_URL
  value: {{ printf "postgresql://$(DB_USER):$(DB_PASSWORD)@%s:%v/%s?sslmode=%s&application_name=%s" $ctx.Values.database.host $ctx.Values.database.port $ctx.Values.database.name $ctx.Values.database.sslMode .application | quote }}
- name: DATABASE_MAX_CONNECTIONS
  value: {{ $ctx.Values.database.analytics.maxConnections | quote }}
{{- end }}

{{/*
Environment shared by the analytics Deployment and the bootstrap Job: the plain analytics.env values, the database
URL with its credentials, and the Anthropic federation variables. RSSHUB_URL is added by the Deployment alone
(the Job has no RSSHub sidecar). The IBKR variables follow in "ravenhold.analyticsIbEnv".
*/}}
{{- define "ravenhold.analyticsEnv" -}}
{{- range $k, $v := .Values.analytics.env }}
- name: {{ $k }}
  value: {{ $v | quote }}
{{- end }}
{{- if .Values.database.existingSecret }}
{{- include "ravenhold.dbCreds" . }}
{{- include "ravenhold.analyticsDatabaseEnv" (dict "ctx" . "application" "ravenhold-analytics") }}
{{- end }}
{{- include "ravenhold.keyringEnv" (dict "ctx" . "component" "analytics") | nindent 0 }}
{{- if .Values.analytics.anthropicFederation.enabled }}
{{- /* Workload identity federation: the SDK exchanges the projected token for an Anthropic access token.
       An ANTHROPIC_API_KEY in the secret still wins over this. */}}
{{ include "ravenhold.anthropicFederationEnv" . }}
{{- end }}
{{- end }}

{{/*
The IB Gateway endpoints analytics connects to, for whichever gateways are enabled.
*/}}
{{- define "ravenhold.analyticsIbEnv" -}}
{{- if .Values.ibGateway.live.enabled }}
- name: IBKR_HOST
  value: {{ include "ravenhold.fullname" . }}-ib-gateway
- name: IBKR_PORT
  value: "4003"
{{- end }}
{{- if .Values.ibGateway.paper.enabled }}
- name: IBKR_PAPER_HOST
  value: {{ include "ravenhold.fullname" . }}-ib-gateway-paper
- name: IBKR_PAPER_PORT
  value: "4004"
{{- end }}
{{- end }}

{{/*
The bootstrap Job's name: suffixed with a short hash of its whole spec, so any change renders a new Job (a Job's pod
template is immutable) while the same spec renders the same name (never .Release.Revision).
NOTES.txt uses this same template for the log command.
*/}}
{{- define "ravenhold.bootstrapJobName" -}}
{{- printf "%s-bootstrap-%s" (include "ravenhold.fullname" . | trunc 44 | trimSuffix "-") (include "ravenhold.bootstrapJobSpec" . | sha256sum | trunc 8) }}
{{- end }}
