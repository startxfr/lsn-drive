#!/usr/bin/env bash
# Checks the `openshift` flag of the chart with `helm template` only (no cluster, no plugin), same format as the Docs chart.
# Usage: src/helm/drive/tests/openshift.sh        (needs helm 3 and python3 with PyYAML for the selector check)
set -euo pipefail
chart="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0
ok()  { printf 'ok   %s\n' "$1"; }
ko()  { printf 'FAIL %s\n' "$1"; fail=1; }
# count "<description>" "<expected count>" "<pattern>" <helm template args...>
count() { local desc=$1 want=$2 pat=$3; shift 3
  local got; got=$(helm template d "$chart" "$@" | grep -cE "$pat" || true)
  if [ "$got" = "$want" ]; then ok "$desc"; else ko "$desc (want $want, got $got)"; fi; }
hosts=(--set ingress.enabled=true --set ingress.host=h.example.com
       --set ingressAdmin.enabled=true --set ingressAdmin.host=h.example.com)

# openshift=false: what upstream always rendered
count "false: Ingresses rendered"              2 '^kind: Ingress$' --set openshift=false "${hosts[@]}"
count "false: no Route"                        0 '^kind: Route$'   --set openshift=false "${hosts[@]}"
count "false: no securityContext by default"   0 'runAsNonRoot' --set openshift=false
count "false: superuser job rendered"          1 '^  name: d-drive-backend-createsuperuser$' --set openshift=false
count "false: superuser job can be disabled"   0 '^  name: d-drive-backend-createsuperuser$' --set openshift=false --set backend.createsuperuser.enabled=false
count "false: a fixed UID is kept"            11 'runAsUser: 1000$' --set openshift=false --set backend.securityContext.runAsUser=1000 --set frontend.securityContext.runAsUser=1000
# openshift=true
count "true: no Ingress"                       0 '^kind: Ingress$' --set openshift=true "${hosts[@]}"
count "true: Routes rendered"                  5 '^kind: Route$'   --set openshift=true "${hosts[@]}"
count "true: restricted defaults, no UID"      0 'runAsUser|runAsGroup|fsGroup' --set openshift=true
count "true: restricted defaults on every container" 10 'runAsNonRoot: true' --set openshift=true
count "true: a fixed UID is not rendered"      0 'runAsUser|runAsGroup' --set openshift=true --set backend.securityContext.runAsUser=1000 --set backend.securityContext.runAsGroup=1000
count "true: other settings of a given securityContext are kept" 9 'readOnlyRootFilesystem: true' --set openshift=true --set backend.securityContext.readOnlyRootFilesystem=true --set backend.securityContext.runAsUser=1000
count "true: no superuser job without credentials" 0 'createsuperuser$' --set openshift=true
count "true: superuser job with credentials"   1 '^  name: d-drive-backend-createsuperuser$' --set openshift=true \
  --set backend.envVars.DJANGO_SUPERUSER_EMAIL=a@b.c --set backend.envVars.DJANGO_SUPERUSER_PASSWORD=x
count "true: no TLS Secret needed"             0 'secretName' --set openshift=true "${hosts[@]}"
count "true: no PostHog Ingress"               0 '^kind: Ingress$' --set openshift=true --set posthog.ingress.enabled=true --set posthog.ingressAssets.enabled=true
count "true: metrics Route with its address filter" 1 'ip_whitelist: 10.0.0.0/8' --set openshift=true --set ingressMetrics.enabled=true --set ingressMetrics.host=m.example.com --set route.metricsIpWhitelist=10.0.0.0/8
# theme ConfigMap named after the release
theme=(--set backend.themeCustomization.enabled=true --set-json 'backend.themeCustomization.file_content={"a":1}')
count "theme: ConfigMap and mount use the release name" 2 'name: d-drive-theme-customization$' "${theme[@]}"
got=$(helm template drive "$chart" "${theme[@]}" 2>/dev/null | grep -c 'name: drive-theme-customization$' || true)
if [ "$got" = 2 ]; then ok "theme: release drive keeps the historical name"; else ko "theme: release drive keeps the historical name (got $got)"; fi
# placement, service account and envFrom: every pod spec of every Deployment, Job and CronJob carries them
full=(--set backend.priorityClassName=high --set frontend.priorityClassName=high
      --set backend.serviceAccountName=sa-b --set frontend.serviceAccountName=sa-f
      --set-json 'backend.envFrom=[{"secretRef":{"name":"e-b"}}]' --set-json 'frontend.envFrom=[{"configMapRef":{"name":"e-f"}}]'
      --set-json 'backend.topologySpreadConstraints=[{"maxSkew":1,"topologyKey":"zone","whenUnsatisfiable":"ScheduleAnyway"}]'
      --set-json 'backend.job={"name":"j","command":["true"]}')
pods=$(helm template d "$chart" "${full[@]}" 2>/dev/null | grep -cE '^ +containers:$' || true)
for want in 'priorityClassName: high' 'serviceAccountName: sa-[bf]' 'name: e-[bf]$'; do
  got=$(helm template d "$chart" "${full[@]}" 2>/dev/null | grep -cE "$want" || true)
  if [ "$pods" -gt 8 ] && [ "$got" = "$pods" ]; then ok "placement: '$want' on all $pods pod specs"; else ko "placement: '$want' on $got of $pods pod specs"; fi
done
spread=$(helm template d "$chart" "${full[@]}" 2>/dev/null | grep -c 'topologyKey: zone' || true)
back=$(( pods - 1 ))   # every pod spec but the frontend one
if [ "$spread" = "$back" ]; then ok "placement: topologySpreadConstraints on the $back backend pod specs"; else ko "placement: topologySpreadConstraints $spread of $back"; fi
# Job and CronJob pods never match a Service, PodDisruptionBudget, PodMonitor or ServiceMonitor selector: a running Job pod is Ready and would
# become an endpoint of the backend Service, whose connections it refuses (finding D11 of WP-0004, the generic Job of Drive)
job_values=(--set openshift=true --set backend.metrics.enabled=true --set podMonitor.enabled=true --set serviceMonitor.enabled=true
  --set backend.pdb.enabled=true --set frontend.pdb.enabled=true
  --set backend.envVars.DJANGO_SUPERUSER_EMAIL=a@b.c --set backend.envVars.DJANGO_SUPERUSER_PASSWORD=x
  --set-json 'backend.envVars.PROMETHEUS_API_KEY={"secretKeyRef":{"name":"p","key":"k"}}'
  --set-json 'backend.job={"name":"j","command":["true"]}')
verdict=$(helm template d "$chart" "${job_values[@]}" 2>/dev/null | python3 -c '
import sys, yaml
docs = [d for d in yaml.safe_load_all(sys.stdin) if d]
items = []
for d in docs:
    items += d["items"] if d.get("kind") == "CronJobList" else [d]
selectors, pods = [], []
for d in items:
    k, name = d["kind"], d["metadata"]["name"]
    if k == "Service" and d["spec"].get("selector"): selectors.append((k, name, d["spec"]["selector"]))
    if k in ("PodDisruptionBudget", "PodMonitor", "ServiceMonitor"):
        sel = d["spec"]["selector"].get("matchLabels")
        if sel: selectors.append((k, name, sel))
    if k == "Job": pods.append((k, name, d["spec"]["template"]["metadata"].get("labels", {})))
    if k == "CronJob": pods.append((k, name, d["spec"]["jobTemplate"]["spec"]["template"]["metadata"].get("labels", {})))
unlabeled = [n for k, n, l in pods if not l]
bad = [f"{pk} {pn} matches {sk} {sn}" for pk, pn, pl in pods for sk, sn, sl in selectors if pl and all(pl.get(a) == b for a, b in sl.items())]
print(len(pods), len(selectors), "; ".join(bad + [f"{n} has no pod labels" for n in unlabeled]) or "none")
' 2>&1)
set -- $verdict
if [ "${3:-}" = "none" ] && [ "${1:-0}" -ge 8 ] && [ "${2:-0}" -ge 6 ]; then ok "jobs: none of $1 Job and CronJob pods matches one of $2 selectors, all are labelled"; else ko "jobs: $verdict"; fi
# celery beat never runs twice
count "beat: Recreate strategy by default"      1 '^    type: Recreate$' --show-only templates/backend_celery_beat.yaml
# media proxy (ADR-0013): /media/ and /media/preview/, Content-Disposition relayed, path-style addressing
media=(--set ingressMedia.enabled=true --set ingressMedia.host=h.example.com --set ingressMediaPreview.enabled=true --set ingressMediaPreview.host=h.example.com --set mediaProxy.s3.bucket=bkt)
count "media: proxy Deployment rendered with openshift"   1 '^kind: Deployment$' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: both locations in the nginx configuration"  2 'location ~ \^/media/(preview/)?\(\?<key>\.\+\)\$ \{' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: Content-Disposition relayed on both"        2 'add_header Content-Disposition \$mediaContentDisposition;' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: CSP and nosniff on both"                    4 'add_header (Content-Security-Policy|X-Content-Type-Options) ' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: Routes /media/ and /media/preview/ to the proxy" 2 '^    name: d-drive-media-proxy$' --set openshift=true "${media[@]}" --show-only templates/routes.yaml
count "media: the storage's own security headers are hidden, ours sent once" 4 'proxy_hide_header (Content-Security-Policy|X-Content-Type-Options);' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: no ExternalName Service with the proxy"     0 'type: ExternalName' --set openshift=true "${media[@]}"
count "media: path-style key path"                       2 'rewrite \^ /bkt/\$key break;' --set openshift=true "${media[@]}" --show-only templates/media_proxy.yaml
count "media: off by default, ingresses as before"        0 'media-proxy' --set openshift=false "${media[@]}"
count "media: opt-in without openshift, Prefix paths"     2 'pathType: Prefix' --set mediaProxy.enabled=true "${media[@]}" --show-only templates/ingress_media.yaml --show-only templates/ingress_media_preview.yaml
count "media: nginx-only annotations are dropped in proxy mode" 0 'nginx.ingress.kubernetes.io/(auth-url|upstream-vhost|configuration-snippet)' --set mediaProxy.enabled=true "${media[@]}" --show-only templates/ingress_media.yaml
count "media: and kept without the proxy"                 1 'nginx.ingress.kubernetes.io/auth-url' --set openshift=false "${media[@]}" --show-only templates/ingress_media.yaml
if helm template d "$chart" --set openshift=true --set ingressMedia.enabled=true --set ingressMedia.host=h >/dev/null 2>&1; then
  ko "proxy without bucket must fail"; else ok "proxy without bucket fails"; fi
# oidc preset, with the variable names of Drive
oidc=(--set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive --show-only templates/backend_deployment.yaml)
count "oidc none: no OIDC variable"               0 'name: "OIDC_' --show-only templates/backend_deployment.yaml
count "oidc keycloak: endpoints, scopes and user fields" 9 'name: "OIDC_(OP_[A-Z]+_ENDPOINT|RP_SCOPES|RP_SIGN_ALGO|USERINFO_[A-Z_]+)"' "${oidc[@]}"
count "oidc keycloak: auth endpoint from the issuer" 1 'value: "https://kc.example.com/realms/drive/protocol/openid-connect/auth"' "${oidc[@]}"
count "oidc keycloak: internalIssuer for token, userinfo, JWKS" 3 'value: "http://kc:8080/realms/drive/protocol/openid-connect/' "${oidc[@]}" --set oidc.internalIssuer=http://kc:8080/realms/drive
# single sign-on and global logout (ADR-0022): silent login and database sessions with the keycloak preset
count "sso keycloak: silent login on"                 1 'name: "FRONTEND_SILENT_LOGIN_ENABLED"' "${oidc[@]}"
count "sso keycloak: silent login value is True"      1 'value: "True"' "${oidc[@]}"
count "sso keycloak: database sessions"               1 'value: "django.contrib.sessions.backends.cached_db"' "${oidc[@]}"
count "sso keycloak: silentLogin=false renders nothing" 0 'name: "FRONTEND_SILENT_LOGIN_ENABLED"' "${oidc[@]}" --set oidc.silentLogin=false
count "sso keycloak: silentLogin=false keeps the sessions" 1 'name: "SESSION_ENGINE"' "${oidc[@]}" --set oidc.silentLogin=false
count "sso keycloak: sessionEngine value replaces the default" 1 'value: "core.authentication.sessions"' "${oidc[@]}" --set oidc.sessionEngine=core.authentication.sessions
count "sso keycloak: a backend envVar wins on the engine" 1 'name: "SESSION_ENGINE"' "${oidc[@]}" --set backend.envVars.SESSION_ENGINE=my.Engine
count "sso keycloak: the winning engine is the envVar" 1 'value: "my.Engine"' "${oidc[@]}" --set backend.envVars.SESSION_ENGINE=my.Engine
count "sso keycloak: a backend envVar wins on silent login" 1 'name: "FRONTEND_SILENT_LOGIN_ENABLED"' "${oidc[@]}" --set backend.envVars.FRONTEND_SILENT_LOGIN_ENABLED=False
count "sso proconnect: neither setting"               0 'name: "(FRONTEND_SILENT_LOGIN_ENABLED|SESSION_ENGINE)"' --set oidc.preset=proconnect --set oidc.issuer=https://pc.example.com --show-only templates/backend_deployment.yaml
count "sso none: neither setting"                     0 'name: "(FRONTEND_SILENT_LOGIN_ENABLED|SESSION_ENGINE)"' --show-only templates/backend_deployment.yaml
# the back-channel logout compares the iss of the logout token with OIDC_OP_URL, exactly (django-lasuite)
count "logout keycloak: OIDC_OP_URL is set"            1 'name: "OIDC_OP_URL"' "${oidc[@]}"
count "logout keycloak: OIDC_OP_URL is the issuer"     1 'value: "https://kc.example.com/realms/drive"$' "${oidc[@]}"
count "logout keycloak: a trailing slash is dropped"   1 'value: "https://kc.example.com/realms/drive"$' "${oidc[@]}" --set oidc.issuer=https://kc.example.com/realms/drive/
count "logout keycloak: not the internal issuer"       1 'value: "https://kc.example.com/realms/drive"$' "${oidc[@]}" --set oidc.internalIssuer=http://kc:8080/realms/drive
count "logout keycloak: a backend envVar wins"         1 'value: "https://other.example.com/realms/x"' "${oidc[@]}" --set backend.envVars.OIDC_OP_URL=https://other.example.com/realms/x
count "logout keycloak: and the issuer is not rendered" 0 'value: "https://kc.example.com/realms/drive"$' "${oidc[@]}" --set backend.envVars.OIDC_OP_URL=https://other.example.com/realms/x
count "logout proconnect: no OIDC_OP_URL"              0 'name: "OIDC_OP_URL"' --set oidc.preset=proconnect --set oidc.issuer=https://pc.example.com --show-only templates/backend_deployment.yaml
count "logout none: no OIDC_OP_URL"                    0 'name: "OIDC_OP_URL"' --show-only templates/backend_deployment.yaml
# the clearsessions CronJob (WP-0013 C4): only when the sessions are in the database (the four default cronjobs of the chart stay)
cs=(--show-only templates/backend_cronjob_list.yaml)
kc=(--set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive)
count "clearsessions: a CronJob with the keycloak preset"   5 '^    kind: CronJob$' "${kc[@]}" "${cs[@]}"
count "clearsessions: it runs manage.py clearsessions"      1 '^ +- clearsessions$' "${kc[@]}" "${cs[@]}"
count "clearsessions: default schedule"                     1 'schedule: "17 3 \* \* \*"' "${kc[@]}" "${cs[@]}"
count "clearsessions: schedule value"                       1 'schedule: "5 1 \* \* \*"' "${kc[@]}" "${cs[@]}" --set backend.clearSessions.schedule="5 1 * * *"
count "clearsessions: none with cache sessions"             0 '^ +- clearsessions$' "${kc[@]}" --set oidc.sessionEngine=core.authentication.sessions
count "clearsessions: none when turned off"                 0 '^ +- clearsessions$' "${kc[@]}" --set backend.clearSessions.enabled=false
count "clearsessions: none without the preset"              0 '^ +- clearsessions$'
count "clearsessions: an envVar engine in the database"     1 '^ +- clearsessions$' --set backend.envVars.SESSION_ENGINE=django.contrib.sessions.backends.db "${cs[@]}"
count "clearsessions: an envVar engine in the cache wins over the preset" 0 '^ +- clearsessions$' "${kc[@]}" --set backend.envVars.SESSION_ENGINE=core.authentication.sessions
count "oidc proconnect: acr_values"               1 'eidas1' --set oidc.preset=proconnect --set oidc.issuer=https://pc.example.com --show-only templates/backend_deployment.yaml
count "oidc: a backend envVar wins over the preset" 1 'name: "OIDC_RP_SCOPES"' "${oidc[@]}" --set backend.envVars.OIDC_RP_SCOPES=custom
count "oidc: client credentials from the Secret"  2 'name: app-oidc$' "${oidc[@]}" --set oidc.existingSecret=app-oidc
count "oidc: also in the workers, beat, jobs and cronjobs (and the clearsessions CronJob of the keycloak preset)" 11 'name: "OIDC_RP_CLIENT_ID"' --set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive --set oidc.clientId=drive --set backend.envVars.DJANGO_SUPERUSER_EMAIL=a@b.c
if helm template d "$chart" --set oidc.preset=keycloak >/dev/null 2>&1; then ko "oidc preset without issuer must fail"; else ok "oidc preset without issuer fails"; fi
if helm template d "$chart" --set oidc.preset=nope --set oidc.issuer=x >/dev/null 2>&1; then ko "unknown oidc preset must fail"; else ok "unknown oidc preset fails"; fi
# gunicorn needs a writable HOME under an arbitrary UID
count "home: HOME=/tmp for the backend with openshift"  1 'name: HOME$' --set openshift=true --show-only templates/backend_deployment.yaml
count "home: nothing without openshift"                 0 'name: HOME$' --set openshift=false --show-only templates/backend_deployment.yaml
count "home: an explicit HOME wins"                     1 'name: "?HOME"?$' --set openshift=true --set backend.envVars.HOME=/data --show-only templates/backend_deployment.yaml
# a `secret` extra volume reaches every pod spec that mounts the extra volumes (it fell into the final `emptyDir: {}` in all of them)
verdict=$(helm template d "$chart" "${job_values[@]}" \
  --set-json 'backend.extraVolumes=[{"name":"ca","secret":{"secretName":"my-ca"}}]' \
  --set-json 'frontend.extraVolumes=[{"name":"ca","secret":{"secretName":"my-ca"}}]' \
  --set-json 'backend.cronjobs=[{"name":"c","schedule":"0 0 * * *","command":["true"]}]' 2>/dev/null | python3 -c '
import sys, yaml
bad, seen = [], 0
def pods(d):
    if d.get("kind") in ("Deployment", "Job"): yield d["metadata"]["name"], d["spec"]["template"]["spec"]
    if d.get("kind") == "CronJob": yield d["metadata"]["name"], d["spec"]["jobTemplate"]["spec"]["template"]["spec"]
    if d.get("kind") == "CronJobList":
        for i in d["items"]: yield from pods(i)
for d in yaml.safe_load_all(sys.stdin):
    for name, spec in pods(d or {}):
        for v in spec.get("volumes") or []:
            if v["name"] == "ca":
                seen += 1
                if v.get("secret", {}).get("secretName") != "my-ca": bad.append(name)
print(seen, "; ".join(bad) or "none")
' 2>&1)
set -- $verdict
if [ "${2:-}" = "none" ] && [ "${1:-0}" -ge 9 ]; then ok "volumes: a secret extra volume is a secret in all $1 pod specs"; else ko "volumes: $verdict"; fi
# CronJob names: at most 52 characters (the limit of a CronJob name), unique, and kept as they are when they fit
longrelease=ctl-drive-release-name-for-the-length-test
cronnames() { helm template "$1" "$chart" "${@:2}" | python3 -c '
import sys, yaml
for d in yaml.safe_load_all(sys.stdin):
    if not d: continue
    for i in (d["items"] if d.get("kind") == "CronJobList" else [d]):
        if i.get("kind") == "CronJob": print(i["metadata"]["name"])
'; }
cronargs=(--set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive)   # the four default cronjobs and clearsessions
names=$(cronnames "$longrelease" "${cronargs[@]}"); n=$(grep -c . <<<"$names"); u=$(sort -u <<<"$names" | grep -c .)
longest=$(awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }' <<<"$names")
if [ "$n" -ge 5 ] && [ "$n" = "$u" ] && [ "$longest" -le 52 ]; then ok "cronjob names: $n of a long release are unique and at most 52 characters (longest $longest)"
else ko "cronjob names: $n names, $u unique, longest $longest"; fi
if cronnames drive "${cronargs[@]}" | grep -qx 'drive-backend-reschedule-processing-malware-analysis'; then ok "cronjob names: a name of exactly 52 characters is kept (drive-backend-reschedule-processing-malware-analysis)"
else ko "cronjob names: drive-backend-reschedule-processing-malware-analysis is not rendered as it is with the release drive"; fi
# malware detection through a file-scanner: off by default (the Dummy backend of the app); when on, the settings and the key come from ONE Secret and one JSON variable refers to them by `$(VAR)`
fs=(--set malwareDetection.fileScanner.enabled=true --set malwareDetection.fileScanner.existingSecret=drive-apps --set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive)
count "malware: nothing by default (the Dummy backend stays)"        0 'MALWARE_DETECTION' --set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/drive
if out=$(helm template d "$chart" --set malwareDetection.fileScanner.enabled=true 2>&1); then ko "malware: the Secret is required (rendered)"; elif grep -q "malwareDetection.fileScanner.existingSecret is required" <<<"$out"; then ok "malware: the Secret is required when it is on"; else ko "malware: the Secret ($out)"; fi
oidcpods=$(helm template d "$chart" "${fs[@]}" | grep -c 'name: "OIDC_OP_URL"')
count "malware: the same pods get it as the OIDC settings"             "$oidcpods" 'name: "MALWARE_DETECTION_PARAMETERS"' "${fs[@]}"
count "malware: the backend is the FileScannerBackend"                  "$oidcpods" 'value: "lasuite.malware_detection.backends.filescanner.FileScannerBackend"' "${fs[@]}"
count "malware: the reschedule delay is short (0.25 day)"               "$oidcpods" 'value: "0.25"' "${fs[@]}"
count "malware: the webhook is exempt from the https redirect (same pods)"  "$oidcpods" 'value: "\^api/v1\\\\\.0/webhooks/malware/"' "${fs[@]}"
count "malware: no redirect exemption by default"                      0 'SECURE_REDIRECT_EXEMPT' --set oidc.preset=keycloak --set oidc.issuer=https://kc.example.com/realms/x
count "malware: an exemption of backend.envVars wins"                   0 'webhooks/malware/"' "${fs[@]}" --set 'backend.envVars.SECURE_REDIRECT_EXEMPT=^custom/'
count "malware: a backend of backend.envVars wins"                      0 'FileScannerBackend' "${fs[@]}" --set backend.envVars.MALWARE_DETECTION_BACKEND=lasuite.malware_detection.backends.dummy.DummyBackend
count "malware: a plain value replaces the Secret key (URL, issuer, webhook)" 3 'value: "(http://fs.ns.svc|drive|http://drive-backend.ns.svc)"' "${fs[@]}" --set malwareDetection.fileScanner.baseUrl=http://fs.ns.svc --set malwareDetection.fileScanner.jwtIssuer=drive --set malwareDetection.fileScanner.webhookBaseUrl=http://drive-backend.ns.svc --show-only templates/backend_deployment.yaml
if python3 - "$chart" "${fs[@]}" <<'PYEOF'
import json, subprocess, sys, yaml
args = ["helm", "template", "d", sys.argv[1]] + sys.argv[2:]
docs = [d for d in yaml.safe_load_all(subprocess.check_output(args, text=True)) if d]
def pods(d):
    if d["kind"] == "CronJobList":
        for i in d["items"]: yield i["metadata"]["name"], i["spec"]["jobTemplate"]["spec"]["template"]["spec"]
    elif d["kind"] in ("Deployment", "Job"): yield d["metadata"]["name"], d["spec"]["template"]["spec"]
want = {"URL": "fileScannerURL", "ISSUER": "fileScannerIssuer", "WEBHOOK_URL": "fileScannerWebhookURL", "PRIVATE_KEY": "fileScannerPrivateKey"}
seen, errs = 0, []
for d in docs:
    for name, spec in pods(d):
        for c in (spec.get("containers") or []):
            env = c.get("env") or []
            names = [e["name"] for e in env]
            if "MALWARE_DETECTION_PARAMETERS" not in names: continue
            seen += 1
            par = names.index("MALWARE_DETECTION_PARAMETERS")
            for k, key in want.items():
                var = "MALWARE_DETECTION_FILESCANNER_" + k
                if var not in names or names.index(var) > par: errs.append(name + ": " + var + " missing or after the JSON"); continue
                if env[names.index(var)].get("valueFrom", {}).get("secretKeyRef") != {"name": "drive-apps", "key": key}: errs.append(name + ": " + var + " is not the Secret key")
            p = json.loads(env[par]["value"])
            for field, var in (("base_url", "URL"), ("jwt_issuer", "ISSUER"), ("jwt_private_key", "PRIVATE_KEY")):
                if p[field] != "$(MALWARE_DETECTION_FILESCANNER_%s)" % var: errs.append(name + ": " + field + " not by reference")
            if p["webhook_base_url"] != "$(MALWARE_DETECTION_FILESCANNER_WEBHOOK_URL)/api/v1.0/webhooks/malware": errs.append(name + ": webhook_base_url")
            if p["callback_path"] != "core.malware_detection.malware_detection_callback": errs.append(name + ": callback_path")
            if env[names.index("SECURE_REDIRECT_EXEMPT")].get("value") != r"^api/v1\.0/webhooks/malware/": errs.append(name + ": redirect exemption")
if seen < 8 or errs: print(seen, "; ".join(errs)); sys.exit(1)
PYEOF
then ok "malware: every setting is read from the Secret before the JSON that uses it, and no key is a value"; else ko "malware: settings, references and order"; fi
# auto follows the cluster
count "auto: Ingress without the Route API"    2 '^kind: Ingress$' --set openshift=auto "${hosts[@]}"
count "auto: Routes with the Route API"        5 '^kind: Route$'   --set openshift=auto --api-versions route.openshift.io/v1 "${hosts[@]}"
if diff <(helm template d "$chart" --set openshift=false "${hosts[@]}") <(helm template d "$chart" "${hosts[@]}") >/dev/null; then
  ok "auto without the Route API renders the same as false"; else ko "auto differs from false"; fi
exit $fail
