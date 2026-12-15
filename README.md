# Kubernetes 学习与实战笔记

个人 Kubernetes 精简实战文档与 Helm（v3 / v4）速查（适配现代 Kubernetes 1.26+ / 1.30+ 环境）。

## 目录导航

| 目录 / 文件 | 说明 | 状态 |
| :--- | :--- | :--- |
| [helm/README.md](./helm/README.md) | Helm v3 / v4 速查指南及 v2 / v3 / v4 版本演进对比 | 已更新 |
| [wsl-kvm-k8s-lab/README.md](./wsl-kvm-k8s-lab/README.md) | WSL2 + KVM + Debian 13 + Ansible 一键部署 K8s 集群（支持 3 节点与 All-in-One 单节点、50 年证书、Helm 4、离线包加速） | 已更新 |

## 常用集群基础操作速查

### 控制平面节点允许调度 Pod（单节点 / 本地测试集群常用）

```bash
# 查看节点与污点
kubectl get nodes
kubectl describe node <node-name> | grep -i taints

# 移除控制平面节点污点，允许调度普通 Pod（K8s 1.24+）
kubectl taint nodes --all node-role.kubernetes.io/control-plane-

# 节点维护：标记不可调度 / 恢复可调度
kubectl cordon <node-name>
kubectl uncordon <node-name>
```

### 日常高频排查命令

```bash
# 查看全集群核心资源状态
kubectl get nodes,pods,svc,ingress -A

# 查看异常事件（按时间排序）
kubectl get events -A --sort-by='.lastTimestamp'

# 实时查看 Pod 日志（含崩溃前上一个容器日志）
kubectl logs -f <pod-name> -n <namespace>
kubectl logs --previous <pod-name> -n <namespace>
```
