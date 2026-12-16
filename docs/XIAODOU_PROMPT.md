# 发给「小豆」的标准部署提示词

直接把下面整段复制发给云服务器上的「小豆」即可（仓库为公开库，无需配 GitHub Token）：

---

```text
请帮我在当前云服务器上部署「北中医工作台」的公网微信支付交接中转服务（shuttle-pay-relay）：

1. 拉取或更新公开仓库到 ~/xiaodou-toolbox：
   - 若目录不存在：git clone https://github.com/looooown2006/xiaodou-toolbox.git ~/xiaodou-toolbox
   - 若目录已存在：cd ~/xiaodou-toolbox && git pull --ff-only

2. 执行一键安装与验收脚本：
   cd ~/xiaodou-toolbox/services/shuttle-pay-relay
   - 如果这台服务器已有可用域名（例如 pay.你的域名），运行：
     DOMAIN="pay.你的域名" bash deploy/setup-all.sh
   - 如果没有买域名，直接运行（脚本会自动用公网 IP 生成免域名 <IP>.sslip.io 并尝试自动配 HTTPS）：
     bash deploy/setup-all.sh

3. 约束：
   - 不要改动或中断服务器上已有的其他网站/反代/端口服务。
   - 严禁把 .env 或 RELAY_SECRET 提交到 GitHub。
   - 如果 80/443 未开放或未安装 Caddy/Nginx，请直接帮我补齐 HTTPS 反代（优先 Caddy 自动签发 Let's Encrypt 证书）并用 deploy/verify-relay.sh 验证公网 HTTPS 通过。

4. 完成后只回复我：
   - iOS App「设置 -> 支付中转」要填的【公网 HTTPS 地址】
   - 【访问密钥 RELAY_SECRET】
   - 公网 /health 和 /ping 验收结果
```

---

## 方案 B：小豆托管容器（无公网 80/443 入站，改用 `cloudflared` 出站穿透测试）

```text
请帮我在当前容器里改用 Cloudflare Quick Tunnel 出站穿透测试 shuttle-pay-relay：

1. 更新公开仓库：
   cd ~/xiaodou-toolbox && git pull --ff-only

2. 执行容器穿透脚本（无需 root，会自动下载 cloudflared 并用 HTTP/2 打出站隧道，同时轮换新密钥）：
   cd ~/xiaodou-toolbox/services/shuttle-pay-relay
   ROTATE_SECRET=1 bash deploy/setup-tunnel.sh

3. 完成后请用纯文本（不要转短链）回复我：
   - 公网 HTTPS 地址（完整 https://xxx.trycloudflare.com）
   - 新 RELAY_SECRET
   - 本地和公网验收输出
```
