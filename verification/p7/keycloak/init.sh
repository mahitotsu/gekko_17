#!/bin/bash
# P7: realm の取り込みのあとに、交換先ごとの client scope（Audience mapper）を足す。
# ws-alice は run トークン（aud=llm-gateway、mcp-gateway）を、mcp-gateway は上流向けの token（aud=sample-mcp）を交換で得る。
# realm の JSON に clientScopes を書くと、標準の client scope（basic、profile など）が作られなくなるため、ここで足す。
# 何度実行してもよい（既にあれば何もしない）。
set -euo pipefail
K=/opt/keycloak/bin/kcadm.sh
$K config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" >/dev/null
add_scope() {   # $1=交換する client、$2=交換先の audience
  local cid aud=$2 name="$2-aud" id=""
  cid=$($K get clients -r p4 -q clientId="$1" --fields id --format csv --noquotes)
  while IFS=, read -r sid sname; do [ "$sname" = "$name" ] && id=$sid; done < <($K get client-scopes -r p4 --fields id,name --format csv --noquotes)
  if [ -z "$id" ]; then
    id=$($K create client-scopes -r p4 -i -s name="$name" -s protocol=openid-connect \
          -s 'attributes."include.in.token.scope"=true' -s 'attributes."display.on.consent.screen"=false')
    $K create "client-scopes/$id/protocol-mappers/models" -r p4 -s name="aud-$aud" -s protocol=openid-connect \
      -s protocolMapper=oidc-audience-mapper \
      -s "config.\"included.client.audience\"=$aud" -s 'config."access.token.claim"=true' \
      -s 'config."id.token.claim"=false' -s 'config."introspection.token.claim"=true' >/dev/null
  fi
  $K update "clients/$cid/optional-client-scopes/$id" -r p4 >/dev/null
  echo "client scope $name: optional for $1"
}
add_scope ws-alice llm-gateway
add_scope ws-alice mcp-gateway
add_scope mcp-gateway sample-mcp
