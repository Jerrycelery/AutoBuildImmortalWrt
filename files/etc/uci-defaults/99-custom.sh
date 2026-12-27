
#!/bin/sh

# 99-custom.sh
# ImmortalWrt first boot initialization script
# Location: /etc/uci-defaults/99-custom.sh

# Log file for debugging
LOGFILE="/etc/config/uci-defaults-log.txt"

echo "Starting 99-custom.sh at $(date)" >> "$LOGFILE"

# 设置默认防火墙规则，方便单网口虚拟机首次访问 WebUI
uci set firewall.@zone[1].input='ACCEPT'

# 设置主机名映射，解决安卓原生 TV 无法联网的问题
uci add dhcp domain
uci set "dhcp.@domain[-1].name=time.android.com"
uci set "dhcp.@domain[-1].ip=203.107.6.88"

# 检查 PPPoE 配置文件是否存在
SETTINGS_FILE="/etc/config/pppoe-settings"

if [ ! -f "$SETTINGS_FILE" ]; then
    echo "PPPoE settings file not found. Skipping." >> "$LOGFILE"
else
    . "$SETTINGS_FILE"
fi

# 1. 获取所有物理接口列表
ifnames=""

for iface in /sys/class/net/*; do
    iface_name=$(basename "$iface")

    if [ -e "$iface/device" ] && echo "$iface_name" | grep -Eq '^eth|^en'; then
        ifnames="$ifnames $iface_name"
    fi
done

ifnames=$(echo "$ifnames" | awk '{$1=$1};1')

count=$(echo "$ifnames" | wc -w)

echo "Detected physical interfaces: $ifnames" >> "$LOGFILE"
echo "Interface count: $count" >> "$LOGFILE"

# 2. 根据物理接口数量分配 WAN 和 LAN
# 最后一个物理网口设置为 WAN，其余网口全部设置为 LAN

board_name=$(cat /tmp/sysinfo/board_name 2>/dev/null || echo "unknown")
echo "Board detected: $board_name" >> "$LOGFILE"

wan_ifname=""
lan_ifnames=""

if [ "$count" -ge 1 ]; then

    # 最后一个物理接口设置为 WAN
    wan_ifname=$(echo "$ifnames" | awk '{print $NF}')

    # 其他所有物理接口设置为 LAN
    lan_ifnames=$(echo "$ifnames" | awk '{
        for (i=1; i<NF; i++) {
            printf "%s%s", (i==1 ? "" : " "), $i
        }
    }')

    echo "Using new mapping: WAN=$wan_ifname LAN=$lan_ifnames" >> "$LOGFILE"

fi

# 3. 配置网络
if [ "$count" -eq 1 ]; then

    # 单网口设备，DHCP 模式
    uci set network.lan.proto='dhcp'
    uci -q delete network.lan.ipaddr
    uci -q delete network.lan.netmask
    uci -q delete network.lan.gateway
    uci -q delete network.lan.dns

    uci commit network

elif [ "$count" -gt 1 ]; then

    # 多网口设备配置

    # 配置 WAN
    uci set network.wan=interface
    uci set network.wan.device="$wan_ifname"
    uci set network.wan.proto='dhcp'

    # 配置 WAN6
    uci set network.wan6=interface
    uci set network.wan6.device="$wan_ifname"
    uci set network.wan6.proto='dhcpv6'

    # 查找 br-lan 设备 section
    section=$(uci show network | awk -F '[.=]' '/\.@?device\[[0-9]+\]\.name=.br-lan.$/ {print $2; exit}')

    if [ -z "$section" ]; then
        echo "Error: cannot find device br-lan." >> "$LOGFILE"
    else

        # 删除原有 ports
        uci -q delete "network.$section.ports"

        # 添加 LAN 接口端口
        for port in $lan_ifnames; do
            uci add_list "network.$section.ports=$port"
        done

        echo "Updated br-lan ports: $lan_ifnames" >> "$LOGFILE"
    fi

    # LAN 口设置静态 IP
    uci set network.lan.proto='static'
    uci set network.lan.netmask='255.255.255.0'

    # 设置路由器管理后台地址
    IP_VALUE_FILE="/etc/config/custom_router_ip.txt"

    if [ -f "$IP_VALUE_FILE" ]; then

        CUSTOM_IP=$(cat "$IP_VALUE_FILE")

        uci set network.lan.ipaddr="$CUSTOM_IP"

        echo "Custom router IP is $CUSTOM_IP" >> "$LOGFILE"

    else

        uci set network.lan.ipaddr='192.168.5.1'

        echo "Default router IP is 192.168.5.1" >> "$LOGFILE"

    fi

    # PPPoE 设置
    echo "enable_pppoe value: $enable_pppoe" >> "$LOGFILE"

    if [ "$enable_pppoe" = "yes" ]; then

        echo "PPPoE enabled, configuring..." >> "$LOGFILE"

        uci set network.wan.proto='pppoe'
        uci set network.wan.username="$pppoe_account"
        uci set network.wan.password="$pppoe_password"
        uci set network.wan.peerdns='1'
        uci set network.wan.auto='1'

        uci set network.wan6.proto='none'

        echo "PPPoE config done." >> "$LOGFILE"

    else

        echo "PPPoE not enabled." >> "$LOGFILE"

    fi

    uci commit network

fi

# 设置所有网口可访问网页终端
uci -q delete ttyd.@ttyd[0].interface

# 设置所有网口可连接 SSH
uci set dropbear.@dropbear[0].Interface=''
uci commit

# 设置编译作者信息
FILE_PATH="/etc/openwrt_release"
NEW_DESCRIPTION="packaged by JerryLee"

if [ -f "$FILE_PATH" ]; then
    sed -i "s/^DISTRIB_DESCRIPTION=.*/DISTRIB_DESCRIPTION='$NEW_DESCRIPTION'/" "$FILE_PATH"
    echo "Updated firmware description: $NEW_DESCRIPTION" >> "$LOGFILE"
fi

# 若安装了 luci-app-advancedplus
# 则去除 zsh 的调用，防止命令行报错
if [ -f /usr/lib/lua/luci/controller/advancedplus.lua ]; then

    sed -i '/\/usr\/bin\/zsh/d' /etc/profile
    sed -i '/\/bin\/zsh/d' /etc/init.d/advancedplus
    sed -i '/\/usr\/bin\/zsh/d' /etc/init.d/advancedplus

    echo "Fix ttyd show msg: /usb/bin/zsh: not found" >> "$LOGFILE"

fi

# 只有安装了 luci-app-quickfile 才执行
if [ -f /usr/bin/quickfile ]; then

    uci set nginx.global.uci_enable='true'

    uci -q delete nginx._lan
    uci -q delete nginx._redirect2ssl

    uci add nginx server
    uci rename nginx.@server[-1]='_lan'

    uci set nginx._lan.server_name='_lan'
    uci add_list nginx._lan.listen='80 default_server'
    uci add_list nginx._lan.listen='[::]:80 default_server'
    uci add_list nginx._lan.include='conf.d/*.locations'
    uci set nginx._lan.access_log='off; # logd openwrt'

    uci commit nginx

    echo "Fix quickfile nginx config" >> "$LOGFILE"

fi

# 若安装了 dockerd 则设置 Docker 防火墙规则
# 扩大 Docker 涵盖的子网范围 172.16.0.0/12
if command -v dockerd >/dev/null 2>&1; then

    echo "检测到 Docker，正在配置防火墙规则..." >> "$LOGFILE"

    FW_FILE="/etc/config/firewall"

    # 删除所有名为 docker 的 zone
    uci -q delete firewall.docker

    # 获取所有 forwarding 索引，倒序排列删除
    for idx in $(uci show firewall | grep "=forwarding" | cut -d[ -f2 | cut -d] -f1 | sort -rn); do

        src=$(uci get firewall.@forwarding[$idx].src 2>/dev/null)
        dest=$(uci get firewall.@forwarding[$idx].dest 2>/dev/null)

        echo "Checking forwarding index $idx: src=$src dest=$dest" >> "$LOGFILE"

        if [ "$src" = "docker" ] || [ "$dest" = "docker" ]; then

            echo "Deleting forwarding @forwarding[$idx]" >> "$LOGFILE"

            uci delete firewall.@forwarding[$idx]

        fi

    done

    # 提交删除
    uci commit firewall

    # 追加新的 zone + forwarding 配置
    cat <<EOF >> "$FW_FILE"

config zone 'docker'
    option input 'ACCEPT'
    option output 'ACCEPT'
    option forward 'ACCEPT'
    option name 'docker'
    list subnet '172.16.0.0/12'

config forwarding
    option src 'docker'
    option dest 'lan'

config forwarding
    option src 'docker'
    option dest 'wan'

config forwarding
    option src 'lan'
    option dest 'docker'
EOF

    echo "Docker firewall configuration completed." >> "$LOGFILE"

else

    echo "未检测到 Docker，跳过防火墙配置。" >> "$LOGFILE"

fi

echo "99-custom.sh completed at $(date)" >> "$LOGFILE"

exit 0
