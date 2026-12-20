{{/* Name of the chart, used in labels */}}
{{- define "aramid-bridge-web.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Prefix of every resource name: the release name, plus the chart name when the release name does not contain it */}}
{{- define "aramid-bridge-web.fullname" -}}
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

{{- define "aramid-bridge-web.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ include "aramid-bridge-web.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "aramid-bridge-web.selector" -}}
app.kubernetes.io/name: {{ include "aramid-bridge-web.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* The image, by digest only: a tag can be moved, a digest names exactly the build that was tested */}}
{{- define "aramid-bridge-web.image" -}}
{{- $digest := toString (.Values.image.digest | default "") -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail "image.digest must be set to the digest of a build of the web application (sha256:<64 hex>); tags are not accepted" -}}
{{- end -}}
{{- printf "%s@%s" (required "image.repository must be set" .Values.image.repository) $digest -}}
{{- end -}}

{{/* The content of /app/config.json: required, and it must be a JSON object */}}
{{- define "aramid-bridge-web.configJson" -}}
{{- $text := toString (.Values.configJson | default "") -}}
{{- if not (trim $text) -}}
{{- fail "configJson must be set to the content of config.json (--set-file configJson=config.json)" -}}
{{- end -}}
{{- if not (hasPrefix "{" (trim $text)) -}}
{{- fail "configJson is not a JSON object" -}}
{{- else -}}
{{- /* fails the render with the parser's message when the text is not valid JSON (only reached with
       an object-like text: `helm lint` goes on after a `fail`) */ -}}
{{- $parsed := mustFromJson $text -}}
{{- end -}}
{{- $text -}}
{{- end -}}
