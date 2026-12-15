#!/usr/bin/env bash
set -euo pipefail

# 强制清理卡在 Terminating 状态的 Namespace
# 用法：
#   ./delete_stuck_ns.sh            # 自动清理所有卡在 Terminating 的 Namespace
#   ./delete_stuck_ns.sh <ns-name>  # 仅清理指定的 Namespace

delete_namespace() {
    local ns="$1"
    local tmp_file
    tmp_file="$(mktemp)"
    trap 'rm -f "$tmp_file"' RETURN

    echo "正在强制清理 Namespace: ${ns}"
    kubectl get namespace "$ns" -o json > "$tmp_file"
    sed -i 's/"kubernetes"//g' "$tmp_file"
    kubectl replace --raw "/api/v1/namespaces/${ns}/finalize" -f "$tmp_file" > /dev/null
    echo "已完成清理: ${ns}"
}

if [[ $# -gt 0 ]]; then
    for ns in "$@"; do
        delete_namespace "$ns"
    done
    exit 0
fi

TERMINATING_NS=$(kubectl get ns --no-headers | awk '$2=="Terminating" {print $1}')

if [[ -z "$TERMINATING_NS" ]]; then
    echo "当前没有卡在 Terminating 状态的 Namespace。"
    exit 0
fi

for ns in $TERMINATING_NS; do
    delete_namespace "$ns"
done
