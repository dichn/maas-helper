#!/usr/bin/env bash
# Manages the MaaS API key NeMo Guardrails uses to call MaaS, stored in a Secret
# (data: token, id; annotation maas-helper/subscription). Keys are minted with your OpenShift token.
# Usage: api-key.sh ensure <ns> <secret> <maas-hostname> <subscription> <ttl>   # prints "minted" or "kept"
#        api-key.sh revoke <ns> <secret> <maas-hostname>
set -euo pipefail

CMD="$1" NS="$2" SECRET="$3" HOST="https://$4"
OC_TOKEN=$(oc whoami -t 2>/dev/null) || { echo "❌ Needs a token login (oc login), not a certificate kubeconfig" >&2; exit 1; }

revoke() {
    local id
    id=$(oc get secret "$SECRET" -n "$NS" -o jsonpath='{.data.id}' 2>/dev/null | base64 -d) || true
    [[ -n "$id" ]] || return 0
    curl -sk -o /dev/null -X DELETE "$HOST/maas-api/v1/api-keys/$id" -H "Authorization: Bearer $OC_TOKEN"
    echo "   revoked MaaS API key $id" >&2
}

case "$CMD" in
ensure)
    SUBSCRIPTION="$5" TTL="$6"
    current=$(oc get secret "$SECRET" -n "$NS" -o jsonpath='{.metadata.annotations.maas-helper/subscription}' 2>/dev/null || true)
    [[ "$current" == "$SUBSCRIPTION" ]] && { echo kept; exit 0; }
    revoke
    resp=$(curl -sk -X POST "$HOST/maas-api/v1/api-keys" -H "Authorization: Bearer $OC_TOKEN" -H "Content-Type: application/json" \
        -d "$(jq -n --arg n "$SECRET" --arg t "$TTL" --arg s "$SUBSCRIPTION" '{name:$n, expiresIn:$t, subscription:$s}')")
    key=$(jq -r '.key // empty' <<<"$resp" 2>/dev/null || true)
    [[ -n "$key" ]] || { echo "❌ Could not create a MaaS API key for subscription $SUBSCRIPTION: $resp" >&2; exit 1; }
    oc create secret generic "$SECRET" -n "$NS" --from-literal=token="$key" --from-literal=id="$(jq -r .id <<<"$resp")" \
        --dry-run=client -o yaml | oc annotate -f - --local -o yaml maas-helper/subscription="$SUBSCRIPTION" | oc apply -f - >&2
    echo minted ;;
revoke)
    revoke ;;
esac
