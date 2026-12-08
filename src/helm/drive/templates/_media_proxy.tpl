{{/*
nginx.conf of the media proxy (media_proxy.yaml): the probe on :8080, and for `/media/preview/` and `/media/` an `auth_request` to the backend, then the
object storage with the S3 signature headers the backend returned. Same logic as the Docs chart and as the Compose nginx of the project, with Drive's
two locations (both map to the same object key), the Content-Disposition relayed from the backend and the security headers of
`ingressMedia.securityHeaders` and `ingressMediaPreview.securityHeaders`.
Requires top level scope
*/}}
{{- define "drive.mediaProxy.nginxConf" -}}
{{- $bucket := required "mediaProxy.s3.bucket is required when the media proxy is on" .Values.mediaProxy.s3.bucket -}}
{{- $s3 := .Values.mediaProxy.s3 -}}
{{- $s3Host := $s3.host | default .Values.serviceMedia.host -}}
{{- $s3Address := $s3.address | default $s3Host -}}
{{- $s3Port := $s3.port | default .Values.serviceMedia.port | toString -}}
{{- $virtual := eq (toString $s3.addressing) "virtual" -}}
{{- $s3Default := or (and (eq $s3.scheme "https") (eq $s3Port "443")) (and (eq $s3.scheme "http") (eq $s3Port "80")) -}}
{{- /* with virtual-host addressing the bucket is part of the host the backend signs for, and of the host connected to */ -}}
{{- $signedHost := ternary (printf "%s.%s" $bucket $s3Host) $s3Host $virtual -}}
{{- $connectHost := ternary (printf "%s.%s" $bucket $s3Address) $s3Address $virtual -}}
{{- $hostHeader := ternary $signedHost (printf "%s:%s" $signedHost $s3Port) $s3Default -}}
{{- $keyPath := ternary "/$key" (printf "/%s/$key" $bucket) $virtual -}}
worker_processes auto;
pid /tmp/nginx.pid;
error_log /dev/stderr warn;
events { worker_connections 1024; }
http {
  default_type application/octet-stream;
  access_log /dev/stdout;
  client_body_temp_path /tmp/client_temp;
  proxy_temp_path /tmp/proxy_temp;
  fastcgi_temp_path /tmp/fastcgi_temp;
  uwsgi_temp_path /tmp/uwsgi_temp;
  scgi_temp_path /tmp/scgi_temp;
  # resolver.conf is written at start from /etc/resolv.conf: the object storage may be an external name
  # whose addresses change, so it is resolved on every use rather than once at start-up
  include /tmp/resolver.conf;
  server {
    listen 8080;
    server_name _;

    location = /__lbheartbeat__ { access_log off; return 200 "ok"; }
{{- range $location := list (dict "name" "preview" "prefix" "/media/preview/" "headers" .Values.ingressMediaPreview.securityHeaders) (dict "name" "media" "prefix" "/media/" "headers" .Values.ingressMedia.securityHeaders) }}

    location ~ ^{{ $location.prefix }}(?<key>.+)$ {
      auth_request /media-auth;
      auth_request_set $authHeader $upstream_http_authorization;
      auth_request_set $authDate $upstream_http_x_amz_date;
      auth_request_set $authContentSha256 $upstream_http_x_amz_content_sha256;
      proxy_set_header Authorization $authHeader;
      proxy_set_header X-Amz-Date $authDate;
      proxy_set_header X-Amz-Content-SHA256 $authContentSha256;
      # the host the backend signed for; it can differ from the address connected to
      proxy_set_header Host {{ $hostHeader }};
      # nothing of the browser request goes to the storage
      proxy_set_header Cookie "";
      proxy_set_header Range $http_range;
      proxy_ssl_server_name on;
      set $s3 "{{ $s3.scheme }}://{{ $connectHost }}:{{ $s3Port }}";
      rewrite ^ {{ $keyPath }} break;
      proxy_pass $s3;
{{- include "drive.mediaProxy.headers" (dict "headers" $location.headers) }}
    }
{{- end }}

    location = /media-auth {
      internal;
      proxy_pass http://{{ include "drive.backend.fullname" . }}:{{ .Values.backend.service.port }}{{ .Values.mediaProxy.authPath }};
      proxy_pass_request_body off;
      proxy_set_header Content-Length "";
      # the backend checks the Host against ALLOWED_HOSTS and decides on the original URL (read from X-Original-URL)
      proxy_set_header Host $http_host;
      proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
      proxy_set_header X-Original-URL $request_uri;
      proxy_set_header X-Original-Method $request_method;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
  }
}
{{- end }}
