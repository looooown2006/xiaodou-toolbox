# shuttle-pay-relay

「北中医工作台」iOS App 专用的微信支付交接中转服务，**完全兼容 App 现有的公网中转协议**（与 `cloudflare-worker/worker.js` 接口 100% 一致），零第三方依赖，仅需 Node.js 18+。

## 为什么必须 HTTPS

iOS App（`OfficialClient.swift`）校验公网中转地址必须为**有效 HTTPS 且证书受系统信任**（不能是纯 `http://IP:端口` 或自签证书）。

云服务器配 HTTPS 的 3 种方式（按推荐顺序）：
1. **已有域名**：把子域名（如 `pay.yourdomain.com`）A 记录解析到云服务器公网 IP，用 Caddy 自动签发 Let's Encrypt 证书。
2. **没买域名**：直接把云服务器公网 IP（如 `1.2.3.4`）写成 `1-2-3-4.sslip.io`，放行安全组 `80/443` 端口，Caddy 会自动签发免费可信 HTTPS 证书。
3. **已有 Nginx**：用 `deploy/nginx.conf.example` + Certbot 配置反代。

## 接口协议

- `GET /health`：健康检查（无需鉴权）
- `POST /ping`：鉴权连通性测试（`Authorization: Bearer <RELAY_SECRET>`）
- `POST /create`：生成 10 分钟有效的一次性 `/pay/<token>` 链接（仅允许 `pay.bucm.edu.cn` / `zhhq.bucm.edu.cn` / 微信官方支付域）
- `GET / HEAD /pay/<token>`：展示微信内点击确认页，**不消耗**一次性令牌（防止微信预览预抓）
- `POST /pay/<token>`：原子核销令牌并自动提交官方支付表单

## 一键部署与验证

```bash
cd services/shuttle-pay-relay
PUBLIC_BASE_URL="https://你的域名" bash deploy/install.sh
```

验证公网 HTTPS 与鉴权：

```bash
source .env
curl -fsS "${PUBLIC_BASE_URL}/health"
curl -fsS -X POST "${PUBLIC_BASE_URL}/ping" -H "Authorization: Bearer ${RELAY_SECRET}"
```

部署完成后，在 iOS App「设置 -> 支付中转」填入：
- **公网支付中转地址**：`${PUBLIC_BASE_URL}`（例如 `https://pay.yourdomain.com`）
- **访问密钥**：`.env` 中的 `RELAY_SECRET`
- 点击「测试连接」提示成功即可。
