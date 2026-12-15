# Offline Pack Directory (`offline_pack/`)

本目录用于存放**离线缓存的镜像、工具二进制与容器镜像包**。当执行 `make destroy` 销毁虚拟机与 `.runtime/` 后，重新执行 `make up` 时脚本会自动优先复用本目录中的文件，实现**免重复下载、极速拉起集群**。

> **GitHub 隐私与体积保护**：本目录下的 `.gitignore` 与仓库根 `.gitignore` 已强制忽略所有镜像、二进制与 tar 包，**禁止且不会被提交到 GitHub**（仅保留目录结构与本说明文档）。

## 目录结构说明

| 子目录 | 存放内容 | 自动复用方式 |
| :--- | :--- | :--- |
| `images/` | Debian 13 云镜像（`debian-13-genericcloud-amd64.qcow2`） | `make up` 首次下载会自动保存在此；重建时零下载秒级 CoW 克隆 |
| `tools/` | `gost`、`kubectl`、`helm` 二进制文件 | WSL2 控制端自动优先复用，无需重复拉取 |
| `containers/` | 导出的 K8s / CNI / Envoy 容器镜像包（`*.tar`） | Ansible `containerd` 角色会自动检测并批量 `ctr -n k8s.io images import` 到 3 台节点 |
| `packages/` | 可选的离线 `.deb` 包或 Helm Chart `.tgz` 归档 | 供扩展离线 APT / Helm 场景使用 |

## 一键导出当前集群容器镜像包

集群正常运行后，可执行以下命令将已拉取好的镜像打包到 `offline_pack/containers/`，供日后销毁重建时离线秒导入：

```bash
make offline-export
```
