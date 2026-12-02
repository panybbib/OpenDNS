# OpenWrt 自动更新 aDNS.txt

本目录提供 OpenWrt 端更新脚本，将仓库生成的 AdGuard Home 上游规则下载到：

    /etc/aDNS.txt

## 安装

在 OpenWrt SSH 终端以 root 执行：

    wget -O /tmp/update-adns-openwrt.sh https://raw.githubusercontent.com/panybbib/OpenDNS/main/AdGuardHome/openwrt/update-adns-openwrt.sh
    sh /tmp/update-adns-openwrt.sh install

安装时会立即执行一次更新，并完成以下配置：

- 将更新脚本安装到 /usr/bin/update-adns；
- 在 /etc/crontabs/root 写入每周定时任务；
- 启用并重启 OpenWrt 的 cron 服务；
- 下载并校验通过后，原子替换 /etc/aDNS.txt。

## 定时计划

每周一 03:23 执行一次，使用路由器自身的系统时区。建议将 OpenWrt 时区设为
Asia/Shanghai，对应北京时间每周一凌晨 03:23。

## 管理命令

    # 手动立即更新
    /usr/bin/update-adns update

    # 查看安装状态
    /usr/bin/update-adns status

    # 卸载自动更新任务（保留 /etc/aDNS.txt）
    /usr/bin/update-adns uninstall

## 更新安全检查

脚本优先从 GitHub Raw 下载，失败后切换 jsDelivr。写入前检查：

1. 第一行必须为 127.0.0.1:6053；
2. 第二行必须为 [::1]:6053；
3. 后续至少有 10,000 条规则，且全部指向 quic://dns.alidns.com；
4. 下载或校验失败时不覆盖现有 /etc/aDNS.txt；
5. 内容未变化时不重复替换文件。

脚本使用 OpenWrt 常见的 wget 或可选的 curl，不依赖 Python。
