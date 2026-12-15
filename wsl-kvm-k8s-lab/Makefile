SHELL := /bin/bash
.DEFAULT_GOAL := help

ROOT_DIR := $(shell pwd)

.PHONY: help doctor init-config up up-allinone vms-up provision addons verify verify-allinone status ssh halt start destroy \
        snapshot-save snapshot-restore snapshot-list proxy-start proxy-stop offline-export offline-status clean-cache

help: ## Show available commands
	@echo "WSL2 + KVM + Debian 13 + Kubernetes Lab (Vagrant Replacement)"
	@echo ""
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Examples:"
	@echo "  make doctor"
	@echo "  make up"
	@echo "  make verify"
	@echo "  make ssh NODE=cp01"
	@echo "  make snapshot-save NAME=clean-k8s"
	@echo "  make snapshot-restore NAME=clean-k8s"

init-config: ## Create config.env from config.env.example if missing
	@if [ ! -f "$(ROOT_DIR)/config.env" ]; then \
		cp "$(ROOT_DIR)/config.env.example" "$(ROOT_DIR)/config.env"; \
		echo "[INFO] Created config.env from config.env.example"; \
	else \
		echo "[INFO] config.env already exists"; \
	fi

doctor: ## Check WSL2 KVM, memory, dependencies, and optional proxy connectivity
	@bash "$(ROOT_DIR)/scripts/doctor.sh"

proxy-start: ## Start WSL2 gateway proxy bridge (only if UPSTREAM_PROXY is set)
	@bash "$(ROOT_DIR)/scripts/proxy-bridge.sh" start

proxy-stop: ## Stop WSL2 gateway proxy bridge
	@bash "$(ROOT_DIR)/scripts/proxy-bridge.sh" stop

vms-up: init-config ## Download Debian 13 image and boot 3 KVM VMs with cloud-init
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" up

provision: ## Run Ansible to bootstrap K8s (50-year PKI + containerd + kubeadm + addons)
	@bash "$(ROOT_DIR)/scripts/run-ansible.sh" site.yml

addons: ## Re-run only the k8s_addons Ansible playbook (CNI, Envoy Gateway, Storage, Metrics)
	@bash "$(ROOT_DIR)/scripts/run-ansible.sh" addons.yml

up: init-config doctor vms-up proxy-start provision ## One-click full deployment (VMs + Proxy + Ansible K8s + Addons)
	@echo ""
	@echo "=================================================================="
	@echo " Cluster deployment complete!"
	@echo " Kubeconfig : $(ROOT_DIR)/.runtime/kubeconfig"
	@echo " Next steps :"
	@echo "   make verify"
	@echo "   export KUBECONFIG=$(ROOT_DIR)/.runtime/kubeconfig"
	@echo "   kubectl get nodes -o wide"
	@echo "=================================================================="

up-allinone: ## One-click All-in-One single-node deployment (4 vCPU / 12 GB RAM / 150 GB /)
	@CLUSTER_MODE=allinone $(MAKE) up

verify: ## Run end-to-end smoke tests (Nodes, 50y certs, StorageClass PVC, Envoy Gateway VIP)
	@bash "$(ROOT_DIR)/scripts/verify.sh"

verify-allinone: ## Run end-to-end smoke tests in All-in-One mode
	@CLUSTER_MODE=allinone $(MAKE) verify

status: ## Show VM states, proxy bridge status, and K8s nodes
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" status

ssh: ## SSH into a VM (usage: make ssh NODE=cp01|wk01|wk02)
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" ssh "$(or $(NODE),cp01)"

halt: ## Gracefully shut down all 3 KVM VMs
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" halt

start: ## Start previously halted VMs and proxy bridge
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" start
	@bash "$(ROOT_DIR)/scripts/proxy-bridge.sh" start

snapshot-save: ## Save libvirt snapshot of all 3 VMs (usage: make snapshot-save NAME=clean)
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" snapshot-save "$(or $(NAME),clean)"

snapshot-restore: ## Restore libvirt snapshot of all 3 VMs (usage: make snapshot-restore NAME=clean)
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" snapshot-restore "$(or $(NAME),clean)"

snapshot-list: ## List existing VM snapshots
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" snapshot-list

destroy: ## Completely destroy all 3 VMs, virtual disks, libvirt network, and .runtime/
	@bash "$(ROOT_DIR)/scripts/proxy-bridge.sh" stop || true
	@bash "$(ROOT_DIR)/scripts/vm-lifecycle.sh" destroy

offline-export: ## Export running cluster container images & tools to offline_pack/ for fast rebuild
	@bash "$(ROOT_DIR)/scripts/offline-pack.sh" export

offline-status: ## Show cached images, tools, and container tarballs in offline_pack/
	@bash "$(ROOT_DIR)/scripts/offline-pack.sh" status

clean-cache: ## Remove temporary download cache in .cache/ (preserves offline_pack/)
	@rm -rf "$(ROOT_DIR)/.cache"
	@echo "[INFO] Removed .cache/ (offline_pack/ preserved)"
