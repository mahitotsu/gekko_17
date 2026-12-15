#!/bin/bash
# realm p4 の取り込みのあとに、交換先ごとの client scope（Audience mapper）を足す。
# realm の JSON に clientScopes を書くと、標準の client scope（basic、profile など）が作られなくなるため、ここで足す。
# 何度実行してもよい（既にあれば何もしない）。
set -euo pipefail
K=/opt/keycloak/bin/kcadm.sh
$K config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
WS=$($K get clients -r p4 -q clientId=ws-alice --fields id --format csv --noquotes)
for aud in sample-mcp other-api; do
  name="$aud-aud"
  id=""
  while IFS=, read -r sid sname; do [ "$sname" = "$name" ] && id=$sid; done < <($K get client-scopes -r p4 --fields id,name --format csv --noquotes)
  if [ -z "$id" ]; then
    id=$($K create client-scopes -r p4 -i -s name="$name" -s protocol=openid-connect \
          -s 'attributes."include.in.token.scope"=true' -s 'attributes."display.on.consent.screen"=false')
    $K create "client-scopes/$id/protocol-mappers/models" -r p4 -s name="aud-$aud" -s protocol=openid-connect \
      -s protocolMapper=oidc-audience-mapper \
      -s "config.\"included.client.audience\"=$aud" -s 'config."access.token.claim"=true' \
      -s 'config."id.token.claim"=false' -s 'config."introspection.token.claim"=true' >/dev/null
  fi
  $K update "clients/$WS/optional-client-scopes/$id" -r p4 >/dev/null
  echo "client scope $name: optional for ws-alice"
done
