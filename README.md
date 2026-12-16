# 小豆云端工具箱（xiaodou-toolbox）

给云服务器上的「小豆」统一安装、配置和托管自建服务的工具仓库。后续有新服务可直接按模块追加到 `services/` 目录。

## 当前服务

| 目录 | 用途 | 技术栈 |
| :--- | :--- | :--- |
| `services/shuttle-pay-relay/` | 「北中医工作台」iOS App 微信支付交接公网中转服务（一次性短链，防微信预加载误核销） | 零依赖 Node.js 18+ |

## 快速部署（交给小豆执行）

本仓库为**公开库**，直接把 [`docs/XIAODOU_PROMPT.md`](docs/XIAODOU_PROMPT.md) 中的提示词复制发给云服务器上的「小豆」即可全自动完成部署、HTTPS 反代与验收。

手动等价命令：

```bash
git clone https://github.com/looooown2006/xiaodou-toolbox.git ~/xiaodou-toolbox
cd ~/xiaodou-toolbox/services/shuttle-pay-relay
bash deploy/setup-all.sh
```

详细配置、HTTPS 反代（Caddy / Nginx）与验收步骤见 `services/shuttle-pay-relay/README.md`。
