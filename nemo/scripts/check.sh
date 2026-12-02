#!/usr/bin/env bash
# Checks what 'make deploy' needs; changes nothing:
#   local tools, a token login, TrustyAI (NemoGuardrails CRD), MaaS reachable, the model and its subscription.
# Usage: check.sh <maas-hostname> <model> <subscription> [maas-namespace]
set -euo pipefail

HOST="$1" MODEL="$2" SUBSCRIPTION="$3" MAAS_NS="${4:-models-as-a-service}"

fail() { echo "❌ $*"; exit 1; }

# 1. Tools the Makefile and scripts run on this machine
for t in oc curl jq envsubst; do
    command -v "$t" >/dev/null || fail "$t not found on this machine"
done
echo "✅ oc, curl, jq, envsubst available"

# 2. MaaS API keys are minted with your OpenShift token
oc whoami -t >/dev/null 2>&1 \
    || fail "Needs a token login (oc login), not a certificate kubeconfig: MaaS API keys are minted with your token"
echo "✅ Logged in as $(oc whoami) with a token"

# 3. TrustyAI runs the NemoGuardrails operator
DSC=$(oc get datasciencecluster -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
[[ -n "$DSC" ]] || fail "No DataScienceCluster found"
[[ "$(oc get datasciencecluster "$DSC" -o jsonpath='{.spec.components.trustyai.managementState}')" == "Managed" ]] \
    || fail "Set spec.components.trustyai.managementState to Managed in DataScienceCluster/$DSC"
# Managed is only the request; the component's Ready condition says it is installed
READY=$(oc get datasciencecluster "$DSC" -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}' | grep -i '^trustyai[a-z]*ready=' || true)
[[ -z "$READY" || "$READY" == *=True ]] \
    || fail "TrustyAI is Managed but not ready ($READY); see: oc get datasciencecluster $DSC -o jsonpath='{.status.conditions}'"
oc get crd nemoguardrails.trustyai.opendatahub.io >/dev/null 2>&1 \
    || fail "No NemoGuardrails CRD: TrustyAI hasn't installed it yet, or this RHOAI version has no NeMo Guardrails"
echo "✅ TrustyAI ready, NemoGuardrails CRD installed"

# 4. NeMo calls the model through the MaaS gateway
code=$(curl -sk -o /dev/null -w '%{http_code}' "https://$HOST/maas-api/health")
[[ "$code" == 200 || "$code" == 401 ]] || fail "MaaS is not reachable at https://$HOST (HTTP $code; run make enable-maas in ..)"
echo "✅ MaaS is up at https://$HOST"

# 5. The model is published, and the subscription the API key is bound to covers it
oc get maassubscription "$SUBSCRIPTION" -n "$MAAS_NS" >/dev/null 2>&1 \
    || fail "No MaaSSubscription $SUBSCRIPTION in $MAAS_NS (set SUBSCRIPTION; for the default: oc apply -f ../yaml/sample/qwen3-0.6b-large-subscription.yaml)"
if [[ "$MODEL" =~ ^publishers/([^/]+)/models/([^/]+)$ ]]; then
    MODEL_NS=${BASH_REMATCH[1]} MODEL_NAME=${BASH_REMATCH[2]}
    phase=$(oc get maasmodelref "$MODEL_NAME" -n "$MODEL_NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    [[ "$phase" == "Ready" ]] \
        || fail "MaaSModelRef $MODEL_NS/$MODEL_NAME is ${phase:-missing} (for the sample model: make -C .. deploy-sample-model)"
    echo "✅ MaaS model $MODEL Ready"
    oc get maassubscription "$SUBSCRIPTION" -n "$MAAS_NS" -o jsonpath='{range .spec.modelRefs[*]}{.namespace}/{.name}{"\n"}{end}' \
        | grep -qx "$MODEL_NS/$MODEL_NAME" || fail "MaaSSubscription $SUBSCRIPTION doesn't include $MODEL_NS/$MODEL_NAME"
    echo "✅ MaaSSubscription $SUBSCRIPTION covers it"
else
    echo "✅ MaaSSubscription $SUBSCRIPTION exists"
    echo "ℹ️  MODEL '$MODEL' isn't publishers/<namespace>/models/<name>; model not checked"
fi
