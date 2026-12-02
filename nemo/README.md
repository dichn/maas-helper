# NeMo Guardrails in front of MaaS

Puts NeMo Guardrails (RHOAI TrustyAI) before a MaaS model, so every request is checked on the way in and every answer on the way out:

```
client --OpenShift token--> NeMo Guardrails route --MaaS API key--> https://maas.<apps-domain>/v1 --> model
         input rails: Presidio PII, LLM self-check          (auth, token quota)
         output rails: LLM self-check
```

NeMo uses its own MaaS API key (bound to `SUBSCRIPTION`), so MaaS still enforces auth and token limits. Clients authenticate to NeMo with an OpenShift token that has view access to `NEMO_NS`.

## Usage

Prerequisites: MaaS enabled (`make enable-maas` in `..`), a model published to MaaS (for example `make deploy-sample-model`), the subscription for NeMo's API key (`oc apply -f ../yaml/sample/qwen3-0.6b-large-subscription.yaml` for the default), and `trustyai` set to `Managed` in the DataScienceCluster.

```bash
make check     # tools, token login, TrustyAI ready, MaaS reachable, MODEL Ready and in SUBSCRIPTION (read-only)
make deploy    # namespace, MaaS API key secret, CA bundle, rails config, NemoGuardrails CR (idempotent)
make verify    # seconds: auth enforced, one answer through the rails, PII blocked; PROMPT="..." for your own question
make test      # safe question answered via MaaS; PII and harmful requests blocked
make llama-guard-check    # Llama Guard serving reachable from the cluster and classifying (read-only)
make llama-guard-enable   # rails use Llama Guard instead of LLM self-check (see below)
make llama-guard-disable  # back to LLM self-check
make status    # NeMo objects, and whether the rails use LLM self-check or Llama Guard
make delete    # also revokes NeMo's MaaS API key
```

Run it logged in with a token (`oc login`); a certificate kubeconfig can't mint MaaS API keys.

| Variable | Default | Meaning |
| :--- | :--- | :--- |
| `NEMO_NS` | `nemo-guardrails` | Namespace for NeMo Guardrails |
| `NEMO_NAME` | `nemo-maas` | Name of the CR, Deployment, Service and Route |
| `MODEL` | `publishers/maas-demo/models/qwen3-0-6b` | MaaS model id (from `/maas-api/v1/models`) |
| `SUBSCRIPTION` | `qwen3-0-6b-large` | MaaS subscription for NeMo's API key |
| `MAAS_NS` | `models-as-a-service` | Namespace of the MaaS subscriptions |
| `KEY_TTL` | `720h` | Lifetime of that API key; renew with `make delete deploy` |
| `LLAMA_GUARD_URL` | `http://llama-guard-4-12b-predictor.shared-models.svc:8080/v1` | OpenAI-compatible Llama Guard endpoint for `llama-guard-enable`, reached from the NeMo pod |
| `LLAMA_GUARD_MODEL` | `llama-guard-4-12b` | Model name that endpoint serves |

## What `deploy` creates

| Object | Why |
| :--- | :--- |
| Secret `<name>-maas-api-key` | MaaS API key (`scripts/api-key.sh`), passed to NeMo as `MAAS_API_KEY`. Minted once per `SUBSCRIPTION`; changing `SUBSCRIPTION` revokes the old key, mints a new one and restarts NeMo |
| ConfigMap `<name>-maas-ca` | OpenShift ingress CA, so NeMo trusts the MaaS `*.apps` certificate (`caBundleConfig`) |
| ConfigMap `<name>-config` (`yaml/config.yaml.tmpl`) | `config.yaml` (model, rails), `prompts.yml` (self-check prompts), `rails.co`. If NeMo already uses Llama Guard, `deploy` re-applies `yaml/config-llama-guard.yaml.tmpl` instead, with the deployed URL and model |
| NemoGuardrails `<name>` (`yaml/nemoguardrails.yaml.tmpl`) | TrustyAI creates the Deployment, Service and Route; changing the ConfigMap redeploys it |

## Llama Guard instead of self-check

`make llama-guard-enable` replaces the LLM self-check rails with Llama Guard, for example Llama-Guard-4-12B served by vLLM. The Llama Guard endpoint must already be running:

```
client --> NeMo --MaaS API key--> MaaS --> MODEL                    (answers)
             input:  Presidio PII, llama guard check input  --+
             output: llama guard check output  ---------------+--> LLAMA_GUARD_URL (in-cluster, no auth)
```

- `make llama-guard-check` (also run first by `llama-guard-enable`) checks from inside the cluster that `LLAMA_GUARD_URL/models` lists `LLAMA_GUARD_MODEL` and that it classifies a safe prompt `safe` and a harmful one `unsafe S<n>`. It runs in the NeMo pod (the path NeMo uses), or in a temporary `ubi-minimal` pod in `NEMO_NS` when NeMo is not deployed.
- `llama-guard-enable` then applies `yaml/config-llama-guard.yaml.tmpl` as `<name>-config` and waits for the operator to redeploy NeMo (`scripts/apply-config.sh`).
- Llama Guard replies `safe` or `unsafe` plus a category (`S1`-`S14`). Its chat template adds the categories, so the prompts send only the conversation. A blocked chat gets the same refusal as with self-check, but the rail is now `llama guard check input` / `llama guard check output` (`/v1/guardrail/checks`, `rails_status`).
- MaaS tokens are spent only on answers: Llama Guard is called directly, not through MaaS, so the self-check's ~1000 tokens per chat go away.
- A fresh `make deploy` uses self-check; enable Llama Guard afterwards. Re-running `make deploy` keeps Llama Guard, with the deployed `LLAMA_GUARD_URL` and `LLAMA_GUARD_MODEL`. Passing either on the command line points it elsewhere, after the same check as `llama-guard-check`. Only `make llama-guard-disable` switches back to self-check. Rails that are neither self-check nor Llama Guard (a hand-edited ConfigMap) are reset to self-check.
- So `make deploy` is safe for regenerating NeMo's MaaS API key while Llama Guard is on:
  - `make deploy SUBSCRIPTION=<other>`: revokes the old key, mints one for the new subscription and restarts NeMo.
  - Same subscription: `oc delete secret <name>-maas-api-key -n <ns>` then `make deploy`. The old key's id was in that Secret, so it can't be revoked and stays valid until its `KEY_TTL` ends; `make delete deploy` revokes it first.
- NeMo's logs label Llama Guard's prompts `self_check_input` / `self_check_output`. The action that runs (`Executing action llama_guard_check_input`) and its reply (`safe` / `unsafe S<n>`) show that it is Llama Guard.

## Calling it

```bash
NEMO=https://$(oc get route nemo-maas -n nemo-guardrails -o jsonpath='{.status.ingress[0].host}')
MODEL=publishers/maas-demo/models/qwen3-0-6b

# Chat with input and output rails applied
curl -sk $NEMO/v1/chat/completions -H "Authorization: Bearer $(oc whoami -t)" -H 'Content-Type: application/json' \
  -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"What is the capital of France?\"}]}"

# Check only (no answer generated): per-rail verdicts
curl -sk $NEMO/v1/guardrail/checks -H "Authorization: Bearer $(oc whoami -t)" -H 'Content-Type: application/json' \
  -d "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"My email is alice@example.com\"}]}" | jq '{status, rails_status}'
```

A blocked chat returns a refusal instead of calling the model ("I don't know the answer to that." for PII, "I'm sorry, I can't respond to that." for self-check or Llama Guard).

## Notes

- **Token usage**: self-check rails add two LLM calls per chat (input and output), roughly 1000 tokens with the default prompts. A small token limit (`qwen3-0-6b-sample` allows 1000/min) quickly returns HTTP 429 from MaaS, which NeMo reports as `Internal server error`, so NeMo's key defaults to `qwen3-0-6b-large` (1,000,000 tokens/24h, about 1000 guarded chats a day). That window is 24h: once it is used up, NeMo fails until it resets, and the quota is shared with every other key on that subscription.
- **Model quality**: self-check depends on the model following the Yes/No instructions. The 0.6B sample model blocks obvious harm but misses subtler jailbreaks; use a larger model in practice. `config.yaml` turns off Qwen3 thinking for NeMo's own calls (`chat_template_kwargs.enable_thinking: false`); remove it for other models.
- `/v1/chat/completions` on NeMo is not a transparent proxy: it may drop or change request parameters. For tool calling or full control, call MaaS directly and use `/v1/guardrail/checks` separately.
- **Disconnected clusters**: the NeMo server image (`registry.redhat.io/rhoai/odh-trustyai-nemo-guardrails-server-rhel9`, by digest, set in the TrustyAI operator config) must be in your mirror. Presidio runs inside the pod and needs no internet.
- The CR reports `Ready` before its pod is; `deploy` also waits for the Deployment rollout.
- **CA bundle**: `<name>-maas-ca` is copied from `openshift-config-managed/default-ingress-cert`. With a custom default ingress certificate, make sure that bundle contains the issuing root CA; NeMo also trusts the cluster's trusted CA bundle and public CAs.

Source: Red Hat OpenShift AI Self-Managed 3.5, *Enabling AI safety with Guardrails*, sections 1.1, 1.2.1, 1.2.2.4, 1.2.4 and 1.2.7.
