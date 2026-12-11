#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

#移除luci-app-attendedsysupgrade
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "/attendedsysupgrade/d" {} +
#修改默认主题
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" {} +
#修改immortalwrt.lan关联IP
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +
#添加编译日期标识
find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js" -exec sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ $WRT_MARK-$WRT_DATE')/g" {} +

#修改默认WIFI账号密码
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
ROUTER_TOOL="./package/emortal/luci-app-router-tool/root/etc/config/router-tool"
for file in "$ROUTER_TOOL" "$WIFI_UC"; do
	[ -f "$file" ] && sed -i "s/ssid '.*'/ssid '$WRT_SSID'/g; s/key '.*'/key '$WRT_WORD'/g" "$file"
done

CFG_FILE="./package/base-files/files/bin/config_generate"
#修改默认IP地址
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
#修改默认主机名
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

#配置文件修改
echo "CONFIG_PACKAGE_luci=y" >> ./.config
echo "CONFIG_LUCI_LANG_zh_Hans=y" >> ./.config
echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> ./.config
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME=y" >> ./.config
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y" >> ./.config

#引入私有扩展配置
if [ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ]; then
	echo "Applying private configurations from PRIVATE.txt..."
	cat $GITHUB_WORKSPACE/Config/PRIVATE.txt >> ./.config
fi

#手动调整的插件
if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

#高通平台调整
DTS_PATH="./target/linux/qualcommax/dts/"
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	#无WIFI配置调整Q6大小
	if [[ "$WRT_WIFI" == "WIFI-NO" ]]; then
		find $DTS_PATH -type f ! -iname '*nowifi*' -exec sed -i 's/ipq\(6018\|8074\).dtsi/ipq\1-nowifi.dtsi/g' {} +
		echo "qualcommax set up nowifi successfully!"
	fi
fi

# vnstat-wifi 覆盖层：带入自定义文件（无线接口自动纳入 vnStat）
cp -a "$GITHUB_WORKSPACE/files/." ./
# 从 Windows 提交时 git 不记录可执行位，这里强制补回，否则 hotplug / uci-defaults 不会执行
chmod 755 ./etc/hotplug.d/net/50-vnstat-wifi \
	./etc/uci-defaults/97-luci-theme-maofan \
	./etc/uci-defaults/98-vnstat-tune 2>/dev/null || true

# nft flowtable 走 conntrack 计数（单设备 / 单 IP 速率不再恒为 0）
# ---------------------------------------------------------------------------
# 现象：开了 flow offloading（fw4 的 flow_offloading / flow_offloading_hw，
# 也就是 PPE / NSS 那条快速路径）之后，LuCI 主界面与 MaoFan 仪表盘里每个 IP
# 的实时速率恒为 0，/proc/net/nf_conntrack 的 bytes= 也不再增长。
#
# 成因在内核里：nf_flow_table_ip.c 和 nf_flow_table_offload.c 只有在
# flow_table->flags 带 NF_FLOWTABLE_COUNTER（= NFT_FLOWTABLE_COUNTER = 0x2）时
# 才把字节数写回 nf_conntrack，而 nftables 用户态从来不设这一位（整个
# nftables 源码里没有 NFT_FLOWTABLE_COUNTER 的引用，只有 act_ct 会设）。
# 于是 flowtable 命中的包一个字节都不进 conntrack，靠 conntrack 采样算速率的
# 上层（maofan-data / nlbwmon）就全是 0。
#
# 补丁在 nft flowtable 创建处补上这一位：软件快路径逐包记、硬件卸载路径
# 由 flow_offload_work_stats() 回填，加速照旧开着，统计能对上。
# 放到 pending-6.18 的最末尾，保证在其它 pending 补丁之后应用。
NF_ACCT_PATCH="$GITHUB_WORKSPACE/patches/nf-flowtable-acct.patch"
NF_ACCT_DIR="./target/linux/generic/pending-6.18"
if [ -f "$NF_ACCT_PATCH" ] && [ -d "$NF_ACCT_DIR" ]; then
	cp -f "$NF_ACCT_PATCH" "$NF_ACCT_DIR/9999-nf-flowtable-counter.patch"
	echo "kernel: queued 9999-nf-flowtable-counter.patch (conntrack counters on the flowtable fast path)"
else
	echo "!! kernel: nf-flowtable-acct patch or pending-6.18 dir missing; per-IP rates may stay 0"
fi

# vnstat-wifi NSS 统计补丁：加速字节回填到无线 netdev 计数器
NSS_STATS_PATCH="$GITHUB_WORKSPACE/patches/nss-wifi-vap-stats.patch"
if [ -f "$NSS_STATS_PATCH" ] && [ -d ./package/qca-nss/nss-wifi-drv ]; then
	# 上游该文件为 CRLF，先归一化成 LF，避免补丁 hunk 因换行不一致失配
	sed -i 's/\r$//' ./package/qca-nss/nss-wifi-drv/src/nss_flow.c
	if patch -p1 -l --no-backup-if-mismatch -d ./package/qca-nss/nss-wifi-drv \
		-i "$NSS_STATS_PATCH"; then
		echo "nss-wifi stats patch applied!"
	else
		echo "!! nss-wifi stats patch FAILED (upstream changed); vnStat stays slow-path only"
	fi
fi
