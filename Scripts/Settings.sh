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
	./etc/uci-defaults/95-luci-theme-fallback \
	./etc/uci-defaults/98-vnstat-tune 2>/dev/null || true

# nft flowtable 走 conntrack 计数（单设备 / 单 IP 速率不再恒为 0）
# ---------------------------------------------------------------------------
# 现象：开了 flow offloading（fw4 的 flow_offloading / flow_offloading_hw，
# 也就是 PPE / NSS 那条快速路径）之后，LuCI 主界面与 nlbwmon 报表里每个 IP
# 的实时速率恒为 0，/proc/net/nf_conntrack 的 bytes= 也不再增长。
#
# 成因在内核里：nf_flow_table_ip.c 和 nf_flow_table_offload.c 只有在
# flow_table->flags 带 NF_FLOWTABLE_COUNTER（= NFT_FLOWTABLE_COUNTER = 0x2）时
# 才把字节数写回 nf_conntrack，而 nftables 用户态从来不设这一位（整个
# nftables 源码里没有 NFT_FLOWTABLE_COUNTER 的引用，只有 act_ct 会设）。
# 于是 flowtable 命中的包一个字节都不进 conntrack，靠 conntrack 采样算速率的
# 上层（nlbwmon / vnstat / LuCI 实时速率）就全是 0。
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

# nlbwmon：MAC 解析不出来时用 IP 顶上，别把终端塞进"其他"
# ---------------------------------------------------------------------------
# 现象：LuCI「带宽监控」的主机表里，时不时有行"IP"列显示成「其他」，点开也只有
# 一堆混在一起的流量；同一个终端过一会儿又会显示成 MAC 地址，看起来像随机乱跳。
#
# 成因在 nlbwmon 的数据，不在 nlbwmon 的记账：nlbwmon 把每条 conntrack 归属到
# 终端时走的是 MAC，ARP / 邻居表里查不到就写 00:00:00:00:00:00。设备休眠、
# ARP 项过期、NUD 从 REACHABLE 掉到 STALE、路由器自身或上游侧地址，都会命中
# 这个分支。而 LuCI 的主机表（display.js）虽然已经算出了 key = mac || ip，
# 显示时却写成 (mac !== '00:00:00:00:00:00') ? mac : _('other')，直接把已知的
# IP 丢掉换成「其他」，于是明明有 IP 的终端看起来"没有 IP"。
#
# 修法：有 MAC 用 MAC，没有就退回 rec.ip（nlbwmon 的 -g family,mac,ip,layer7
# 一直带着 ip 列），只在 ip 也缺失时才显示「其他」；点击行的锚点同步改成 key，
# 否则所有无 MAC 的记录都会被当成同一台设备聚合，明细表全是混在一起的数。
# 主机名再补一层 rrdns 反查（hostNames 以 IP 为键），无 MAC 时也能显示名字。
NLBW_JS=$(find ./feeds/luci -path '*luci-app-nlbwmon/htdocs/luci-static/resources/view/nlbw/display.js' 2>/dev/null | head -n 1)
if [ -n "$NLBW_JS" ]; then
	python3 - "$NLBW_JS" <<'PYEOF'
import sys

p = sys.argv[1]
src = open(p, encoding='utf-8').read()

pairs = [
("""\t\tconst hostData = this.query(
\t\t\tfunction(c, r) {
\t\t\t\treturn (r[c.rx_bytes] > 0 || r[c.tx_bytes] > 0);
\t\t\t},
\t\t\t['mac'],
""",
 """\t\tconst hostData = this.query(
\t\t\tfunction(c, r) {
\t\t\t\t// 屏蔽没有归属到终端的记录（nlbwmon 的 MAC 全零）：这类行就是
\t\t\t\t// 旧版前端里的「其他」，会把休眠设备、路由器自身和上游侧流量
\t\t\t\t// 混成一条，点开也只有一坨分不清的数。表格、饼图和合计都吃这
\t\t\t\t// 一份 hostData，所以是整行不出现，而不是只改个显示文案。
\t\t\t\treturn ((r[c.rx_bytes] > 0 || r[c.tx_bytes] > 0) &&
\t\t\t\t        String(r[c.mac]).toUpperCase() !== '00:00:00:00:00:00');
\t\t\t},
\t\t\t['mac'],
"""),
("""\t\t\tconst mac = rec.mac.toUpperCase();
\t\t\tconst key = (mac !== '00:00:00:00:00:00') ? mac : rec.ip;
\t\t\tconst dns = hostInfo[mac] ? hostInfo[mac].name : null;
""",
 """\t\t\tconst mac = rec.mac.toUpperCase();
\t\t\tconst hasMac = (mac !== '00:00:00:00:00:00');
\t\t\tconst key = hasMac ? mac : rec.ip;
\t\t\tconst dns = (hostInfo[mac] ? hostInfo[mac].name : null) || hostNames[rec.ip] || null;
"""),
("""\t\t\t\t\t'href':         '#' + rec.mac,
\t\t\t\t\t'data-col':     'ip',
\t\t\t\t\t'data-tooltip': _('Source IP')
\t\t\t\t}, (mac !== '00:00:00:00:00:00') ? mac : _('other')),
""",
 """\t\t\t\t\t'href':         '#' + key,
\t\t\t\t\t'data-col':     'ip',
\t\t\t\t\t'data-tooltip': _('Source IP')
\t\t\t\t}, hasMac ? mac : (rec.ip || _('other'))),
"""),
("""\t\t\t\t\t'href':         '#' + rec.mac,
\t\t\t\t\t'data-col':     'layer7',
""",
 """\t\t\t\t\t'href':         '#' + key,
\t\t\t\t\t'data-col':     'layer7',
"""),
]

for old, new in pairs:
	n = src.count(old)
	if n != 1:
		raise SystemExit("ERROR: nlbwmon display.js anchor found %d times, expected 1" % n)
	src = src.replace(old, new)

open(p, 'w', encoding='utf-8', newline='').write(src)
print("nlbwmon: unknown-MAC rows now show the IP instead of 'other' (%s)" % p)
PYEOF
else
	echo "!! nlbwmon: display.js not found under feeds/luci; host rows may still show 'other'"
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
