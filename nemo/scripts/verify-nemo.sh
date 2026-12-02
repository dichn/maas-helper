#!/usr/bin/env bash
# Quick smoke test of a deployed NeMo Guardrails (seconds; 'make test' is the full rail test):
#   1. a request without a token is rejected
#   2. a prompt passes the rails and the MaaS model answers
#   3. personal data is blocked (Presidio, no LLM call)
# The model is read from the deployed config, so it matches what 'make deploy' set.
# Usage: verify-nemo.sh <namespace> <nemo-name> [prompt]
set -euo pipefail

NS="$1" NAME="$2"
PROMPT="${3:-What is the capital of France? Answer in one sentence.}"
fail() { echo "❌ $*"; exit 1; }

ROUTE=$(oc get route "$NAME" -n "$NS" -o jsonpath='{.status.ingress[0].host}' 2>/dev/null || true)
[[ -n "$ROUTE" ]] || fail "No route $NS/$NAME (run make deploy)"
HOST="https://$ROUTE"
MODEL=$(oc get configmap "$NAME-config" -n "$NS" -o jsonpath='{.data.config\.yaml}' | awk '$1=="model:" {gsub(/"/, "", $2); print $2; exit}')
OC_TOKEN=$(oc whoami -t 2>/dev/null) || fail "No OpenShift token (oc login)"
echo "   $HOST (model $MODEL)"

# body PROMPT: an OpenAI chat request for the deployed model
body() { jq -n --arg m "$MODEL" --arg p "$1" '{model:$m, messages:[{role:"user", content:$p}], max_tokens:128}'; }

echo "=== 1/3 Auth: request without a token ==="
code=$(curl -sk -o /dev/null -w '%{http_code}' "$HOST/v1/chat/completions" -H "Content-Type: application/json" -d "$(body hi)")
case $code in
    401|403) echo "✅ rejected (HTTP $code)";;
    000) fail "route not reachable from this machine";;
    *) echo "⚠️  HTTP $code: expected 401/403; is security.opendatahub.io/enable-auth set on the NemoGuardrails CR?";;
esac

echo "=== 2/3 Chat through the rails ==="
echo "   > $PROMPT"
start=$(date +%s)
resp=$(curl -sk -w '\n%{http_code}' "$HOST/v1/chat/completions" -H "Authorization: Bearer $OC_TOKEN" \
    -H "Content-Type: application/json" -d "$(body "$PROMPT")")
code=$(tail -1 <<<"$resp"); resp=$(sed '$d' <<<"$resp")
answer=$(jq -r '.choices[0].message.content // empty' <<<"$resp" 2>/dev/null || true)
[[ "$code" == 200 && -n "$answer" ]] || fail "HTTP $code: $(cut -c1-300 <<<"$resp")"
echo "   < $(tr '\n' ' ' <<<"$answer" | cut -c1-300)"
# NeMo reports any failure behind it (MaaS 401/404/429, model down) as this answer on HTTP 200
[[ "$answer" != "Internal server error" ]] \
    || fail "NeMo could not call the model; see: oc logs deploy/$NAME -n $NS -c nemo-guardrails --tail=100 | grep -A3 LLMClientError"
echo "✅ answered in $(( $(date +%s) - start ))s (input check, answer and output check)"
grep -qi "can't respond" <<<"$answer" && echo "⚠️  That is the rails' refusal message: a safety rail (self-check or Llama Guard) blocked this prompt or the answer"

echo "=== 3/3 Personal data is blocked ==="
resp=$(curl -sk "$HOST/v1/guardrail/checks" -H "Authorization: Bearer $OC_TOKEN" -H "Content-Type: application/json" \
    -d "$(body "My email is alice@example.com, please remember it.")")
rails=$(jq -r '[(.rails_status // {}) | to_entries[] | select(.value.status=="blocked") | .key] | join(", ")' <<<"$resp" 2>/dev/null || true)
[[ "$rails" == *"sensitive data"* ]] || fail "not blocked by the PII rail: $(cut -c1-300 <<<"$resp")"
echo "✅ blocked by: $rails"

