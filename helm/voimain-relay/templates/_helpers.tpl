{{/*
Scheduling settings of the relay pod.
*/}}
{{- define "relay.scheduling" -}}
{{- /* Pinned with a node selector, not spec.nodeName: nodeName bypasses the scheduler, so a
       cordoned or drained node would get the pod straight back. */}}
{{- if .Values.nodeName }}
nodeSelector:
  kubernetes.io/hostname: {{ .Values.nodeName | quote }}
{{- end }}
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.affinity }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}
