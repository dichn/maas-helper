#!/usr/bin/env bash
# Prints which safety check NeMo Guardrails is configured with (LLM self-check or Llama Guard) and its
# rails, read from the <name>-config ConfigMap that the NeMo pod runs.
# With --mode, prints one line for scripts instead: "llama-guard <model> <url>", "self-check", "none"
# or "unknown" (no ConfigMap). Fails (exit 1) when the ConfigMap can't be read for another reason
# (login, API, permissions) or names Llama Guard without a model or URL, so callers never guess.
# Usage: rails-status.sh <namespace> <nemo-name> [--mode]
set -euo pipefail

NS="$1" NAME="$2" MODE="${3:-}"
fail() { echo "❌ $*" >&2; exit 1; }

if ! cfg=$(oc get configmap "$NAME-config" -n "$NS" -o jsonpath='{.data.config\.yaml}' 2>&1); then
    [[ "$cfg" == *NotFound* || "$cfg" == *"not found"* ]] \
        || fail "Could not read ConfigMap $NS/$NAME-config: $cfg"
    [[ "$MODE" == --mode ]] && echo unknown || echo "Safety check: unknown (no ConfigMap $NS/$NAME-config; run make deploy)"
    exit 0
fi

# flows DIR: the rails.<DIR>.flows list, comma separated (only rails.input/output sit at 2 spaces)
flows() { awk -v d="$1" '/^[^ ]/ {r = ($0 == "rails:")} r && /^  [a-z]/ {s = $1} r && s == d":" && /^      - / {sub(/^      - /, ""); printf "%s%s", n++ ? ", " : "", $0}' <<<"$cfg"; }
# model TYPE KEY: KEY (model or base_url) of the models entry with that type
model() { awk -v t="$1" -v k="$2" '/^  - type:/ {m = ($3 == t)} m && $1 == k":" {gsub(/"/, "", $2); print $2; exit}' <<<"$cfg"; }

in=$(flows input) out=$(flows output)
if [[ "$MODE" == --mode ]]; then
    case "$in, $out" in
    *"llama guard check"*)
        lg_model=$(model llama_guard model) lg_url=$(model llama_guard base_url)
        [[ -n "$lg_model" && -n "$lg_url" ]] \
            || fail "ConfigMap $NS/$NAME-config uses Llama Guard rails, but its llama_guard model entry lacks model or base_url"
        echo "llama-guard $lg_model $lg_url" ;;
    *"self check"*) echo self-check ;;
    *) echo none ;;
    esac
    exit 0
fi
if [[ "$in, $out" == *"llama guard check"* ]]; then
    echo "Safety check: Llama Guard ($(model llama_guard model) at $(model llama_guard base_url))"
elif [[ "$in, $out" == *"self check"* ]]; then
    echo "Safety check: LLM self-check (by the MaaS model $(model main model))"
else
    echo "Safety check: none (only: ${in:-no input rails})"
fi
echo "  input rails:  ${in:-none}"
echo "  output rails: ${out:-none}"
