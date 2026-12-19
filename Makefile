# Convenience targets. Every target is a thin wrapper around one documented
# command, so nothing here is magic. ENV defaults to dev.
ENV ?= dev
TF_DIR := terraform/environments/$(ENV)

.DEFAULT_GOAL := help
.PHONY: help fmt lint test validate kustomize plan apply bootstrap env onboard smoke destroy

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  %-10s %s\n", $$1, $$2}'

fmt: ## Format Terraform code
	terraform fmt -recursive terraform

lint: ## yamllint, tflint and shellcheck
	yamllint .
	tflint --init --config="$(CURDIR)/.tflint.hcl"
	tflint --recursive --config="$(CURDIR)/.tflint.hcl"
	shellcheck -x scripts/*.sh

test: ## Terraform unit tests (offline, mocked) and GitOps cross-checks
	terraform -chdir=$(TF_DIR) init -backend=false -input=false
	terraform -chdir=$(TF_DIR) test
	python tests/validate_repo.py
	python -m unittest discover -s tests

validate: ## terraform validate (the environment validates every child module)
	terraform -chdir=$(TF_DIR) init -backend=false -input=false
	terraform -chdir=$(TF_DIR) validate

kustomize: ## Render every kustomization into build/
	@mkdir -p build
	@for k in $$(find gitops -name kustomization.yaml -not -path '*/base/*'); do \
		d=$$(dirname $$k); echo "kubectl kustomize $$d"; \
		kubectl kustomize $$d > build/$$(echo $$d | tr '/' '_').yaml || exit 1; \
	done

plan: ## terraform plan for ENV
	terraform -chdir=$(TF_DIR) init -input=false
	terraform -chdir=$(TF_DIR) plan -out=tfplan

apply: ## terraform apply the saved plan
	terraform -chdir=$(TF_DIR) apply tfplan

env: ## Write the workload overlay env file from Terraform outputs
	ENVIRONMENT=$(ENV) ./scripts/render-workload-env.sh podinfo

bootstrap: ## Install Argo CD and hand over to GitOps
	ENVIRONMENT=$(ENV) ./scripts/bootstrap-argocd.sh

onboard: ## Point a CI-delivered app at this registry (APP=orders-api)
	./scripts/onboard-app.sh $(or $(APP),orders-api)

smoke: ## End-to-end checks against the running cluster
	ENVIRONMENT=$(ENV) ./scripts/smoke-test.sh

destroy: ## Destroy everything Terraform created for ENV
	terraform -chdir=$(TF_DIR) destroy
