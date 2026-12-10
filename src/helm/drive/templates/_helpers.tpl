{{/*
Expand the name of the chart.
*/}}
{{- define "drive.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "drive.fullname" -}}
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
Create chart name and version as used by the chart label.
*/}}
{{- define "drive.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
drive.labels
*/}}
{{- define "drive.labels" -}}
helm.sh/chart: {{ include "drive.chart" . }}
{{ include "drive.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "drive.selectorLabels" -}}
app.kubernetes.io/name: {{ include "drive.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
transform dictionnary of environment variables
Usage : {{ include "drive.env.transformDict" .Values.envVars }}

Example:
envVars:
  # Using simple strings as env vars
  ENV_VAR_NAME: "envVar value"
  # Using a value from a configMap
  ENV_VAR_FROM_CM:
    configMapKeyRef:
      name: cm-name
      key: "key_in_cm"
  # Using a value from a secret
  ENV_VAR_FROM_SECRET:
    secretKeyRef:
      name: secret-name
      key: "key_in_secret"
*/}}
{{- define "drive.env.transformDict" -}}
{{- range $key, $value := . }}
- name: {{ $key | quote }}
{{- if $value | kindIs "map" }}
  valueFrom: {{ $value | toYaml | nindent 4 }}
{{- else }}
  value: {{ $value | quote }}
{{- end }}
{{- end }}
{{- end }}


{{/*
drive env vars
*/}}
{{- define "drive.common.env" -}}
{{- $topLevelScope := index . 0 -}}
{{- $workerScope := index . 1 -}}
{{- include "drive.env.transformDict" $workerScope.envVars -}}
{{- end }}

{{/*
drive backend env vars: backend.envVars overridden by component specific env vars
Usage : {{ include "drive.backend.env" (list .Values.backend .Values.backend.django.envVars) }}
*/}}
{{- define "drive.backend.env" -}}
{{- $envVars := deepCopy ((index . 0).envVars | default dict) -}}
{{- range $key, $value := (index . 1 | default dict) }}
{{- $_ := set $envVars $key $value -}}
{{- end }}
{{- include "drive.env.transformDict" $envVars -}}
{{- end }}

{{/*
Common labels

Requires array with top level scope and component name
*/}}
{{- define "drive.common.labels" -}}
{{- $topLevelScope := index . 0 -}}
{{- $component := index . 1 -}}
{{- include "drive.labels" $topLevelScope }}
app.kubernetes.io/component: {{ $component }}
{{- end }}

{{/*
Common selector labels

Requires array with top level scope and component name
*/}}
{{- define "drive.common.selectorLabels" -}}
{{- $topLevelScope := index . 0 -}}
{{- $component := index . 1 -}}
{{- include "drive.selectorLabels" $topLevelScope }}
app.kubernetes.io/component: {{ $component }}
{{- end }}

{{- define "drive.probes.abstract" -}}
{{- if .exec -}}
exec:
{{- toYaml .exec | nindent 2 }}
{{- else if .tcpSocket -}}
tcpSocket:
{{- toYaml .tcpSocket | nindent 2 }}
{{- else -}}
httpGet:
  path: {{ .path }}
  port: {{ .targetPort }}
{{- end }}
initialDelaySeconds: {{ .initialDelaySeconds | eq nil | ternary 0 .initialDelaySeconds }}
timeoutSeconds: {{ .timeoutSeconds | eq nil | ternary 1 .timeoutSeconds }}
periodSeconds: {{ .periodSeconds | eq nil | ternary 1 .periodSeconds }}
failureThreshold: {{ .failureThreshold | eq nil | ternary 1 .failureThreshold }}
{{- end }}

{{/*
Full name for the backend

Requires top level scope
*/}}
{{- define "drive.backend.fullname" -}}
{{ include "drive.fullname" . }}-backend
{{- end }}

{{/*
Full name for the frontend

Requires top level scope
*/}}
{{- define "drive.frontend.fullname" -}}
{{ include "drive.fullname" . }}-frontend
{{- end }}

{{/*
Full name for the Posthog

Requires top level scope
*/}}
{{- define "drive.posthog.fullname" -}}
{{ include "drive.fullname" . }}-posthog
{{- end }}

{{/*
Full name for the yProvider

Requires top level scope
*/}}
{{- define "drive.yProvider.fullname" -}}
{{ include "drive.fullname" . }}-y-provider
{{- end }}

{{/*
Usage : {{ include "drive.secret.dockerconfigjson.name" (dict "fullname" (include "drive.fullname" .) "imageCredentials" .Values.path.to.the.image1) }}
*/}}
{{- define "drive.secret.dockerconfigjson.name" }}
{{- if (default (dict) .imageCredentials).name }}{{ .imageCredentials.name }}{{ else }}{{ .fullname | trunc 63 | trimSuffix "-" }}-dockerconfig{{ end -}}
{{- end }}

{{/*
Usage : {{ include "drive.secret.dockerconfigjson" (dict "fullname" (include "drive.fullname" .) "imageCredentials" .Values.path.to.the.image1) }}
*/}}
{{- define "drive.secret.dockerconfigjson" }}
{{- if .imageCredentials -}}
apiVersion: v1
kind: Secret
metadata:
  name: {{ template "drive.secret.dockerconfigjson.name" (dict "fullname" .fullname "imageCredentials" .imageCredentials) }}
  annotations:
    "helm.sh/hook": pre-install,pre-upgrade
    "helm.sh/hook-weight": "-5"
    "helm.sh/hook-delete-policy": before-hook-creation
type: kubernetes.io/dockerconfigjson
data:
  .dockerconfigjson: {{ template "drive.secret.dockerconfigjson.data" .imageCredentials }}
{{- end -}}
{{- end }}

{{/*
Environment enabling the prometheus metrics of the backend on the django
container, and on it only: the celery workers serve no request, so their
metrics would never be read. A pod is only ever scraped over plain http, TLS
ending at the ingress, so the path is also taken out of the redirect to https.
Each variable is skipped when the deployment sets it by hand, in either env
map. The bearer token (PROMETHEUS_API_KEY) is not set here: it is a secret,
given through `backend.envVars`.

Requires top level scope
*/}}
{{- define "drive.backend.metrics.env" -}}
{{- if .Values.backend.metrics.enabled -}}
{{- $named := merge (dict) ((.Values.backend.django | default dict).envVars | default dict) (.Values.backend.envVars | default dict) -}}
{{- range $variable := list "PROMETHEUS_METRICS_ENABLED" "PROMETHEUS_METRICS_SSL_REDIRECT_EXEMPT" -}}
{{- if not (hasKey $named $variable) }}
- name: {{ $variable | quote }}
  value: "True"
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
The Secret a monitor reads the bearer token of a scrape from: the one named in
`backend.metrics.apiKeySecret`, or else the one PROMETHEUS_API_KEY is taken
from in the env of the backend. A token that comes from nowhere the Prometheus
Operator can read is refused at render time, rather than left to fail at scrape
time with a 401.

Requires top level scope
*/}}
{{- define "drive.metrics.apiKeySecret" -}}
{{- $ref := .Values.backend.metrics.apiKeySecret | default dict -}}
{{- if not $ref.name -}}
{{- $envVars := merge (dict) ((.Values.backend.django | default dict).envVars | default dict) (.Values.backend.envVars | default dict) -}}
{{- $fromEnv := index $envVars "PROMETHEUS_API_KEY" -}}
{{- $ref = (kindIs "map" $fromEnv) | ternary $fromEnv dict -}}
{{- $ref = $ref.secretKeyRef | default dict -}}
{{- end -}}
{{- if not (and $ref.name $ref.key) -}}
{{- fail "a monitor scrapes the backend with the bearer token of PROMETHEUS_API_KEY, which has to come from a Secret. Give it as a secretKeyRef in backend.envVars, or name the Secret in backend.metrics.apiKeySecret" -}}
{{- end -}}
name: {{ $ref.name | quote }}
key: {{ $ref.key | quote }}
{{- end }}

{{/*
The endpoint of a ServiceMonitor or a PodMonitor scraping the backend: its port
and path, the scrape settings of the monitor and the bearer token.

Requires a dict with "root" (top level scope) and "monitor" (the serviceMonitor
or podMonitor values)
*/}}
{{- define "drive.metrics.endpoint" -}}
- port: http
  path: "/metrics"
  scheme: http
  {{- with .monitor.interval }}
  interval: {{ . }}
  {{- end }}
  {{- with .monitor.scrapeTimeout }}
  scrapeTimeout: {{ . }}
  {{- end }}
  honorLabels: {{ .monitor.honorLabels }}
  authorization:
    type: Bearer
    credentials:
      {{- include "drive.metrics.apiKeySecret" .root | nindent 6 }}
  {{- with .monitor.relabelings }}
  relabelings:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .monitor.metricRelabelings }}
  metricRelabelings:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}

{{/*
Build the nginx configuration-snippet adding the security headers of the media
ingresses: static Content-Security-Policy and X-Content-Type-Options, plus the
Content-Disposition relayed from the media-auth subrequest so the backend can
force the download of active content (SVG, XML). Empty values are skipped.
A user-provided configuration-snippet annotation takes precedence over this default.
*/}}
{{- define "drive.mediaSecurityHeadersSnippet" -}}
{{- $securityHeaders := .securityHeaders -}}
{{- $lines := list -}}
{{- if $securityHeaders.relayContentDisposition -}}
{{/* auth_request_set needs auth_request: no relay with auth-keepalive, which goes through Lua. */}}
{{-   $lines = append $lines "auth_request_set $mediaContentDisposition $upstream_http_content_disposition;" -}}
{{-   $lines = append $lines "proxy_hide_header Content-Disposition;" -}}
{{-   $lines = append $lines "add_header Content-Disposition $mediaContentDisposition;" -}}
{{- end -}}
{{- if $securityHeaders.contentSecurityPolicy -}}
{{-   $lines = append $lines (printf "add_header Content-Security-Policy %s always;" ($securityHeaders.contentSecurityPolicy | quote)) -}}
{{- end -}}
{{- if $securityHeaders.xContentTypeOptions -}}
{{-   $lines = append $lines (printf "add_header X-Content-Type-Options %s always;" ($securityHeaders.xContentTypeOptions | quote)) -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end -}}

{{/* Add the default security headers snippet to the annotations of a media ingress. */}}
{{- define "drive.mediaIngressAnnotations" -}}
{{- $annotations := deepCopy .annotations | default dict -}}
{{- if .proxy -}}
{{- /* the media proxy does what these annotations asked of ingress-nginx */ -}}
{{- range $key := list "auth-url" "auth-response-headers" "upstream-vhost" "configuration-snippet" "rewrite-target" -}}
{{- $_ := unset $annotations (printf "nginx.ingress.kubernetes.io/%s" $key) -}}
{{- end -}}
{{- toYaml $annotations -}}
{{- else -}}
{{- if not (hasKey $annotations "nginx.ingress.kubernetes.io/configuration-snippet") -}}
{{-   $snippet := include "drive.mediaSecurityHeadersSnippet" . -}}
{{-   if $snippet -}}
{{-     $_ := set $annotations "nginx.ingress.kubernetes.io/configuration-snippet" $snippet -}}
{{-   end -}}
{{- end -}}
{{- toYaml $annotations -}}
{{- end -}}
{{- end -}}

{{/*
"true" when the chart runs for OpenShift: `openshift: true`, or `auto` on a cluster serving the Route API.
Usage: {{ if include "drive.openshift" . }}
Requires top level scope
*/}}
{{- define "drive.openshift" -}}
{{- $mode := toString (.Values.openshift | default "false") -}}
{{- if eq $mode "true" -}}
true
{{- else if and (eq $mode "auto") (.Capabilities.APIVersions.Has "route.openshift.io/v1") -}}
true
{{- end -}}
{{- end }}

{{/*
A security context as YAML, or nothing. On OpenShift the user and group IDs are left to the SCC (restricted-v2 assigns them and rejects fixed
ones), so they are not rendered; a null security context then gets the restricted defaults. Elsewhere it is rendered as given.
Usage: {{- $sc := include "drive.securityContext" (list $ .Values.backend.securityContext) }}
*/}}
{{- define "drive.securityContext" -}}
{{- $root := index . 0 -}}
{{- $context := index . 1 -}}
{{- if include "drive.openshift" $root -}}
{{- if $context -}}
{{- toYaml (omit $context "runAsUser" "runAsGroup" "fsGroup" "supplementalGroups") -}}
{{- else -}}
{{- toYaml (dict "allowPrivilegeEscalation" false "capabilities" (dict "drop" (list "ALL")) "runAsNonRoot" true "seccompProfile" (dict "type" "RuntimeDefault")) -}}
{{- end -}}
{{- else if $context -}}
{{- toYaml $context -}}
{{- end -}}
{{- end }}

{{/*
One OpenShift Route to a Service port named `http`.
Requires a dict with "root", "name" (suffix of the Route name), "host" (may be empty), "path", "service" and optionally "annotations".
*/}}
{{- define "drive.route" -}}
---
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: {{ printf "%s-%s" (include "drive.fullname" .root) .name | trunc 63 | trimSuffix "-" }}
  namespace: {{ .root.Release.Namespace | quote }}
  labels:
    {{- include "drive.labels" .root | nindent 4 }}
  {{- $annotations := merge (dict) (.annotations | default dict) (.root.Values.route.annotations | default dict) }}
  {{- if .root.Values.route.timeout }}
  {{- $_ := set $annotations "haproxy.router.openshift.io/timeout" .root.Values.route.timeout }}
  {{- end }}
  {{- with $annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  {{- if .host }}
  host: {{ .host | quote }}
  {{- end }}
  path: {{ .path | quote }}
  to:
    kind: Service
    name: {{ .service }}
    weight: 100
  port:
    targetPort: http
  {{- with .root.Values.route.tls }}
  tls:
    termination: {{ .termination }}
    {{- if ne .termination "passthrough" }}
    insecureEdgeTerminationPolicy: {{ .insecureEdgeTerminationPolicy }}
    {{- end }}
  {{- end }}
  wildcardPolicy: None
{{- end }}

{{/*
Name of the theme customization ConfigMap, scoped to the release: two releases in one namespace no longer collide. For a release called `drive`
(the usual one) it is still `drive-theme-customization`.
*/}}
{{- define "drive.themeCustomization.fullname" -}}
{{- printf "%s-theme-customization" (include "drive.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
OIDC settings of the backend from `oidc.preset` (keycloak, proconnect, none): the endpoints derived from `oidc.issuer`, the scopes, the user
fields and the client credentials. They are defaults: a variable the backend envVars already set is not rendered. `oidc.issuer` is the URL of the
realm (keycloak) or of the provider (proconnect), as the browser reaches it. `oidc.internalIssuer` replaces it for the calls the backend makes
itself (token, userinfo, JWKS) when the public address is not reachable or trusted from the pods. Nothing assumes who made the realm: the client id
is a value (`oidc.clientId`) or a key of `oidc.existingSecret`, the client secret is a key of that Secret. Drive's own variable names
(`OIDC_USERINFO_*`; `OIDC_USER_INFO` and `OIDC_STORE_CLAIMS` are left to the values).
Requires top level scope
*/}}
{{- define "drive.oidc.env" -}}
{{- $oidc := .Values.oidc | default dict -}}
{{- $preset := $oidc.preset | default "none" -}}
{{- if ne $preset "none" -}}
{{- $issuer := required "oidc.issuer is required when oidc.preset is set" ($oidc.issuer | default "" | trimSuffix "/") -}}
{{- $internal := ($oidc.internalIssuer | default $issuer) | trimSuffix "/" -}}
{{- $keys := $oidc.secretKeys | default dict -}}
{{- $defaults := dict "OIDC_RP_SIGN_ALGO" "RS256" -}}
{{- if eq $preset "keycloak" -}}
{{- $_ := set $defaults "OIDC_OP_AUTHORIZATION_ENDPOINT" (printf "%s/protocol/openid-connect/auth" $issuer) -}}
{{- $_ := set $defaults "OIDC_OP_LOGOUT_ENDPOINT" (printf "%s/protocol/openid-connect/logout" $issuer) -}}
{{- $_ := set $defaults "OIDC_OP_TOKEN_ENDPOINT" (printf "%s/protocol/openid-connect/token" $internal) -}}
{{- $_ := set $defaults "OIDC_OP_USER_ENDPOINT" (printf "%s/protocol/openid-connect/userinfo" $internal) -}}
{{- $_ := set $defaults "OIDC_OP_JWKS_ENDPOINT" (printf "%s/protocol/openid-connect/certs" $internal) -}}
{{- $_ := set $defaults "OIDC_RP_SCOPES" "openid email profile" -}}
{{- $_ := set $defaults "OIDC_USERINFO_FULLNAME_FIELDS" "given_name,family_name" -}}
{{- $_ := set $defaults "OIDC_USERINFO_SHORTNAME_FIELD" "given_name" -}}
{{- /* Single sign-on and global logout inside a Suite (ADR-0022): silent login, and database sessions for the back-channel logout. */ -}}
{{- $silent := true -}}
{{- if hasKey $oidc "silentLogin" -}}{{- $silent = $oidc.silentLogin -}}{{- end -}}
{{- if $silent -}}
{{- $_ := set $defaults "FRONTEND_SILENT_LOGIN_ENABLED" "True" -}}
{{- end -}}
{{- $_ := set $defaults "SESSION_ENGINE" ($oidc.sessionEngine | default "django.contrib.sessions.backends.cached_db") -}}
{{- /* OIDC_OP_URL is the issuer that the back-channel logout token must carry in `iss`: django-lasuite compares the two strings exactly, so it is the public URL of the realm without a trailing slash, never internalIssuer */ -}}
{{- $_ := set $defaults "OIDC_OP_URL" $issuer -}}
{{- else if eq $preset "proconnect" -}}
{{- $_ := set $defaults "OIDC_OP_AUTHORIZATION_ENDPOINT" (printf "%s/api/v2/authorize" $issuer) -}}
{{- $_ := set $defaults "OIDC_OP_LOGOUT_ENDPOINT" (printf "%s/api/v2/session/end" $issuer) -}}
{{- $_ := set $defaults "OIDC_OP_TOKEN_ENDPOINT" (printf "%s/api/v2/token" $internal) -}}
{{- $_ := set $defaults "OIDC_OP_USER_ENDPOINT" (printf "%s/api/v2/userinfo" $internal) -}}
{{- $_ := set $defaults "OIDC_OP_JWKS_ENDPOINT" (printf "%s/api/v2/jwks" $internal) -}}
{{- $_ := set $defaults "OIDC_RP_SCOPES" "openid email given_name usual_name siret" -}}
{{- $_ := set $defaults "OIDC_AUTH_REQUEST_EXTRA_PARAMS" "{\"acr_values\": \"eidas1\"}" -}}
{{- $_ := set $defaults "OIDC_USERINFO_FULLNAME_FIELDS" "given_name,usual_name" -}}
{{- $_ := set $defaults "OIDC_USERINFO_SHORTNAME_FIELD" "given_name" -}}
{{- else -}}
{{- fail (printf "oidc.preset must be keycloak, proconnect or none, not %q" $preset) -}}
{{- end -}}
{{- if $oidc.clientId -}}
{{- $_ := set $defaults "OIDC_RP_CLIENT_ID" $oidc.clientId -}}
{{- else if $oidc.existingSecret -}}
{{- $_ := set $defaults "OIDC_RP_CLIENT_ID" (dict "secretKeyRef" (dict "name" $oidc.existingSecret "key" ($keys.clientId | default "clientId"))) -}}
{{- end -}}
{{- if $oidc.existingSecret -}}
{{- $_ := set $defaults "OIDC_RP_CLIENT_SECRET" (dict "secretKeyRef" (dict "name" $oidc.existingSecret "key" ($keys.clientSecret | default "clientSecret"))) -}}
{{- end -}}
{{- $set := .Values.backend.envVars | default dict -}}
{{- $django := (.Values.backend.django | default dict).envVars | default dict -}}
{{- $missing := dict -}}
{{- range $name, $value := $defaults -}}
{{- if not (or (hasKey $set $name) (hasKey $django $name)) -}}
{{- $_ := set $missing $name $value -}}
{{- end -}}
{{- end -}}
{{- include "drive.env.transformDict" $missing -}}
{{- end -}}
{{- end }}

{{/*
Environment of the malware detection through a file-scanner (suitenumerique/file-scanner), only when `malwareDetection.fileScanner.enabled`. Without it the Django default stays (the Dummy backend, every file is safe).
`MALWARE_DETECTION_PARAMETERS` is ONE JSON variable that holds the private key of the app, so the key is never a chart value: earlier variables read the settings from a Secret
(`malwareDetection.fileScanner.existingSecret`) and the JSON refers to them as `$(MALWARE_DETECTION_FILESCANNER_...)`, which Kubernetes expands because those variables come first (the dict is rendered in key order, F before P).
The private key is always read from the Secret. The scanner URL, the issuer and the webhook origin come from the Secret too, unless `baseUrl`, `jwtIssuer` or `webhookBaseUrl` gives a plain value.
A variable already given in `backend.envVars` or `backend.django.envVars` wins.
Requires top level scope
*/}}
{{- define "drive.malware.env" -}}
{{- $fs := ((.Values.malwareDetection | default dict).fileScanner | default dict) -}}
{{- if $fs.enabled -}}
{{- $secret := required "malwareDetection.fileScanner.existingSecret is required when the file-scanner is enabled" $fs.existingSecret -}}
{{- $keys := $fs.secretKeys | default dict -}}
{{- $ref := dict -}}
{{- /* a setting is a plain value when the chart is given one, else a reference to its key of the Secret */ -}}
{{- $defaults := dict -}}
{{- range $setting := list (list "URL" $fs.baseUrl ($keys.url | default "fileScannerURL")) (list "ISSUER" $fs.jwtIssuer ($keys.issuer | default "fileScannerIssuer")) (list "WEBHOOK_URL" $fs.webhookBaseUrl ($keys.webhookUrl | default "fileScannerWebhookURL")) (list "PRIVATE_KEY" "" ($keys.privateKey | default "fileScannerPrivateKey")) -}}
{{- $_ := set $defaults (printf "MALWARE_DETECTION_FILESCANNER_%s" (index $setting 0)) (ternary (index $setting 1) (dict "secretKeyRef" (dict "name" $secret "key" (index $setting 2))) (ne (index $setting 1) "")) -}}
{{- end -}}
{{- $params := dict "callback_path" "core.malware_detection.malware_detection_callback" "base_url" "$(MALWARE_DETECTION_FILESCANNER_URL)" "jwt_private_key" "$(MALWARE_DETECTION_FILESCANNER_PRIVATE_KEY)" "jwt_issuer" "$(MALWARE_DETECTION_FILESCANNER_ISSUER)" "jwt_audience" ($fs.jwtAudience | default "file-scanner") "webhook_issuer" ($fs.webhookIssuer | default "file-scanner") "webhook_base_url" "$(MALWARE_DETECTION_FILESCANNER_WEBHOOK_URL)/api/v1.0/webhooks/malware" -}}
{{- $params = merge $params ($fs.parameters | default dict) -}}
{{- $_ := set $defaults "MALWARE_DETECTION_BACKEND" "lasuite.malware_detection.backends.filescanner.FileScannerBackend" -}}
{{- /* the scanner calls the webhook inside the cluster over plain http, signed, without X-Forwarded-Proto: the app would redirect it to https and the verdict would be lost */ -}}
{{- $_ := set $defaults "SECURE_REDIRECT_EXEMPT" "^api/v1\\.0/webhooks/malware/" -}}
{{- $_ := set $defaults "MALWARE_DETECTION_PARAMETERS" ($params | toJson) -}}
{{- $_ := set $defaults "MALWARE_DETECTION_RESCHEDULE_PROCESSING_ANALYSIS_DAYS" ($fs.rescheduleProcessingAnalysisDays | default 0.25 | toString) -}}
{{- $set := .Values.backend.envVars | default dict -}}
{{- $django := (.Values.backend.django | default dict).envVars | default dict -}}
{{- $missing := dict -}}
{{- range $name, $value := $defaults -}}
{{- if not (or (hasKey $set $name) (hasKey $django $name)) -}}
{{- $_ := set $missing $name $value -}}
{{- end -}}
{{- end -}}
{{- include "drive.env.transformDict" $missing -}}
{{- end -}}
{{- end }}

{{/*
"true" when `/media/` and `/media/preview/` are served by the media proxy of the chart: one of the media ingresses is on, and `mediaProxy.enabled`
is true, or unset while running for OpenShift.
Requires top level scope
*/}}
{{- define "drive.mediaProxy" -}}
{{- if or .Values.ingressMedia.enabled .Values.ingressMediaPreview.enabled -}}
{{- $enabled := .Values.mediaProxy.enabled -}}
{{- if kindIs "invalid" $enabled -}}
{{- include "drive.openshift" . -}}
{{- else if $enabled -}}
true
{{- end -}}
{{- end -}}
{{- end }}

{{- define "drive.mediaProxy.fullname" -}}
{{- printf "%s-media-proxy" (include "drive.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
The security headers of one media location, from `ingressMedia.securityHeaders` or `ingressMediaPreview.securityHeaders`, as nginx directives.
Requires a dict with "headers" (the securityHeaders map).
*/}}
{{- define "drive.mediaProxy.headers" -}}
{{- $h := .headers -}}
{{- if $h.relayContentDisposition }}
      auth_request_set $mediaContentDisposition $upstream_http_content_disposition;
      proxy_hide_header Content-Disposition;
      add_header Content-Disposition $mediaContentDisposition;
{{- end }}
{{- if $h.contentSecurityPolicy }}
      proxy_hide_header Content-Security-Policy;
      add_header Content-Security-Policy {{ $h.contentSecurityPolicy | quote }} always;
{{- end }}
{{- if $h.xContentTypeOptions }}
      proxy_hide_header X-Content-Type-Options;
      add_header X-Content-Type-Options {{ $h.xContentTypeOptions | quote }} always;
{{- end }}
{{- end }}

{{/*
Effective SESSION_ENGINE of the backend: a `backend.envVars` (or `backend.django.envVars`) entry wins, then the `keycloak` preset
(`oidc.sessionEngine`), else empty (the application default). Requires top level scope
*/}}
{{- define "drive.sessions.engine" -}}
{{- $oidc := .Values.oidc | default dict -}}
{{- $set := .Values.backend.envVars | default dict -}}
{{- $django := (.Values.backend.django | default dict).envVars | default dict -}}
{{- if hasKey $set "SESSION_ENGINE" -}}
{{- index $set "SESSION_ENGINE" -}}
{{- else if hasKey $django "SESSION_ENGINE" -}}
{{- index $django "SESSION_ENGINE" -}}
{{- else if eq ($oidc.preset | default "none") "keycloak" -}}
{{- $oidc.sessionEngine | default "django.contrib.sessions.backends.cached_db" -}}
{{- end -}}
{{- end }}

{{/*
The `clearsessions` CronJob, as a YAML list of one entry for the CronJob template, when the sessions are kept in the database
(`db` or `cached_db`): without it the session table only grows. Turn it off with `backend.clearSessions.enabled: false`.
Requires top level scope
*/}}
{{- define "drive.sessions.cronjobs" -}}
{{- $engine := include "drive.sessions.engine" . -}}
{{- $c := .Values.backend.clearSessions | default dict -}}
{{- $enabled := true -}}
{{- if hasKey $c "enabled" -}}{{- $enabled = $c.enabled -}}{{- end -}}
{{- if and $enabled (or (eq $engine "django.contrib.sessions.backends.db") (eq $engine "django.contrib.sessions.backends.cached_db")) -}}
- name: clearsessions
  schedule: {{ $c.schedule | default "17 3 * * *" | quote }}
  command: ["python", "manage.py", "clearsessions"]
{{- end -}}
{{- end }}

{{/*
Name of a CronJob: `<fullName>-<job>`, at most 52 characters (the limit of a CronJob name: the controller adds 11 for the names of its Jobs).
A name that fits is kept as it is. A longer one is cut to 43 characters and gets the first 8 characters of the sha256 of the full name, so that two jobs
whose names only differ after the cut do not collide.
Usage: include "drive.cronjob.name" (dict "fullName" $fullName "job" .name)
*/}}
{{- define "drive.cronjob.name" -}}
{{- $full := printf "%s-%s" .fullName .job -}}
{{- if le (len $full) 52 -}}
{{- $full -}}
{{- else -}}
{{- printf "%s-%s" ($full | trunc 43 | trimSuffix "-") (sha256sum $full | trunc 8) -}}
{{- end -}}
{{- end }}
