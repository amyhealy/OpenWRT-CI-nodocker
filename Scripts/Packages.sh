#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

#安装和更新软件包
UPDATE_PACKAGE() {
	local PKG_NAME=$1
	local PKG_REPO=$2
	local PKG_BRANCH=$3
	local PKG_SPECIAL=$4
	local PKG_LIST=("$PKG_NAME" $5)  # 第5个参数为自定义名称列表
	local REPO_NAME=${PKG_REPO#*/}

	echo " "

	# 删除本地可能存在的不同名称的软件包
	for NAME in "${PKG_LIST[@]}"; do
		# 查找匹配的目录
		echo "Search directory: $NAME"
		local FOUND_DIRS=$(find ../feeds/luci/ ../feeds/packages/ -maxdepth 3 -type d -iname "*$NAME*" 2>/dev/null)

		# 删除找到的目录
		if [ -n "$FOUND_DIRS" ]; then
			while read -r DIR; do
				rm -rf "$DIR"
				echo "Delete directory: $DIR"
			done <<< "$FOUND_DIRS"
		else
			echo "Not fonud directory: $NAME"
		fi
	done

	# 克隆 GitHub 仓库
	git clone --depth=1 --single-branch --branch $PKG_BRANCH "https://github.com/$PKG_REPO.git"

	# 处理克隆的仓库
	if [[ "$PKG_SPECIAL" == "pkg" ]]; then
		find ./$REPO_NAME/*/ -maxdepth 3 -type d -iname "*$PKG_NAME*" -prune -exec cp -rf {} ./ \;
		rm -rf ./$REPO_NAME/
	elif [[ "$PKG_SPECIAL" == "name" ]]; then
		mv -f $REPO_NAME $PKG_NAME
	fi
}

# 调用示例
# UPDATE_PACKAGE "OpenAppFilter" "destan19/OpenAppFilter" "master" "" "custom_name1 custom_name2"
# UPDATE_PACKAGE "open-app-filter" "destan19/OpenAppFilter" "master" "" "luci-app-appfilter oaf" 这样会把原有的open-app-filter，luci-app-appfilter，oaf相关组件删除，不会出现coremark错误。

# UPDATE_PACKAGE "包名" "项目地址" "项目分支" "pkg/name，可选，pkg为从大杂烩中单独提取包名插件；name为重命名为包名"

# UPDATE_PACKAGE "luci-app-oaf" "destan19/OpenAppFilter" "master"

UPDATE_PACKAGE "argon" "jerrykuku/luci-theme-argon" "v2.4.8"
UPDATE_PACKAGE "argon-config" "jerrykuku/luci-app-argon-config" "v2.5.0-beta.1"
# 让 argon 主题真正替换 feeds 里的版本
# ---------------------------------------------------------------------------
# UPDATE_PACKAGE 只是把仓库 clone 到构建根目录（./luci-theme-argon），而 OpenWrt
# 只扫描 ./package 与 ./package/feeds，所以这些克隆从来没被编译过——固件里的
# luci-theme-argon 一直是 feeds/luci/themes/luci-theme-argon（当前 3.1.4），
# 也就是说上面的 tag 锁定此前只改了克隆、没改固件。
# 这里先删掉 feeds 的同名包（连同 package/feeds 下的符号链接，避免同名冲突），
# 再把克隆移进 ./package，锁定版本才真正生效。
for ARGON_PKG in luci-theme-argon luci-app-argon-config; do
	[ -d "./$ARGON_PKG" ] || continue
	rm -rf "./feeds/luci/themes/$ARGON_PKG" \
		"./feeds/luci/applications/$ARGON_PKG" \
		"./package/feeds/luci/$ARGON_PKG" \
		"./package/$ARGON_PKG"
	mkdir -p ./package
	mv -f "./$ARGON_PKG" "./package/$ARGON_PKG"
	echo "argon: $ARGON_PKG taken from clone -> package/$ARGON_PKG"
done

# MaoFan（huladabang/luci-theme-maofan）：主题 + 家庭网络仪表盘。上游把四个包放在
# packages/ 目录里，没有大杂烩结构，整份拷进 package/maofan：
#   luci-theme-maofan  主题本体（htdocs + ucode 模板）
#   luci-app-maofan    仪表盘页面 + rpcd ACL
#   maofan-data        ucode 写的 procd 采集守护（maofan-collector）
#   maofan-stun        纯 C 的 RFC5780 NAT 探测（替代 ucode-mod-socket）
# 钉 tag v1.2.0，与 main 当前四个包内容一致但不会漂移。
MAOFAN_REPO="./luci-theme-maofan"
rm -rf "$MAOFAN_REPO" "./package/maofan"
git clone --depth=1 --single-branch --branch v1.2.0 \
	https://github.com/huladabang/luci-theme-maofan.git "$MAOFAN_REPO" || exit 1
mkdir -p ./package
cp -a "$MAOFAN_REPO/packages" "./package/maofan"
rm -rf "$MAOFAN_REPO"
for MAOFAN_PKG in luci-theme-maofan luci-app-maofan maofan-data maofan-stun; do
	if [ ! -f "./package/maofan/$MAOFAN_PKG/Makefile" ]; then
		echo "ERROR: package/maofan/$MAOFAN_PKG/Makefile missing after clone"
		exit 1
	fi
done
echo "MaoFan theme + dashboard installed from huladabang/luci-theme-maofan v1.2.0"

# 上游仪表盘对硬件卸载一律弹保守提示："已开启硬件流卸载，部分加速流量可能绕过
# 内核统计，导致实时速率或单设备流量偏低/偏高"。这条在本固件上已经不成立：
# patches/nf-flowtable-acct.patch 给 nft 建的 flowtable 强制加了
# NFT_FLOWTABLE_COUNTER，软件快路径逐包 nf_ct_acct_update()，PPE/NSS 硬件卸载
# 由 flow_offload_work_stats() 按硬件计数器回填，conntrack 里的字节数是准的，
# 差别只剩 ~1 秒的采样粒度。真正绕过 conntrack 的加速只有 SFE，所以提示只在
# SFE 模式下保留，硬件卸载不再误报。
python3 - <<'PYEOF'
p = "package/maofan/luci-app-maofan/htdocs/luci-static/resources/maofan/dashboard.js"
src = open(p, encoding="utf-8").read()
old = "\t\tvar hasBypassAccel = offFeat.mode === 'hw' || offFeat.mode === 'sfe' || !!offFeat.hw_flows;"
new = ("\t\t// 本固件已给 nft flowtable 强制 NFT_FLOWTABLE_COUNTER：硬件卸载的字节由\n"
       "\t\t// PPE/NSS 计数器经 flow_offload_work_stats() 回填进 conntrack，统计不被绕过，\n"
       "\t\t// 只剩约 1 秒的采样粒度；真正绕过 conntrack 的加速只有 SFE。\n"
       "\t\tvar hasBypassAccel = offFeat.mode === 'sfe';")
n = src.count(old)
if n != 1:
	raise SystemExit("ERROR: maofan offload-notice anchor found %d times, expected 1" % n)
open(p, "w", encoding="utf-8", newline="").write(src.replace(old, new))
print("maofan: hardware-offload accounting notice suppressed (SFE keeps it)")
PYEOF

# UPDATE_PACKAGE "aurora" "eamonxg/luci-theme-aurora" "master"
# UPDATE_PACKAGE "aurora-config" "eamonxg/luci-app-aurora-config" "master"
UPDATE_PACKAGE "kucat" "sirpdboy/luci-theme-kucat" "master"
UPDATE_PACKAGE "kucat-config" "sirpdboy/luci-app-kucat-config" "master"
UPDATE_PACKAGE "noobwrt" "nooblk-98/luci-theme-noobwrt" "master"
UPDATE_PACKAGE "shadcn" "eamonxg/luci-theme-shadcn" "main"
UPDATE_PACKAGE "theme-fluent" "LazuliKao/luci-theme-fluent" "main"

UPDATE_PACKAGE "momo" "nikkinikki-org/OpenWrt-momo" "main"
UPDATE_PACKAGE "nikki" "nikkinikki-org/OpenWrt-nikki" "main"
UPDATE_PACKAGE "openclash" "vernesong/OpenClash" "dev" "pkg"
UPDATE_PACKAGE "passwall" "Openwrt-Passwall/openwrt-passwall" "main" "pkg"
UPDATE_PACKAGE "passwall2" "Openwrt-Passwall/openwrt-passwall2" "main" "pkg"

UPDATE_PACKAGE "luci-app-tailscale" "asvow/luci-app-tailscale" "main"

# UPDATE_PACKAGE "athena-led" "unraveloop/JDC-AX6600-Athena-LED-Controller" "main"
UPDATE_PACKAGE "ddns-go" "sirpdboy/luci-app-ddns-go" "main"
UPDATE_PACKAGE "diskman" "sbwml/luci-app-diskman" "main"
UPDATE_PACKAGE "diskmanager" "4IceG/luci-app-mini-diskmanager" "main"
UPDATE_PACKAGE "easytier" "EasyTier/luci-app-easytier" "main"
UPDATE_PACKAGE "mosdns" "sbwml/luci-app-mosdns" "v5" "" "v2dat"
UPDATE_PACKAGE "netspeedtest" "sirpdboy/netspeedtest" "main" "" "homebox ookla-speedtest"
UPDATE_PACKAGE "netwizard" "sirpdboy/luci-app-netwizard" "main"
UPDATE_PACKAGE "openlist2" "sbwml/luci-app-openlist2" "main"
UPDATE_PACKAGE "partexp" "sirpdboy/luci-app-partexp" "main"
UPDATE_PACKAGE "qbittorrent" "sbwml/luci-app-qbittorrent" "master" "" "qt6base qt6tools rblibtorrent"
UPDATE_PACKAGE "qmodem" "FUjr/QModem" "main"
UPDATE_PACKAGE "quickfile" "sbwml/luci-app-quickfile" "main"
UPDATE_PACKAGE "timecontrol" "sirpdboy/luci-app-timecontrol" "main"
UPDATE_PACKAGE "viking" "VIKINGYFY/packages" "main" "" "axonhub gecoosac sing-box luci-app-homeproxy luci-app-timewol luci-app-wolplus luci-app-wolultra"
UPDATE_PACKAGE "vnt" "lmq8267/luci-app-vnt" "main"

#更新软件包版本
UPDATE_VERSION() {
	local PKG_NAME=$1
	local PKG_MARK=${2:-false}
	local PKG_FILES=$(find ./ ../feeds/packages/ -maxdepth 3 -type f -wholename "*/$PKG_NAME/Makefile")

	if [ -z "$PKG_FILES" ]; then
		echo "$PKG_NAME not found!"
		return
	fi

	echo -e "\n$PKG_NAME version update has started!"

	for PKG_FILE in $PKG_FILES; do
		local PKG_REPO=$(grep -Po "PKG_SOURCE_URL:=https://.*github.com/\K[^/]+/[^/]+(?=.*)" $PKG_FILE)
		local PKG_TAG=$(curl -sL "https://api.github.com/repos/$PKG_REPO/releases" | jq -r "map(select(.prerelease == $PKG_MARK)) | first | .tag_name")

		local OLD_VER=$(grep -Po "PKG_VERSION:=\K.*" "$PKG_FILE")
		local OLD_URL=$(grep -Po "PKG_SOURCE_URL:=\K.*" "$PKG_FILE")
		local OLD_FILE=$(grep -Po "PKG_SOURCE:=\K.*" "$PKG_FILE")
		local OLD_HASH=$(grep -Po "PKG_HASH:=\K.*" "$PKG_FILE")

		local PKG_URL=$([[ "$OLD_URL" == *"releases"* ]] && echo "${OLD_URL%/}/$OLD_FILE" || echo "${OLD_URL%/}")

		local NEW_VER=$(echo $PKG_TAG | sed -E 's/[^0-9]+/\./g; s/^\.|\.$//g')
		local NEW_URL=$(echo $PKG_URL | sed "s/\$(PKG_VERSION)/$NEW_VER/g; s/\$(PKG_NAME)/$PKG_NAME/g")
		local NEW_HASH=$(curl -sL "$NEW_URL" | sha256sum | cut -d ' ' -f 1)

		echo "old version: $OLD_VER $OLD_HASH"
		echo "new version: $NEW_VER $NEW_HASH"

		if [[ "$NEW_VER" =~ ^[0-9].* ]] && dpkg --compare-versions "$OLD_VER" lt "$NEW_VER"; then
			sed -i "s/PKG_VERSION:=.*/PKG_VERSION:=$NEW_VER/g" "$PKG_FILE"
			sed -i "s/PKG_HASH:=.*/PKG_HASH:=$NEW_HASH/g" "$PKG_FILE"
			echo "$PKG_FILE version has been updated!"
		else
			echo "$PKG_FILE version is already the latest!"
		fi
	done
}

#UPDATE_VERSION "软件包名" "测试版，true，可选，默认为否"
#UPDATE_VERSION "sing-box"

#引入私有扩展脚本
if [ -f "$GITHUB_WORKSPACE/Scripts/PRIVATE.sh" ]; then
	source "$GITHUB_WORKSPACE/Scripts/PRIVATE.sh"
fi
