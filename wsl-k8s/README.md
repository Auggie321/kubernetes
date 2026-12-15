# WSL2 内部部署 Kubernetes 指南（预留）

> 本目录用于存放个人在 Windows WSL2 环境中安装与配置 Kubernetes 集群的实战部署文档及相关配置文件。

## 目录规划建议

```text
wsl-k8s/
├── README.md          # 主部署文档（待补充）
└── manifests/         # 可选：WSL 集群初始化配置（如 kubeadm-config、CNI、StorageClass 等）
```

## 文档大纲（待补充）

### 1. WSL2 环境准备
<!-- TODO: 记录 WSL2 版本、发行版、.wslconfig 资源限制、systemd 开启等 -->

### 2. 容器运行时与基础依赖
<!-- TODO: 记录 containerd / Docker 安装、cgroup v2、内核参数与 swap 配置 -->

### 3. Kubernetes 集群安装
<!-- TODO: 记录具体方案（kubeadm / k3s / kind / minikube）与初始化命令 -->

### 4. 网络（CNI）与存储配置
<!-- TODO: 记录 Flannel / Calico / Cilium 及本地存储类（如 local-path-provisioner）配置 -->

### 5. Windows 宿主机访问与网络互通
<!-- TODO: 记录 kubectl 配置同步、端口转发或 mirrored networking 配置 -->

### 6. 常见问题与排查记录
<!-- TODO: 记录安装与日常使用中遇到的坑及解决方案 -->
