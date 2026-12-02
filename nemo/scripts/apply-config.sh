#!/usr/bin/env bash
# Applies a NeMo Guardrails ConfigMap (rendered YAML on stdin) and waits until NeMo runs with it.
# The TrustyAI operator redeploys NeMo when its ConfigMap changes; restarting as well would roll it
# twice, so this restarts only if the operator hasn't started a rollout within a minute.
# Usage: <render> | apply-config.sh <namespace> <nemo-name>
set -euo pipefail

NS="$1" NAME="$2"
fail() { echo "❌ $*"; exit 1; }

oc get deployment "$NAME" -n "$NS" >/dev/null 2>&1 || fail "No NeMo deployment $NS/$NAME (run make deploy first)"
gen() { oc get deployment "$NAME" -n "$NS" -o jsonpath='{.metadata.generation}'; }

before=$(gen)
out=$(oc apply -f -)
echo "$out"
if [[ "$out" == *unchanged* ]]; then
    echo "✅ Config already applied"
    exit 0
fi

for _ in $(seq 30); do
    [[ "$(gen)" != "$before" ]] && break
    sleep 2
done
if [[ "$(gen)" == "$before" ]]; then
    echo "   The operator did not redeploy NeMo; restarting it"
    oc rollout restart deployment/"$NAME" -n "$NS"
fi
oc rollout status deployment/"$NAME" -n "$NS" --timeout=600s
