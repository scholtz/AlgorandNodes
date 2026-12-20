{{/* Name of the chart, used in labels */}}
{{- define "aramid-soldier.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Prefix of every resource name: the release name, plus the chart name when the release name does not contain it */}}
{{- define "aramid-soldier.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "aramid-soldier.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ include "aramid-soldier.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Selector of the soldier pod */}}
{{- define "aramid-soldier.soldierSelector" -}}
app.kubernetes.io/name: {{ include "aramid-soldier.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: soldier
{{- end -}}

{{/* Selector of the Redis pod */}}
{{- define "aramid-soldier.redisSelector" -}}
app.kubernetes.io/name: {{ include "aramid-soldier.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: redis
{{- end -}}

{{/* The soldier image, by digest only: a tag can be moved, a digest names exactly the code that gets the keys */}}
{{- define "aramid-soldier.image" -}}
{{- $digest := toString (.Values.image.digest | default "") -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail "image.digest must be set to the digest of a soldier release (sha256:<64 hex>); tags are not accepted" -}}
{{- end -}}
{{- printf "%s@%s" (required "image.repository must be set" .Values.image.repository) $digest -}}
{{- end -}}

{{/* The Redis image: tag pinned by digest when a digest is given */}}
{{- define "aramid-soldier.redisImage" -}}
{{- $img := .Values.redis.image -}}
{{- if $img.digest -}}
{{- printf "%s:%s@%s" $img.repository $img.tag $img.digest -}}
{{- else -}}
{{- printf "%s:%s" $img.repository $img.tag -}}
{{- end -}}
{{- end -}}

{{- define "aramid-soldier.configSecret" -}}
{{- required "config.existingSecret must name the Secret that holds the files of env/ (README.md, \"Secrets\")" .Values.config.existingSecret -}}
{{- end -}}

{{- define "aramid-soldier.redisSecret" -}}
{{- required "redis.auth.existingSecret must name the Secret that holds the Redis password (README.md, \"Secrets\")" .Values.redis.auth.existingSecret -}}
{{- end -}}

{{- define "aramid-soldier.stateClaim" -}}
{{- .Values.state.existingClaim | default (printf "%s-state" (include "aramid-soldier.fullname" .)) -}}
{{- end -}}

{{- define "aramid-soldier.logsClaim" -}}
{{- .Values.logs.existingClaim | default (printf "%s-logs" (include "aramid-soldier.fullname" .)) -}}
{{- end -}}

{{- define "aramid-soldier.redisClaim" -}}
{{- .Values.redis.persistence.existingClaim | default (printf "%s-redis" (include "aramid-soldier.fullname" .)) -}}
{{- end -}}

{{/* Security context of every container: unprivileged, read-only root file system */}}
{{- define "aramid-soldier.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}

{{/* policyTypes, ingress and egress of the soldier and the kill switch pod: no ingress; egress open, or the operator's rules
     plus DNS and the release's Redis */}}
{{- define "aramid-soldier.egressSpec" }}
{{- with .Values.networkPolicy.soldierEgress }}
  policyTypes: ["Ingress", "Egress"]
  ingress: []
  egress:
    # added by the chart: name resolution and the Redis of this release (the soldier does not start without them)
    - ports:
        - port: 53
          protocol: UDP
        - port: 53
          protocol: TCP
    {{- if $.Values.redis.enabled }}
    - to:
        - podSelector:
            matchLabels:
              {{- include "aramid-soldier.redisSelector" $ | nindent 14 }}
      ports:
        - port: 6379
          protocol: TCP
    {{- end }}
    {{- toYaml . | nindent 4 }}
  {{- else }}
  policyTypes: ["Ingress"]
  ingress: []
  {{- end }}
{{- end -}}
