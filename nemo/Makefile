BASE:=$(shell dirname $(realpath $(lastword $(MAKEFILE_LIST))))
SHELL=/bin/bash
NEMO_NS=nemo-guardrails
NEMO_NAME=nemo-maas
# MaaS model behind the guardrails and the subscription its API key is bound to
MODEL=publishers/maas-demo/models/qwen3-0-6b
SUBSCRIPTION=qwen3-0-6b-large
MAAS_NS=models-as-a-service
KEY_TTL=720h
KEY_SECRET=$(NEMO_NAME)-maas-api-key
# Llama Guard endpoint for 'make llama-guard-enable' (OpenAI-compatible, reached from the NeMo pod)
LLAMA_GUARD_URL=http://llama-guard-4-12b-predictor.shared-models.svc:8080/v1
LLAMA_GUARD_MODEL=llama-guard-4-12b
.NOTPARALLEL:
# Lazily evaluated (only when a target needs them)
CLUSTER_DOMAIN=$(shell oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')
MAAS_HOSTNAME=maas.$(CLUSTER_DOMAIN)
NEMO_HOST=$(shell oc get route $(NEMO_NAME) -n $(NEMO_NS) -o jsonpath='{.status.ingress[0].host}' 2>/dev/null)
# $(call render,<file>[,<VAR=value ...>]): a yaml/ template filled in with the settings above
# (the optional assignments come last, so they override them)
render=NEMO_NS=$(NEMO_NS) NEMO_NAME=$(NEMO_NAME) MODEL=$(MODEL) MAAS_HOSTNAME=$(MAAS_HOSTNAME) \
	LLAMA_GUARD_URL=$(LLAMA_GUARD_URL) LLAMA_GUARD_MODEL=$(LLAMA_GUARD_MODEL) $(2) \
	envsubst '$${NEMO_NS} $${NEMO_NAME} $${MODEL} $${MAAS_HOSTNAME} $${LLAMA_GUARD_URL} $${LLAMA_GUARD_MODEL}' < $(BASE)/yaml/$(1)

.PHONY: check
check:
	@$(BASE)/scripts/check.sh $(MAAS_HOSTNAME) $(MODEL) $(SUBSCRIPTION) $(MAAS_NS)

.PHONY: deploy
deploy: check
	@echo "== NeMo Guardrails $(NEMO_NS)/$(NEMO_NAME) in front of MaaS model $(MODEL) =="
	@oc get namespace $(NEMO_NS) >/dev/null 2>&1 || oc create namespace $(NEMO_NS)
	@# MaaS API key for NeMo -> MaaS: minted once per SUBSCRIPTION; a new key needs a pod restart (env from Secret)
	@key=$$($(BASE)/scripts/api-key.sh ensure $(NEMO_NS) $(KEY_SECRET) $(MAAS_HOSTNAME) $(SUBSCRIPTION) $(KEY_TTL)) || exit 1; \
	[ "$$key" = kept ] || ! oc get deployment $(NEMO_NAME) -n $(NEMO_NS) >/dev/null 2>&1 || oc rollout restart deployment/$(NEMO_NAME) -n $(NEMO_NS)
	@# The MaaS gateway serves the *.apps certificate, signed by the OpenShift ingress CA
	oc create configmap $(NEMO_NAME)-maas-ca -n $(NEMO_NS) --dry-run=client -o yaml \
		--from-file=ca-bundle.crt=<(oc get configmap default-ingress-cert -n openshift-config-managed -o jsonpath='{.data.ca-bundle\.crt}') | oc apply -f -
	@# Rails: self-check on a fresh deploy, and in place of any other rails. If NeMo already uses Llama Guard, keep
	@# it with the deployed URL and model; LLAMA_GUARD_URL/LLAMA_GUARD_MODEL on the command line override them, and
	@# the endpoint is then checked first. llama-guard-disable is the way back to self-check
	@m=$$($(BASE)/scripts/rails-status.sh $(NEMO_NS) $(NEMO_NAME) --mode) || exit 1; \
	read -r mode lg_model lg_url <<<"$$m"; \
	if [ "$$mode" = llama-guard ]; then \
		$(if $(filter command line,$(origin LLAMA_GUARD_URL)),lg_url='$(LLAMA_GUARD_URL)';) \
		$(if $(filter command line,$(origin LLAMA_GUARD_MODEL)),lg_model='$(LLAMA_GUARD_MODEL)';) \
		$(if $(filter command line,$(origin LLAMA_GUARD_URL) $(origin LLAMA_GUARD_MODEL)), \
			$(BASE)/scripts/llama-guard-check.sh $(NEMO_NS) $(NEMO_NAME) "$$lg_url" "$$lg_model" || exit 1;) \
		echo "   Keeping Llama Guard ($$lg_model at $$lg_url), which NeMo uses now; 'make llama-guard-disable' for self-check"; \
		$(call render,config-llama-guard.yaml.tmpl,LLAMA_GUARD_URL="$$lg_url" LLAMA_GUARD_MODEL="$$lg_model") | oc apply -f -; \
	else \
		$(call render,config.yaml.tmpl) | oc apply -f -; \
	fi
	$(call render,nemoguardrails.yaml.tmpl) | oc apply -f -
	oc wait nemoguardrails/$(NEMO_NAME) -n $(NEMO_NS) --for=jsonpath='{.status.phase}'=Ready --timeout=600s
	@# The CR reports Ready before the pod is; wait for the server itself
	oc rollout status deployment/$(NEMO_NAME) -n $(NEMO_NS) --timeout=600s
	@echo "✅ NeMo Guardrails ready: https://$$(oc get route $(NEMO_NAME) -n $(NEMO_NS) -o jsonpath='{.status.ingress[0].host}')/v1/chat/completions (model $(MODEL))"

# Llama Guard model serving answers from inside the cluster (read-only): LLAMA_GUARD_URL lists
# LLAMA_GUARD_MODEL, which classifies a safe and a harmful prompt. Runs in the NeMo pod if deployed.
.PHONY: llama-guard-check
llama-guard-check:
	@$(BASE)/scripts/llama-guard-check.sh $(NEMO_NS) $(NEMO_NAME) $(LLAMA_GUARD_URL) $(LLAMA_GUARD_MODEL)

# Switch the rails from LLM self-check to Llama Guard (input and output), once llama-guard-check passes.
.PHONY: llama-guard-enable
llama-guard-enable:
	@echo "== NeMo Guardrails $(NEMO_NS)/$(NEMO_NAME): Llama Guard $(LLAMA_GUARD_MODEL) at $(LLAMA_GUARD_URL) =="
	@oc get deployment $(NEMO_NAME) -n $(NEMO_NS) >/dev/null 2>&1 || { echo "❌ No NeMo deployment $(NEMO_NS)/$(NEMO_NAME) (run make deploy first)"; exit 1; }
	@$(BASE)/scripts/llama-guard-check.sh $(NEMO_NS) $(NEMO_NAME) $(LLAMA_GUARD_URL) $(LLAMA_GUARD_MODEL)
	@$(call render,config-llama-guard.yaml.tmpl) | $(BASE)/scripts/apply-config.sh $(NEMO_NS) $(NEMO_NAME)
	@echo "✅ NeMo uses Llama Guard ('make deploy' keeps it; 'make llama-guard-disable' for self-check)"

# Back to LLM self-check (the config a fresh 'make deploy' applies)
.PHONY: llama-guard-disable
llama-guard-disable:
	@$(call render,config.yaml.tmpl) | $(BASE)/scripts/apply-config.sh $(NEMO_NS) $(NEMO_NAME)
	@echo "✅ NeMo uses LLM self-check"

.PHONY: test
test:
	@$(BASE)/scripts/test-nemo.sh $(NEMO_HOST) $(MODEL)

# Quick smoke test of what is deployed (model read from its config); PROMPT="..." sends your own question
.PHONY: verify
verify:
	@$(BASE)/scripts/verify-nemo.sh $(NEMO_NS) $(NEMO_NAME) "$(PROMPT)"

.PHONY: status
status:
	@oc get nemoguardrails,route,pods -n $(NEMO_NS)
	@echo
	@$(BASE)/scripts/rails-status.sh $(NEMO_NS) $(NEMO_NAME)

.PHONY: delete
delete:
	oc delete nemoguardrails $(NEMO_NAME) -n $(NEMO_NS) --ignore-not-found
	oc delete configmap $(NEMO_NAME)-config $(NEMO_NAME)-maas-ca -n $(NEMO_NS) --ignore-not-found
	@$(BASE)/scripts/api-key.sh revoke $(NEMO_NS) $(KEY_SECRET) $(MAAS_HOSTNAME)
	oc delete secret $(KEY_SECRET) -n $(NEMO_NS) --ignore-not-found
	@echo "✅ NeMo Guardrails deleted"
