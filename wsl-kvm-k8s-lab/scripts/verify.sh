#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
load_config

export KUBECONFIG="${RUNTIME_DIR}/kubeconfig"
KUBECTL="${BIN_DIR}/kubectl"
SSH_KEY="${SSH_DIR}/id_ed25519"

if [[ ! -f "${KUBECONFIG}" ]]; then
  log_error "Kubeconfig not found at ${KUBECONFIG}. Run 'make up' first."
  exit 1
fi

log_info "=== 1/5: Verifying Kubernetes Nodes & Disks (mode=${CLUSTER_MODE}) ==="
"${KUBECTL}" get nodes -o wide
expected_nodes=3
active_ips=("${CP_IP}" "${WK1_IP}" "${WK2_IP}")
active_cp_ip="${CP_IP}"
if [[ "${CLUSTER_MODE}" == "allinone" ]]; then
  expected_nodes=1
  active_ips=("${AIO_IP}")
  active_cp_ip="${AIO_IP}"
fi

ready_count="$("${KUBECTL}" get nodes --no-headers | grep -c ' Ready ' || true)"
if (( ready_count < expected_nodes )); then
  log_error "Expected ${expected_nodes} Ready node(s), found ${ready_count}."
  exit 1
fi

for ip in "${active_ips[@]}"; do
  disk_info="$(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "${SSH_KEY}" "${VM_SSH_USER}@${ip}" "hostname; nproc; free -h | awk '/Mem:/ {print \$2}'; df -h / | awk 'NR==2 {print \$2\" total, \"\$4\" avail\"}'" 2>/dev/null | tr '\n' ' ')"
  log_info "Node ${ip}: ${disk_info}"
done

if [[ "${CLUSTER_MODE}" == "allinone" ]]; then
  taints="$("${KUBECTL}" get node "${AIO_NAME}" -o jsonpath='{.spec.taints}' 2>/dev/null || true)"
  log_info "All-in-One node taints (should be empty): ${taints:-<none>}"
fi

log_info "=== 2/5: Verifying 50-Year Custom PKI Certificates ==="
ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -i "${SSH_KEY}" "${VM_SSH_USER}@${active_cp_ip}" \
  "sudo kubeadm certs check-expiration"

log_info "=== 3/5: Verifying System Pods & Default StorageClass ==="
"${KUBECTL}" get pods -A
"${KUBECTL}" get storageclass

log_info "=== 4/5: Smoke Test - Dynamic PVC Read/Write ==="
TEST_NS="lab-verify"
"${KUBECTL}" create namespace "${TEST_NS}" --dry-run=client -o yaml | "${KUBECTL}" apply -f - >/dev/null
cat <<'EOF' | "${KUBECTL}" -n "${TEST_NS}" apply -f - >/dev/null
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: verify-pvc
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Mi
---
apiVersion: v1
kind: Pod
metadata:
  name: pvc-writer
spec:
  restartPolicy: Never
  containers:
    - name: writer
      image: busybox:1.37
      command: ["sh", "-c", "echo 'k8s-lab-pvc-ok' > /data/test.txt && cat /data/test.txt"]
      volumeMounts:
        - name: vol
          mountPath: /data
  volumes:
    - name: vol
      persistentVolumeClaim:
        claimName: verify-pvc
EOF
"${KUBECTL}" -n "${TEST_NS}" wait --for=jsonpath='{.status.phase}'=Succeeded pod/pvc-writer --timeout=120s >/dev/null
pvc_out="$("${KUBECTL}" -n "${TEST_NS}" logs pvc-writer)"
log_info "PVC test output: ${pvc_out}"

if [[ "${ENABLE_ENVOY_GATEWAY}" == "true" ]]; then
  log_info "=== 5/5: Smoke Test - Envoy Gateway + LoadBalancer VIP ==="
  cat <<'EOF' | "${KUBECTL}" -n "${TEST_NS}" apply -f - >/dev/null
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-echo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: demo-echo
  template:
    metadata:
      labels:
        app: demo-echo
    spec:
      containers:
        - name: echo
          image: registry.k8s.io/e2e-test-images/agnhost:2.53
          args: ["netexec", "--http-port=8080"]
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: demo-echo
spec:
  selector:
    app: demo-echo
  ports:
    - port: 80
      targetPort: 8080
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: lab-gateway
spec:
  gatewayClassName: eg
  listeners:
    - name: http
      protocol: HTTP
      port: 80
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: demo-route
spec:
  parentRefs:
    - name: lab-gateway
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: demo-echo
          port: 80
EOF

  "${KUBECTL}" -n "${TEST_NS}" rollout status deployment/demo-echo --timeout=120s >/dev/null
  gw_ip=""
  for _ in $(seq 1 45); do
    gw_ip="$("${KUBECTL}" -n "${TEST_NS}" get gateway lab-gateway -o jsonpath='{.status.addresses[0].value}' 2>/dev/null || true)"
    if [[ -n "${gw_ip}" ]]; then
      break
    fi
    sleep 2
  done

  if [[ -z "${gw_ip}" ]]; then
    log_error "Envoy Gateway did not receive a LoadBalancer IP!"
    "${KUBECTL}" -n "${TEST_NS}" describe gateway lab-gateway
    exit 1
  fi
  log_info "Envoy Gateway assigned LoadBalancer VIP: ${gw_ip}"

  http_code=""
  for _ in $(seq 1 20); do
    http_code="$(curl -s --noproxy '*' -o /dev/null -w '%{http_code}' --max-time 3 "http://${gw_ip}/hostname" || true)"
    if [[ "${http_code}" == "200" ]]; then
      break
    fi
    sleep 2
  done

  if [[ "${http_code}" != "200" ]]; then
    log_error "HTTP check to http://${gw_ip}/hostname failed (HTTP ${http_code})."
    exit 1
  fi
  body="$(curl -s --noproxy '*' "http://${gw_ip}/hostname")"
  log_info "Envoy Gateway VIP test PASSED! http://${gw_ip}/hostname -> HTTP 200 (pod: ${body})"
fi

log_info "Cleaning up temporary smoke-test namespace '${TEST_NS}'..."
"${KUBECTL}" delete namespace "${TEST_NS}" --wait=false >/dev/null
log_info "ALL VERIFICATION CHECKS PASSED!"
