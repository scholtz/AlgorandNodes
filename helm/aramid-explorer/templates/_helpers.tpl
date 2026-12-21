{{/* Name of the chart, used in labels */}}
{{- define "aramid-explorer.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Prefix of every resource name: the release name, plus the chart name when the release name does not contain it */}}
{{- define "aramid-explorer.fullname" -}}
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

{{- define "aramid-explorer.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ include "aramid-explorer.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Labels every pod of the release carries; a component label is added next to them. The pod
     templates carry these only, not the chart version: a new chart version alone restarts no pod */}}
{{- define "aramid-explorer.selector" -}}
app.kubernetes.io/name: {{ include "aramid-explorer.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* An image by digest only: a tag can be moved, a digest names exactly the build that was tested.
     Call with (dict "image" .Values.api.image "what" "api") */}}
{{- define "aramid-explorer.image" -}}
{{- $digest := toString (.image.digest | default "") -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail (printf "%s.image.digest must be set to the digest of an explorer build (sha256:<64 hex>); tags are not accepted" .what) -}}
{{- end -}}
{{- printf "%s@%s" (required (printf "%s.image.repository must be set" .what) .image.repository) $digest -}}
{{- end -}}

{{- define "aramid-explorer.apiImage" -}}
{{- include "aramid-explorer.image" (dict "image" .Values.api.image "what" "api") -}}
{{- end -}}

{{- define "aramid-explorer.daemonImage" -}}
{{- include "aramid-explorer.image" (dict "image" .Values.daemon.image "what" "daemon") -}}
{{- end -}}

{{/* The PostgreSQL image: tag pinned by digest when a digest is given */}}
{{- define "aramid-explorer.postgresImage" -}}
{{- $img := .Values.postgres.image -}}
{{- if $img.digest -}}
{{- printf "%s:%s@%s" $img.repository (toString $img.tag) $img.digest -}}
{{- else -}}
{{- printf "%s:%s" $img.repository (toString $img.tag) -}}
{{- end -}}
{{- end -}}

{{- define "aramid-explorer.secret" -}}
{{- required "existingSecret must name the Secret that holds DATABASE_URL, ADMIN_API_KEY and the POSTGRES_* values (README.md, \"Secrets\")" .Values.existingSecret -}}
{{- end -}}

{{- define "aramid-explorer.postgresClaim" -}}
{{- .Values.postgres.persistence.existingClaim | default (printf "%s-postgres-data" (include "aramid-explorer.fullname" .)) -}}
{{- end -}}

{{/* The settings of the explorer as ConfigMap data: the values of `config` as strings, and the two
     the chart owns (the containers listen on the port the Service and the probes use). A number of
     a values file is a float for Helm: it is written the JSON way, which has no exponent below 1e21 */}}
{{- define "aramid-explorer.configData" -}}
"API_HOST": "0.0.0.0"
"API_PORT": "8000"
{{- range $key, $value := (.Values.config | default dict) }}
{{- if not (has $key (list "API_HOST" "API_PORT")) }}
{{- /* numbers, lists and maps the JSON way; the name quoted, or YAML reads N, NO, ON as booleans */}}
{{ $key | quote }}: {{ ternary (toJson $value) (toString $value) (or (kindIs "float64" $value) (kindIs "map" $value) (kindIs "slice" $value)) | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/* Pod security context of the API, the daemon and the migration job: uid of the user of the images */}}
{{- define "aramid-explorer.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{/* Security context of every container: unprivileged, read-only root file system */}}
{{- define "aramid-explorer.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}

{{/* The endpoint lists of the chains from endpointsSecret, for the API and the daemon: one variable per known key,
     so nothing else in that Secret becomes a setting */}}
{{- define "aramid-explorer.endpointsEnv" -}}
{{- $secret := .Values.endpointsSecret -}}
{{- range $key := list "ALGORAND_INDEXER_URLS" "VOI_INDEXER_URLS" "ARAMID_INDEXER_URLS" "BASE_RPC_URLS" "ARBITRUM_RPC_URLS" }}
- name: {{ $key }}
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: {{ $key }}
      optional: true
{{- end }}
{{- end -}}

{{/* nodeSelector, tolerations and affinity of every pod */}}
{{- define "aramid-explorer.scheduling" -}}
{{- with .Values.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* Init container that waits for the PostgreSQL of the release, so that a first install or a node
     restart does not count restarts. Call with (dict "root" . "image" <image> "pullPolicy" <policy>) */}}
{{- define "aramid-explorer.waitForPostgres" -}}
- name: wait-for-postgres
  image: {{ .image }}
  imagePullPolicy: {{ .pullPolicy | default "IfNotPresent" }}
  command:
    - python
    - -c
    - |
      import socket, sys, time
      for attempt in range(60):
          try:
              socket.create_connection(("{{ include "aramid-explorer.fullname" .root }}-postgres", 5432), timeout=3).close()
              sys.exit(0)
          except OSError:
              time.sleep(5)
      sys.exit("PostgreSQL did not answer on port 5432 for 5 minutes")
  resources:
    requests:
      cpu: 10m
      memory: 32Mi
    limits:
      memory: 64Mi
  securityContext:
    {{- include "aramid-explorer.containerSecurityContext" .root | nindent 4 }}
{{- end -}}
