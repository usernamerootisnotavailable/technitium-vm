SHELL := /usr/bin/env bash

VENV ?= $(CURDIR)/.venv
PYTHON ?= python3
ANSIBLE_PLAYBOOK ?= $(VENV)/bin/ansible-playbook
ANSIBLE_GALAXY ?= $(VENV)/bin/ansible-galaxy
ANSIBLE_LINT ?= $(VENV)/bin/ansible-lint
YAMLLINT ?= $(VENV)/bin/yamllint
MOLECULE ?= $(VENV)/bin/molecule
INVENTORY ?= inventories/dev/hosts.yml
COLLECTIONS := $(CURDIR)/collections
REBOOT ?= false
ENV ?=
DRY_RUN ?=
TOFU ?= tofu
TFLINT ?= tflint
TOFU_VERSION ?= 1.12.12
TFLINT_VERSION ?= 0.66.0

export ANSIBLE_CONFIG := $(CURDIR)/ansible.cfg
export ANSIBLE_COLLECTIONS_PATH := $(COLLECTIONS)
export PATH := $(VENV)/bin:$(PATH)
export TOFU_BIN := $(TOFU)
export TOFU_VERSION
export TFLINT_VERSION

.PHONY: help deps lint syntax literals generate test-image molecule dev-up dev-down deploy-dev-check deploy-dev verify integration check-prod deploy-prod verify-prod update-prod tf-init tf-fmt tf-validate tf-lint tf-check tf-plan tf-apply test clean

help:
	@echo "Technitium DNS/DHCP host targets:"
	@echo "  make deps               Create the venv and install pinned dependencies"
	@echo "  make lint               yamllint, ansible-lint, policy, and literal checks"
	@echo "  make syntax             Syntax-check all playbooks"
	@echo "  make literals           Check tracked files for environment literals"
	@echo "  make generate ENV=dev|prod [DRY_RUN=1]  Create the encrypted environment files"
	@echo "  make test-image         Build the AlmaLinux 10 systemd test image"
	@echo "  make molecule           Run all Molecule scenarios (requires Docker)"
	@echo "  make dev-up             Start the development container"
	@echo "  make dev-down           Stop the development container"
	@echo "  make deploy-dev-check   Check mode against development"
	@echo "  make deploy-dev         Apply to development"
	@echo "  make verify             Verify development"
	@echo "  make integration        Full apply, verify, and test-only DHCP proof"
	@echo "  make check-prod         Check mode against inventories/prod"
	@echo "  make deploy-prod        Apply inventories/prod"
	@echo "  make verify-prod        Verify inventories/prod"
	@echo "  make update-prod        Security updates and converge prod (REBOOT=true optional)"
	@echo "  make tf-init ENV=...    Initialize OpenTofu and select the environment workspace"
	@echo "  make tf-fmt ENV=...     Check OpenTofu formatting"
	@echo "  make tf-validate ENV=...  Validate the OpenTofu module"
	@echo "  make tf-lint ENV=...    Run tflint"
	@echo "  make tf-check ENV=...   OpenTofu init, fmt, validate, and tflint"
	@echo "  make tf-plan ENV=prod   Plan the VM (requires SOPS key; prod only)"
	@echo "  make tf-apply ENV=prod  Apply the VM (requires SOPS key; prod only)"
	@echo "  make test               lint, syntax, and Molecule"

$(VENV)/bin/ansible:
	$(PYTHON) -m venv $(VENV)
	$(VENV)/bin/pip install --upgrade pip
	$(VENV)/bin/pip install -r requirements-dev.txt

deps: $(VENV)/bin/ansible
	./scripts/install-collections.sh --force

lint: deps
	$(YAMLLINT) .
	$(ANSIBLE_LINT)
	./scripts/check-policy.sh
	./scripts/check-literals.sh

syntax: deps
	@for playbook in site.yml playbooks/*.yml playbooks/tests/*.yml; do \
		echo "Checking $$playbook"; \
		$(ANSIBLE_PLAYBOOK) -i $(INVENTORY) "$$playbook" --syntax-check; \
	done

literals:
	./scripts/check-literals.sh

generate:
	@test -n "$(ENV)" || { echo "Usage: make generate ENV=dev|prod [DRY_RUN=1]" >&2; exit 2; }
	./scripts/generate.sh "$(ENV)" $(if $(filter 1 true yes,$(DRY_RUN)),--dry-run,)

test-image:
	docker build -t technitium-host/almalinux10-ansible:10 docker/dev

molecule: test-image
	@set -e; \
	for role in common podman technitium nginx; do \
		echo "== Molecule: $$role"; \
		cd "$(CURDIR)/roles/$$role"; \
		$(MOLECULE) test; \
	done

dev-up:
	./scripts/dev-up.sh

dev-down:
	./scripts/dev-down.sh

deploy-dev-check: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/dev/hosts.yml site.yml --check --diff

deploy-dev: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/dev/hosts.yml site.yml

verify: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/dev/hosts.yml playbooks/verify.yml

integration: deps
	ANSIBLE_PLAYBOOK=$(ANSIBLE_PLAYBOOK) ./scripts/integration-test.sh

check-prod: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml site.yml --check --diff

deploy-prod: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml site.yml

verify-prod: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml playbooks/verify.yml

update-prod: deps
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml playbooks/update.yml \
		-e update_reboot=$(REBOOT)
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml site.yml
	$(ANSIBLE_PLAYBOOK) -i inventories/prod/hosts.yml playbooks/verify.yml

tf-init:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	./scripts/tofu.sh "$(ENV)" init

tf-fmt:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	./scripts/tofu.sh "$(ENV)" fmt

tf-validate:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	./scripts/tofu.sh "$(ENV)" validate

tf-lint:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	@command -v "$(TFLINT)" >/dev/null 2>&1 || { echo "tflint not found: $(TFLINT)" >&2; exit 1; }
	@$(TFLINT) --version | grep -q "TFLint version $(TFLINT_VERSION)" || { \
		echo "tflint $(TFLINT_VERSION) is required" >&2; exit 1; }
	cd tofu && $(TFLINT) --config .tflint.hcl

tf-check: tf-init tf-fmt tf-validate tf-lint

tf-plan:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	./scripts/tofu.sh "$(ENV)" plan

tf-apply:
	@test -n "$(ENV)" || { echo "Set ENV=prod (dev is the container)" >&2; exit 2; }
	./scripts/tofu.sh "$(ENV)" apply

test: lint syntax molecule

clean:
	rm -rf .cache .molecule
