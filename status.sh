#!/usr/bin/env bash
PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin
export PATH

#=================================================
#  System Required: CentOS/Debian/Ubuntu/ArchLinux
#  Description: ServerStatus client + server
#  Version: Test v0.4.1
#  Author: Toyo, Modified by APTX
#=================================================

sh_ver="0.4.1"
filepath=$(
  cd "$(dirname "$0")" || exit
  pwd
)
file="/usr/local/ServerStatus"
web_file="/usr/local/ServerStatus/web"
server_file="/usr/local/ServerStatus/server"
server_conf="/usr/local/ServerStatus/server/config.json"
server_conf_1="/usr/local/ServerStatus/server/config.conf"
client_file="/usr/local/ServerStatus/client"
server_bin="${server_file}/sergate"
client_bin="${client_file}/status-client.py"
client_conf="${client_file}/config.json"
[[ -f "${server_file}/status-server" ]] && server_bin="${server_file}/status-server"
[[ -f "${client_file}/status-client" ]] && client_bin="${client_file}/status-client"

unit_dir="/etc/systemd/system"
jq_file="${file}/jq"
[[ ! -e ${jq_file} ]] && jq_file="/usr/bin/jq"
region_json="${file}/region.json"

repo="CunFeng-Walton/ServerStatus"
github_prefix="https://raw.githubusercontent.com/${repo}/master"
bundle_link="https://github.com/${repo}/archive/refs/heads/master.zip"

Green_font_prefix="\033[32m" && Red_font_prefix="\033[31m" && Red_background_prefix="\033[41;37m" && Font_color_suffix="\033[0m"
Info="${Green_font_prefix}[資訊]${Font_color_suffix}"
Error="${Red_font_prefix}[錯誤]${Font_color_suffix}"
Tip="${Green_font_prefix}[注意]${Font_color_suffix}"

#檢查系統
check_sys() {
  if [[ -f /etc/redhat-release ]]; then
    release="centos"
  elif grep -q -E -i "debian|ubuntu" /etc/issue; then
    release="debian"
  elif grep -q -E -i "centos|red hat|redhat" /etc/issue; then
    release="centos"
  elif grep -q -E -i "Arch|Manjaro" /etc/issue; then
    release="archlinux"
  elif grep -q -E -i "debian|ubuntu" /proc/version; then
    release="debian"
  elif grep -q -E -i "centos|red hat|redhat" /proc/version; then
    release="centos"
  else
    echo -e "ServerStatus 暫不支援該Linux發行版"
  fi
  bit=$(uname -m)
}
check_installed_server_status() {
  [[ -f "$server_bin" ]] || { echo -e "${Error} ServerStatus 伺服器端沒有安裝，請檢查 !"; exit 1; }
}
check_installed_client_status() {
  [[ -f "$client_bin" ]] || { echo -e "${Error} ServerStatus 用戶端沒有安裝，請檢查 !"; exit 1; }
}
check_region() {
  # 如果找不到 region 檔案, 預設不檢測
  [[ ! -e "${region_json}" ]] && return 0
  region_s=${region_s^^}
  "$jq_file" -e --arg code "$region_s" '.countries | has($code)' "$region_json" >/dev/null
}
Choose_implementation() {
  local choice original="C++"
  [[ $1 == client ]] && original="Python"
  read -erp "選擇版本：1. ${original}（預設） 2. Rust [1/2]: " choice
  case "${choice:-1}" in
    1) return 0 ;;
    2)
      if [[ $1 == server ]]; then
        server_bin="${server_file}/status-server"
      else
        client_bin="${client_file}/status-client"
      fi
      ;;
    *) echo -e "${Error} 請選擇 1 或 2。"; exit 1 ;;
  esac
}
is_rust() {
  if [[ $1 == server ]]; then
    [[ $server_bin == "${server_file}/status-server" ]]
  else
    [[ $client_bin == "${client_file}/status-client" ]]
  fi
}
Install_package() (
  local mode=$1 action=$2 tmp src update_web binary destination
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  src="${tmp}/ServerStatus-master"
  wget -O "${tmp}/master.zip" "$bundle_link" || exit 1
  unzip -q "${tmp}/master.zip" -d "$tmp" || exit 1
  if is_rust "$mode"; then
    cargo build --release --locked --manifest-path "${src}/rust/Cargo.toml" \
      --target-dir "${tmp}/target" --bin "status-${mode}" || exit 1
    binary="${tmp}/target/release/status-${mode}"
    destination="${file}/${mode}/status-${mode}"
  else
    make -C "${src}/server" || exit 1
    binary="${src}/server/sergate"
    destination=$server_bin
  fi
  install -D -m 0755 "$binary" "${destination}.new" || exit 1
  mv -f "${destination}.new" "$destination" || exit 1
  if [[ $mode == client ]]; then
    if [[ $action == install ]]; then
      Modify_config_client
    fi
    Install_service client "${src}/service/status-client.service"
    exit 0
  fi
  if [[ $action == update ]]; then
    read -erp "同時更新網頁？將覆蓋 index.html、status.css 和 status.js [y/N]: " update_web
  else
    update_web=y
  fi
  if [[ $update_web == [Yy] ]]; then
    install -d -m 0755 "$web_file" || exit 1
    install -m 0644 "${src}/web/"{index.html,status.css,status.js} "$web_file/" || exit 1
  fi
  if [[ $action == install ]]; then
    Install_jq
    Write_server_config
    Write_server_config_conf
  fi
  Install_service server "${src}/service/status-server.service"
)
Download_Server_Status_client() {
  local staged
  mkdir -p "${client_file}" || exit 1
  staged=$(mktemp "${client_file}/.client.XXXXXX") || exit 1
  if ! wget -O "$staged" "${github_prefix}/clients/status-client.py"; then
    rm -f "$staged"
    echo -e "${Error} ServerStatus 用戶端下載失敗 !"
    exit 1
  fi
  mv -f "$staged" "${client_file}/status-client.py" || exit 1
}
Stop_service() {
  local name="status-$1"
  local legacy="/etc/init.d/${name}"
  if [[ -f "${unit_dir}/${name}.service" || -f "/usr/lib/systemd/system/${name}.service" ]]; then
    systemctl stop "${name}.service" || exit 1
    if [[ $2 == uninstall || -f "/usr/lib/systemd/system/${name}.service" ]]; then
      systemctl disable "${name}.service" || exit 1
      rm -f "/usr/lib/systemd/system/${name}.service" || exit 1
    fi
  fi
  if [[ -f "$legacy" ]]; then
    # 舊腳本也可能由使用者直接啟動，不受 systemd 跟蹤。
    if "$legacy" status >/dev/null; then
      "$legacy" stop || exit 1
    fi
    if command -v update-rc.d >/dev/null; then
      update-rc.d -f "$name" remove || exit 1
    elif command -v chkconfig >/dev/null; then
      chkconfig --del "$name" || exit 1
    fi
    rm -f "$legacy" || exit 1
  fi
  if [[ $2 == uninstall ]]; then
    rm -f "${unit_dir}/${name}.service" || exit 1
    systemctl daemon-reload || exit 1
  fi
}
Install_service() {
  local mode=$1 unit="status-$1.service" source=$2
  local config
  if [[ "$mode" == server ]]; then
    check_installed_server_status
    Read_config_server
    if [[ ! "$server_port" =~ ^[1-9][0-9]{3,4}$ ]] || ((server_port < 1024 || server_port > 65535)); then
      echo -e "${Error} 請先將 ${server_conf_1} 中的 PORT 設為 1024 到 65535。"
      exit 1
    fi
    config=$server_conf
  elif is_rust client; then
    check_installed_client_status
    config=$client_conf
  else
    [[ -x /usr/bin/python3 ]] || { echo -e "${Error} 請先安裝 Python 3。"; exit 1; }
    config="${client_file}/status-client.py"
    if [[ ! -f "$config" && -f "${file}/status-client.py" ]]; then
      mkdir -p "${client_file}" || exit 1
      mv "${file}/status-client.py" "$config" || exit 1
    fi
    check_installed_client_status
  fi

  getent group www-data >/dev/null || groupadd -r www-data || exit 1
  id -u www-data >/dev/null 2>&1 || useradd -r -g www-data -M -s "$(command -v nologin)" www-data || exit 1
  [[ $(id -u www-data) -gt 0 ]] || exit 1
  local staged
  staged=$(mktemp "${unit_dir}/.${unit}.XXXXXX") || exit 1
  if [[ -n "$source" ]]; then
    cp "$source" "$staged" || { rm -f "$staged"; exit 1; }
  elif ! wget -O "$staged" "${github_prefix}/service/${unit}"; then
    rm -f "$staged"
    exit 1
  fi
  if ! grep -qx 'User=www-data' "$staged" || ! grep -qx 'Group=www-data' "$staged"; then
    echo -e "${Error} ${unit} 未設定 www-data。"
    rm -f "$staged"
    exit 1
  fi
  if is_rust "$mode"; then
    if [[ $mode == server ]]; then
      sed -i 's|/server/sergate |/server/status-server |; /^ExecReload=/d' "$staged" || exit 1
    else
      sed -i "s|^ExecStart=.*|ExecStart=${client_bin} ${client_conf}|" "$staged" || exit 1
      chown root:root "$client_bin" && chmod 0755 "$client_bin" || exit 1
    fi
  fi
  chmod 0644 "$staged" || exit 1
  chown root:www-data "${file}/${mode}" "$config" || exit 1
  chmod 0750 "${file}/${mode}" || exit 1
  chmod 0640 "$config" || exit 1
  chown root:root "$file" || exit 1
  chmod 0755 "$file" || exit 1
  if [[ "$mode" == server ]]; then
    [[ ! -L "${web_file}/json" ]] || { echo -e "${Error} ${web_file}/json 不能是符號連結。"; exit 1; }
    chown root:root "$server_bin" "$web_file" "$server_conf_1" || exit 1
    chmod 0755 "$server_bin" "$web_file" || exit 1
    chmod 0600 "$server_conf_1" || exit 1
    server_port_s=$server_port
    Write_server_config_conf
  fi

  Stop_service "$mode" update
  if [[ "$mode" == server ]]; then
    rm -f "${web_file}/json/stats.json~" || exit 1
    install -d -o www-data -g www-data -m 0755 "${web_file}/json" || exit 1
  fi
  mv -f "$staged" "${unit_dir}/${unit}" || exit 1
  systemctl daemon-reload || exit 1
  systemctl enable "$unit" || exit 1
  systemctl start "$unit" || exit 1
}
Manage_service() {
  local unit="status-$1.service"
  if [[ ! -f "${unit_dir}/${unit}" ]]; then
    echo -e "${Error} 請先更新或遷移 ${unit} 到 systemd。"
    exit 1
  fi
  systemctl "$2" "$unit"
}
Installation_dependency() {
  local mode=$1
  if is_rust "$mode"; then
    case "$release" in
      centos) yum -y install cargo rust gcc unzip jq || exit 1 ;;
      debian) apt -y update && apt -y install cargo rustc gcc unzip jq || exit 1 ;;
      archlinux) pacman -S --needed --noconfirm rust gcc unzip jq || exit 1 ;;
    esac
    command -v cargo >/dev/null && [[ -x "$jq_file" ]] || {
      echo -e "${Error} Rust 版需要 Rust 1.75+、Cargo、C 編譯器、unzip 和 jq。"
      exit 1
    }
    return
  fi
  if [[ ${release} == "centos" ]]; then
    yum makecache
    yum -y install unzip
    [[ ${mode} == "client" ]] && yum -y install python3
    [[ ${mode} == "server" ]] && yum -y groupinstall "Development Tools"
  elif [[ ${release} == "debian" ]]; then
    apt -y update
    apt -y install unzip
    [[ ${mode} == "client" ]] && apt -y install python3
    [[ ${mode} == "server" ]] && apt -y install build-essential
  elif [[ ${release} == "archlinux" ]]; then
    pacman -Sy python python-pip unzip --noconfirm
    [[ ${mode} == "server" ]] && pacman -Sy base-devel --noconfirm
  fi
}
Write_server_config() {
  install -m 0600 /dev/null "$server_conf" || exit 1
  cat >"$server_conf" <<-EOF
{"servers":
 [
  {
   "username": "username01",
   "password": "password",
   "name": "Server 01",
   "type": "KVM",
   "host": "",
   "location": "Hong Kong",
   "disabled": false,
   "region": "HK"
  }
 ]
}
EOF
}
Write_server_config_conf() {
  printf 'PORT=%s\n' "$server_port_s" >"$server_conf_1" || exit 1
}
Read_config_client() {
  if is_rust client; then
    client_server=$("$jq_file" -er '.server' "$client_conf") || exit 1
    client_port=$("$jq_file" -er '.port' "$client_conf") || exit 1
    client_user=$("$jq_file" -er '.username' "$client_conf") || exit 1
    client_password=$("$jq_file" -er '.password' "$client_conf") || exit 1
    client_vnstat=$("$jq_file" -r '.vnstat' "$client_conf") || exit 1
    return
  fi
  client_text="$(sed 's/\"//g;s/,//g;s/ //g' "${client_file}/status-client.py") "
  client_server="$(echo -e "${client_text}" | grep "SERVER=" | awk -F "=" '{print $2}')"
  client_port="$(echo -e "${client_text}" | grep "PORT=" | awk -F "=" '{print $2}')"
  client_user="$(echo -e "${client_text}" | grep "USER=" | awk -F "=" '{print $2}')"
  client_password="$(echo -e "${client_text}" | grep "PASSWORD=" | awk -F "=" '{print $2}')"
  grep -q "NET_IN, NET_OUT = get_traffic_vnstat()" "${client_file}/status-client.py" && client_vnstat="true" || client_vnstat="false"
}
Read_config_server() {
  if [[ ! -e "${server_conf_1}" ]]; then
    server_port_s="35601"
    Write_server_config_conf
    server_port="35601"
  else
    server_port=$(sed -n 's/^PORT[[:space:]]*=[[:space:]]*//p' "$server_conf_1")
  fi
}
Set_server() {
  mode=$1
  [[ -z ${mode} ]] && mode="server"
  if [[ ${mode} == "server" ]]; then
    echo -e "請輸入 ServerStatus 伺服器端中網站要設定的 網域名稱[server]
預設為本機IP為網域名稱，例如輸入: toyoo.pw ，如果要使用本機IP，請留空直接按 Enter"
    read -erp "(預設: 本機IP):" server_s
    [[ -z "$server_s" ]] && server_s=""
  else
    echo -e "請輸入 ServerStatus 伺服器端的 IP/網域名稱[server]，請注意，如果你的網域名稱使用了CDN，請直接填寫IP"
    read -erp "(預設: 127.0.0.1):" server_s
    [[ -z "$server_s" ]] && server_s="127.0.0.1"
  fi

  echo && echo "	================================================"
  echo -e "	IP/網域名稱[server]: ${Red_background_prefix} ${server_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_server_http_port() {
  while true; do
    echo -e "請輸入 ServerStatus 伺服器端中網站要設定的 網域名稱/IP的埠[1-65535]（如果是網域名稱的話，一般用 80 埠）"
    read -erp "(預設: 8888):" server_http_port_s
    [[ -z "$server_http_port_s" ]] && server_http_port_s="8888"
    if [[ "$server_http_port_s" =~ ^[0-9]*$ ]]; then
      if [[ ${server_http_port_s} -ge 1 ]] && [[ ${server_http_port_s} -le 65535 ]]; then
        echo && echo "	================================================"
        echo -e "	埠: ${Red_background_prefix} ${server_http_port_s} ${Font_color_suffix}"
        echo "	================================================" && echo
        break
      else
        echo "輸入錯誤, 請輸入正確的埠。"
      fi
    else
      echo "輸入錯誤, 請輸入正確的埠。"
    fi
  done
}
Set_server_port() {
  local min_port=${1:-1024}
  while true; do
    echo -e "請輸入 ServerStatus 伺服器端監聽的埠[${min_port}-65535]（用於伺服器端接收用戶端訊息的埠，用戶端要填寫這個埠）"
    read -erp "(預設: 35601):" server_port_s
    [[ -z "$server_port_s" ]] && server_port_s="35601"
    if [[ "$server_port_s" =~ ^[1-9][0-9]{0,4}$ ]]; then
      if [[ ${server_port_s} -ge ${min_port} ]] && [[ ${server_port_s} -le 65535 ]]; then
        echo && echo "	================================================"
        echo -e "	埠: ${Red_background_prefix} ${server_port_s} ${Font_color_suffix}"
        echo "	================================================" && echo
        break
      else
        echo "輸入錯誤, 請輸入正確的埠。"
      fi
    else
      echo "輸入錯誤, 請輸入正確的埠。"
    fi
  done
}
Set_username() {
  mode=$1
  [[ -z ${mode} ]] && mode="server"
  if [[ ${mode} == "server" ]]; then
    echo -e "請輸入 ServerStatus 伺服器端要設定的使用者名稱[username]（英文字母/數字，不可與其他帳號重複）"
  else
    echo -e "請輸入 ServerStatus 伺服器端中對應設定的使用者名稱[username]（英文字母/數字，不可與其他帳號重複）"
  fi
  read -erp "(預設: 取消):" username_s
  [[ -z "$username_s" ]] && echo "已取消..." && exit 0
  echo && echo "	================================================"
  echo -e "	帳號[username]: ${Red_background_prefix} ${username_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_password() {
  mode=$1
  [[ -z ${mode} ]] && mode="server"
  if [[ ${mode} == "server" ]]; then
    echo -e "請輸入 ServerStatus 伺服器端要設定的密碼[password]（英文字母/數字，可重複）"
  else
    echo -e "請輸入 ServerStatus 伺服器端中對應設定的密碼[password]（英文字母/數字）"
  fi
  read -erp "(預設: doub.io):" password_s
  [[ -z "$password_s" ]] && password_s="doub.io"
  echo && echo "	================================================"
  echo -e "	密碼[password]: ${Red_background_prefix} ${password_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_vnstat() {
  echo -e "對於流量計算是否使用Vnstat每月自動清零？ [y/N]"
  read -erp "(預設: N):" isVnstat
  [[ -z "$isVnstat" ]] && isVnstat="n"
}
Set_name() {
  echo -e "請輸入 ServerStatus 伺服器端要設定的節點名稱[name]（支援中文，前提是你的系統和SSH工具支援中文輸入，僅僅是個名字）"
  read -erp "(預設: Server 01):" name_s
  [[ -z "$name_s" ]] && name_s="Server 01"
  echo && echo "	================================================"
  echo -e "	節點名稱[name]: ${Red_background_prefix} ${name_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_type() {
  echo -e "請輸入 ServerStatus 伺服器端要設定的節點虛擬化型別[type]（例如 OpenVZ / KVM）"
  read -erp "(預設: KVM):" type_s
  [[ -z "$type_s" ]] && type_s="KVM"
  echo && echo "	================================================"
  echo -e "	虛擬化型別[type]: ${Red_background_prefix} ${type_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_location() {
  echo -e "請輸入 ServerStatus 伺服器端要設定的節點位置[location]（支援中文，前提是你的系統和SSH工具支援中文輸入）"
  read -erp "(預設: Hong Kong):" location_s
  [[ -z "$location_s" ]] && location_s="Hong Kong"
  echo && echo "	================================================"
  echo -e "	節點位置[location]: ${Red_background_prefix} ${location_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_region() {
  echo -e "請輸入 ServerStatus 伺服器端要設定的節點地區程式碼[region]"
  read -erp "(預設: HK):" region_s
  [[ -z "$region_s" ]] && region_s="HK"
  while ! check_region; do
    read -erp "你輸入的節點地區不合法，請重新輸入：" region_s
  done
  echo && echo "	================================================"
  echo -e "	節點地區[region]: ${Red_background_prefix} ${region_s} ${Font_color_suffix}"
  echo "	================================================" && echo
}
Set_config_server() {
  Set_username "server"
  Set_password "server"
  Set_name
  Set_type
  Set_location
  Set_region
}
Set_config_client() {
  Set_server "client"
  Set_server_port 1
  Set_username "client"
  Set_password "client"
  Set_vnstat
}
Set_ServerStatus_server() {
  check_installed_server_status
  echo && echo -e " 你要做什麼？

 ${Green_font_prefix} 1.${Font_color_suffix} 新增 節點設定
 ${Green_font_prefix} 2.${Font_color_suffix} 刪除 節點設定
————————
 ${Green_font_prefix} 3.${Font_color_suffix} 修改 節點設定 - 節點使用者名稱
 ${Green_font_prefix} 4.${Font_color_suffix} 修改 節點設定 - 節點密碼
 ${Green_font_prefix} 5.${Font_color_suffix} 修改 節點設定 - 節點名稱
 ${Green_font_prefix} 6.${Font_color_suffix} 修改 節點設定 - 節點虛擬化
 ${Green_font_prefix} 7.${Font_color_suffix} 修改 節點設定 - 節點位置
 ${Green_font_prefix} 8.${Font_color_suffix} 修改 節點設定 - 節點區域
 ${Green_font_prefix} 9.${Font_color_suffix} 修改 節點設定 - 全部引數
————————
 ${Green_font_prefix} 10.${Font_color_suffix} 啟用/停用 節點設定
————————
 ${Green_font_prefix}11.${Font_color_suffix} 修改 伺服器端監聽埠" && echo
  read -erp "(預設: 取消):" server_num
  [[ -z "${server_num}" ]] && echo "已取消..." && exit 1
  if [[ ${server_num} == "1" ]]; then
    Add_ServerStatus_server
  elif [[ ${server_num} == "2" ]]; then
    Del_ServerStatus_server
  elif [[ ${server_num} == "3" ]]; then
    Modify_ServerStatus_server_username
  elif [[ ${server_num} == "4" ]]; then
    Modify_ServerStatus_server_password
  elif [[ ${server_num} == "5" ]]; then
    Modify_ServerStatus_server_name
  elif [[ ${server_num} == "6" ]]; then
    Modify_ServerStatus_server_type
  elif [[ ${server_num} == "7" ]]; then
    Modify_ServerStatus_server_location
  elif [[ ${server_num} == "8" ]]; then
    Modify_ServerStatus_server_region
  elif [[ ${server_num} == "9" ]]; then
    Modify_ServerStatus_server_all
  elif [[ ${server_num} == "10" ]]; then
    Modify_ServerStatus_server_disabled
  elif [[ ${server_num} == "11" ]]; then
    Read_config_server
    Set_server_port
    Write_server_config_conf
  else
    echo -e "${Error} 請輸入正確的數字[1-11]" && exit 1
  fi
  Manage_service server restart
}
List_ServerStatus_server() {
  conf_text=$(${jq_file} '.servers' ${server_conf} | ${jq_file} ".[]|.username" | sed 's/\"//g')
  conf_text_total=$(echo -e "${conf_text}" | wc -l)
  [[ ${conf_text_total} == "0" ]] && echo -e "${Error} 沒有發現 一個節點設定，請檢查 !" && exit 1
  conf_text_total_a=$((conf_text_total - 1))
  conf_list_all=""
  for ((integer = 0; integer <= conf_text_total_a; integer++)); do
    now_text=$(${jq_file} '.servers' ${server_conf} | ${jq_file} ".[${integer}]" | sed 's/\"//g;s/,$//g' | sed '$d;1d')
    now_text_username=$(echo -e "${now_text}" | grep "username" | awk -F ": " '{print $2}')
    now_text_password=$(echo -e "${now_text}" | grep "password" | awk -F ": " '{print $2}')
    now_text_name=$(echo -e "${now_text}" | grep "name" | grep -v "username" | awk -F ": " '{print $2}')
    now_text_type=$(echo -e "${now_text}" | grep "type" | awk -F ": " '{print $2}')
    now_text_location=$(echo -e "${now_text}" | grep "location" | awk -F ": " '{print $2}')
    now_text_region=$(echo -e "${now_text}" | grep "region" | awk -F ": " '{print $2}')
    now_text_disabled=$(echo -e "${now_text}" | grep "disabled" | awk -F ": " '{print $2}')
    if [[ ${now_text_disabled} == "false" ]]; then
      now_text_disabled_status="${Green_font_prefix}啟用${Font_color_suffix}"
    else
      now_text_disabled_status="${Red_font_prefix}停用${Font_color_suffix}"
    fi
    conf_list_all=${conf_list_all}"使用者名稱: ${Green_font_prefix}${now_text_username}${Font_color_suffix} 密碼: ${Green_font_prefix}${now_text_password}${Font_color_suffix} 節點名: ${Green_font_prefix}${now_text_name}${Font_color_suffix} 型別: ${Green_font_prefix}${now_text_type}${Font_color_suffix} 位置: ${Green_font_prefix}${now_text_location}${Font_color_suffix} 區域: ${Green_font_prefix}${now_text_region}${Font_color_suffix} 狀態: ${Green_font_prefix}${now_text_disabled_status}${Font_color_suffix}\n"
  done
  echo && echo -e "節點總數 ${Green_font_prefix}${conf_text_total}${Font_color_suffix}"
  echo -e "${conf_list_all}"
}
Add_ServerStatus_server() {
  Set_config_server
  Set_username_ch=$(grep '"username": "'"${username_s}"'"' ${server_conf})
  [[ -n "${Set_username_ch}" ]] && echo -e "${Error} 使用者名稱已被使用 !" && exit 1
  sed -i '3i\  },' ${server_conf}
  sed -i '3i\   "region": "'"${region_s}"'"' ${server_conf}
  sed -i '3i\   "disabled": false ,' ${server_conf}
  sed -i '3i\   "location": "'"${location_s}"'",' ${server_conf}
  sed -i '3i\   "host": "'"None"'",' ${server_conf}
  sed -i '3i\   "type": "'"${type_s}"'",' ${server_conf}
  sed -i '3i\   "name": "'"${name_s}"'",' ${server_conf}
  sed -i '3i\   "password": "'"${password_s}"'",' ${server_conf}
  sed -i '3i\   "username": "'"${username_s}"'",' ${server_conf}
  sed -i '3i\  {' ${server_conf}
  echo -e "${Info} 新增節點成功 ${Green_font_prefix}[ 節點名稱: ${name_s}, 節點使用者名稱: ${username_s}, 節點密碼: ${password_s} ]${Font_color_suffix} !"
}
Del_ServerStatus_server() {
  List_ServerStatus_server
  [[ "${conf_text_total}" == "1" ]] && echo -e "${Error} 節點設定僅剩 1個，不能刪除 !" && exit 1
  echo -e "請輸入要刪除的節點使用者名稱"
  read -erp "(預設: 取消):" del_server_username
  [[ -z "${del_server_username}" ]] && echo -e "已取消..." && exit 1
  del_username=$(cat -n ${server_conf} | grep '"username": "'"${del_server_username}"'"' | awk '{print $1}')
  if [[ -n ${del_username} ]]; then
    del_username_min=$((del_username - 1))
    del_username_max=$((del_username + 8))
    del_username_max_text=$(sed -n "${del_username_max}p" ${server_conf})
    del_username_max_text_last=${del_username_max_text:((${#del_username_max_text} - 1))}
    if [[ ${del_username_max_text_last} != "," ]]; then
      del_list_num=$((del_username_min - 1))
      sed -i "${del_list_num}s/,$//g" ${server_conf}
    fi
    sed -i "${del_username_min},${del_username_max}d" ${server_conf}
    echo -e "${Info} 節點刪除成功 ${Green_font_prefix}[ 節點使用者名稱: ${del_server_username} ]${Font_color_suffix} "
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_username() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_username
    Set_username_ch=$(grep '"username": "'"${username_s}"'"' ${server_conf})
    [[ -n "${Set_username_ch}" ]] && echo -e "${Error} 使用者名稱已被使用 !" && exit 1
    sed -i "${Set_username_num}"'s/"username": "'"${manually_username}"'"/"username": "'"${username_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點使用者名稱: ${manually_username}, 新節點使用者名稱: ${username_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_password() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_password
    Set_password_num_a=$((Set_username_num + 1))
    Set_password_num_text=$(sed -n "${Set_password_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_password_num_a}"'s/"password": "'"${Set_password_num_text}"'"/"password": "'"${password_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點密碼: ${Set_password_num_text}, 新節點密碼: ${password_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_name() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_name
    Set_name_num_a=$((Set_username_num + 2))
    Set_name_num_a_text=$(sed -n "${Set_name_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_name_num_a}"'s/"name": "'"${Set_name_num_a_text}"'"/"name": "'"${name_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點名稱: ${Set_name_num_a_text}, 新節點名稱: ${name_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_type() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_type
    Set_type_num_a=$((Set_username_num + 3))
    Set_type_num_a_text=$(sed -n "${Set_type_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_type_num_a}"'s/"type": "'"${Set_type_num_a_text}"'"/"type": "'"${type_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點虛擬化: ${Set_type_num_a_text}, 新節點虛擬化: ${type_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_location() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_location
    Set_location_num_a=$((Set_username_num + 5))
    Set_location_num_a_text=$(sed -n "${Set_location_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_location_num_a}"'s/"location": "'"${Set_location_num_a_text}"'"/"location": "'"${location_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點位置: ${Set_location_num_a_text}, 新節點位置: ${location_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_region() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_region
    Set_region_num_a=$((Set_username_num + 7))
    Set_region_num_a_text=$(sed -n "${Set_region_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_region_num_a}"'s/"region": "'"${Set_region_num_a_text}"'"/"region": "'"${region_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原節點地區: ${Set_region_num_a_text}, 新節點地區: ${region_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_all() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_username
    Set_password
    Set_name
    Set_type
    Set_location
    Set_region
    sed -i "${Set_username_num}"'s/"username": "'"${manually_username}"'"/"username": "'"${username_s}"'"/g' ${server_conf}
    Set_password_num_a=$((Set_username_num + 1))
    Set_password_num_text=$(sed -n "${Set_password_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_password_num_a}"'s/"password": "'"${Set_password_num_text}"'"/"password": "'"${password_s}"'"/g' ${server_conf}
    Set_name_num_a=$((Set_username_num + 2))
    Set_name_num_a_text=$(sed -n "${Set_name_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_name_num_a}"'s/"name": "'"${Set_name_num_a_text}"'"/"name": "'"${name_s}"'"/g' ${server_conf}
    Set_type_num_a=$((Set_username_num + 3))
    Set_type_num_a_text=$(sed -n "${Set_type_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_type_num_a}"'s/"type": "'"${Set_type_num_a_text}"'"/"type": "'"${type_s}"'"/g' ${server_conf}
    Set_location_num_a=$((Set_username_num + 5))
    Set_location_num_a_text=$(sed -n "${Set_location_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_location_num_a}"'s/"location": "'"${Set_location_num_a_text}"'"/"location": "'"${location_s}"'"/g' ${server_conf}
    Set_region_num_a=$((Set_username_num + 7))
    Set_region_num_a_text=$(sed -n "${Set_region_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    sed -i "${Set_region_num_a}"'s/"region": "'"${Set_region_num_a_text}"'"/"region": "'"${region_s}"'"/g' ${server_conf}
    echo -e "${Info} 修改成功。"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Modify_ServerStatus_server_disabled() {
  List_ServerStatus_server
  echo -e "請輸入要修改的節點使用者名稱"
  read -erp "(預設: 取消):" manually_username
  [[ -z "${manually_username}" ]] && echo -e "已取消..." && exit 1
  Set_username_num=$(cat -n ${server_conf} | grep '"username": "'"${manually_username}"'"' | awk '{print $1}')
  if [[ -n ${Set_username_num} ]]; then
    Set_disabled_num_a=$((Set_username_num + 6))
    Set_disabled_num_a_text=$(sed -n "${Set_disabled_num_a}p" ${server_conf} | sed 's/\"//g;s/,$//g' | awk -F ": " '{print $2}')
    if [[ ${Set_disabled_num_a_text} == "false" ]]; then
      disabled_s="true"
    else
      disabled_s="false"
    fi
    sed -i "${Set_disabled_num_a}"'s/"disabled": '"${Set_disabled_num_a_text}"'/"disabled": '"${disabled_s}"'/g' ${server_conf}
    echo -e "${Info} 修改成功 [ 原停用狀態: ${Set_disabled_num_a_text}, 新停用狀態: ${disabled_s} ]"
  else
    echo -e "${Error} 請輸入正確的節點使用者名稱 !" && exit 1
  fi
}
Set_ServerStatus_client() {
  check_installed_client_status
  Set_config_client
  Read_config_client
  Modify_config_client
  Manage_service client restart
}
Install_vnStat() (
  if [[ ${release} == "archlinux" ]]; then
    pacman -Sy vnstat --noconfirm
    systemctl enable vnstat
    systemctl start vnstat
    return 0
  elif [[ ${release} == "centos" ]]; then
    yum makecache
    yum -y install sqlite sqlite-devel
    yum -y groupinstall "Development Tools"
  elif [[ ${release} == "debian" ]]; then
    apt -y update
    apt -y install sqlite3 libsqlite3-dev build-essential
  fi
  local tmp
  tmp=$(mktemp -d) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp" || exit 1
  wget https://humdi.net/vnstat/vnstat-latest.tar.gz || exit 1
  tar zxf vnstat-latest.tar.gz || exit 1
  cd vnstat-*/ || exit 1
  ./configure --prefix=/usr --sysconfdir=/etc && make && make install || exit 1
  if ! vnstat -v >/dev/null 2>&1; then
    echo "編譯安裝vnStat失敗，請手動安裝vnStat"
    exit 1
  fi
  install -m 0644 examples/systemd/simple/vnstat.service /etc/systemd/system/ || exit 1
  systemctl daemon-reload || exit 1
  systemctl enable vnstat && systemctl start vnstat || exit 1
)
Modify_config_client_traffic() {
  [ -z ${isVnstat} ] && [[ ${client_vnstat_s} == "false" ]] && return
  if [[ ${isVnstat="y"} == [Yy] ]]; then
    vnstat -v >/dev/null 2>&1 || Install_vnStat || exit 1
    netName=$(awk '{i++; if( i>2 && ($2 != 0 && $10 != 0) ){print $1}}' /proc/net/dev | sed 's/^lo:$//g' | sed 's/^tun:$//g' | sed '/^$/d' | sed 's/^[\t]*//g' | sed 's/[:]*$//g')
    if [ -z "$netName" ]; then
      echo -e "獲取網絡卡名稱失敗，請在Github反饋"
      exit 1
    fi
    if [[ $netName =~ [[:space:]] ]]; then
      read -erp "檢測到多個網絡卡: ${netName}，請手動輸入網絡卡名稱" netName
    fi
    read -erp "請輸入每月流量歸零的日期(1~28)，預設為1(即每月1日): " time_N
    [[ -z "$time_N" ]] && time_N="1"
    while ! [[ $time_N =~ ^[0-9]*$ ]] || ((time_N < 1 || time_N > 28)); do
      read -erp "你輸入的日期不合法，請重新輸入: " time_N
    done
    sed -i "s/$(grep -w "MonthRotate" /etc/vnstat.conf)/MonthRotate $time_N/" /etc/vnstat.conf
    sed -i "s/$(grep -w "Interface" /etc/vnstat.conf)/Interface \"$netName\"/" /etc/vnstat.conf
    systemctl restart vnstat
    is_rust client && return 0
    if ! grep -q "NET_IN, NET_OUT = get_traffic_vnstat()" ${client_file}/status-client.py; then
      sed -i 's/\t/    /g' ${client_file}/status-client.py
      sed -i 's/NET_IN, NET_OUT = traffic.get_traffic()/NET_IN, NET_OUT = get_traffic_vnstat()/' ${client_file}/status-client.py
    fi
  elif ! is_rust client && grep -q "NET_IN, NET_OUT = get_traffic_vnstat()" ${client_file}/status-client.py; then
    sed -i 's/\t/    /g' ${client_file}/status-client.py
    sed -i 's/NET_IN, NET_OUT = get_traffic_vnstat()/NET_IN, NET_OUT = traffic.get_traffic()/' ${client_file}/status-client.py
  fi
}
Modify_config_client() {
  if is_rust client; then
    local staged vnstat=false
    if [[ $isVnstat == [Yy] ]]; then
      Modify_config_client_traffic
      vnstat=true
    fi
    staged=$(mktemp "${client_file}/.config.XXXXXX") || exit 1
    if ! printf '%s\n' "$password_s" | "$jq_file" -R --arg server "$server_s" \
      --argjson port "$server_port_s" --arg username "$username_s" --argjson vnstat "$vnstat" \
      '{server:$server,port:$port,username:$username,password:.,vnstat:$vnstat}' > "$staged"; then
      rm -f "$staged"
      exit 1
    fi
    if [[ -f $client_conf ]]; then
      chown root:www-data "$staged" && chmod 0640 "$staged" || exit 1
    fi
    mv -f "$staged" "$client_conf" || exit 1
    return
  fi
  sed -i 's/SERVER = "'"${client_server}"'"/SERVER = "'"${server_s}"'"/g' "${client_file}/status-client.py"
  sed -i "s/PORT = ${client_port}/PORT = ${server_port_s}/g" "${client_file}/status-client.py"
  sed -i 's/USER = "'"${client_user}"'"/USER = "'"${username_s}"'"/g' "${client_file}/status-client.py"
  sed -i 's/PASSWORD = "'"${client_password}"'"/PASSWORD = "'"${password_s}"'"/g' "${client_file}/status-client.py"
  Modify_config_client_traffic
}
Install_jq() {
  if [[ ! -e ${jq_file} ]]; then
    if [[ ${bit} == "x86_64" ]]; then
      jq_file="${file}/jq"
      wget "https://github.com/jqlang/jq/releases/download/jq-1.5/jq-linux64" -O "$jq_file" || exit 1
    elif [[ ${bit} == "i386" ]]; then
      jq_file="${file}/jq"
      wget "https://github.com/jqlang/jq/releases/download/jq-1.5/jq-linux32" -O "$jq_file" || exit 1
    else
      # ARM fallback to package manager
      [[ ${release} == "archlinux" ]] && pacman -Sy jq --noconfirm
      [[ ${release} == "centos" ]] && yum -y install jq
      [[ ${release} == "debian" ]] && apt -y install jq
      jq_file="/usr/bin/jq"
    fi
    [[ ! -e ${jq_file} ]] && echo -e "${Error} JQ解析器 下載失敗，請檢查 !" && exit 1
    chmod +x ${jq_file}
    echo -e "${Info} JQ解析器 安裝完成，繼續..."
  else
    echo -e "${Info} JQ解析器 已安裝，繼續..."
  fi
  if [[ ! -e ${region_json} ]]; then
    wget "https://raw.githubusercontent.com/michaelwittig/node-i18n-iso-countries/master/langs/en.json" -O "$region_json" || exit 1
    [[ ! -e ${region_json} ]] && echo -e "${Error} ISO 3166-1 json檔案下載失敗，請檢查！" && exit 1
  fi
}
Install_caddy() {
  echo
  echo -e "${Info} 是否由腳本自動設定HTTP服務(伺服器端的線上監控網站)，如果選擇 N，則請在其他HTTP服務中設定網站根目錄為：${Green_font_prefix}${web_file}${Font_color_suffix} [Y/n]"
  read -erp "(預設: Y 自動部署):" caddy_yn
  [[ -z "$caddy_yn" ]] && caddy_yn="y"
  if [[ "${caddy_yn}" == [Yy] ]]; then
    caddy_file="/etc/caddy/Caddyfile" # Where is the default Caddyfile specified in Archlinux?
    [[ ! -e /usr/bin/caddy ]] && {
      # https://caddyserver.com/docs/install
      if [[ ${release} == "debian" ]]; then
        apt install -y debian-keyring debian-archive-keyring apt-transport-https curl
        curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
        curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | tee /etc/apt/sources.list.d/caddy-stable.list
        apt update && apt install caddy
      elif [[ ${release} == "centos" ]]; then
        yum install yum-plugin-copr -y
        yum copr enable @caddy/caddy -y
        yum install caddy -y
      elif [[ ${release} == "archlinux" ]]; then
        pacman -Sy caddy --noconfirm
      fi
      [[ ! -e "/usr/bin/caddy" ]] && echo -e "${Error} Caddy安裝失敗，請手動部署，Web網頁檔案位置：${web_file}" && exit 1
      systemctl enable caddy
      echo "" >${caddy_file}
    }
    Set_server "server"
    Set_server_http_port
    cat >>${caddy_file} <<-EOF
http://${server_s}:${server_http_port_s} {
  root * ${web_file}
  encode gzip
  file_server
}
EOF
    systemctl restart caddy
  else
    echo -e "${Info} 請手動將 HTTP 服務的網站根目錄設為 ${web_file}。"
  fi
}
Install_ServerStatus_server() {
  [[ -e "$server_bin" ]] && echo -e "${Error} 檢測到 ServerStatus 伺服器端已安裝 !" && exit 1
  Choose_implementation server
  Set_server_port
  echo -e "${Info} 開始安裝/設定 相依套件..."
  Installation_dependency "server"
  Install_caddy
  echo -e "${Info} 開始下載/安裝..."
  Install_package server install
}
Install_ServerStatus_client() {
  [[ -e "$client_bin" ]] && echo -e "${Error} 檢測到 ServerStatus 用戶端已安裝 !" && exit 1
  Choose_implementation client
  check_sys
  echo -e "${Info} 開始設定 使用者設定..."
  Set_config_client
  echo -e "${Info} 開始安裝/設定 相依套件..."
  Installation_dependency "client"
  echo -e "${Info} 開始下載/安裝..."
  if is_rust client; then
    Install_package client install
    return
  fi
  Download_Server_Status_client
  Read_config_client
  Modify_config_client
  Install_service client
}
Update_ServerStatus_server() {
  check_installed_server_status
  Install_package server update
}
Update_ServerStatus_client() {
  check_installed_client_status
  if is_rust client; then
    Install_package client update
    return
  fi
  Read_config_client
  server_s=$client_server
  server_port_s=$client_port
  username_s=$client_user
  password_s=$client_password
  client_vnstat_s=$client_vnstat
  Download_Server_Status_client
  Read_config_client
  Modify_config_client
  Install_service client
}
Uninstall_ServerStatus_server() {
  check_installed_server_status
  echo "確定要解除安裝 ServerStatus 伺服器端(如果同時安裝了用戶端，則只會刪除伺服器端) ? [y/N]"
  echo
  read -erp "(預設: n):" unyn
  [[ -z ${unyn} ]] && unyn="n"
  if [[ ${unyn} == [Yy] ]]; then
    Stop_service server uninstall
    if [[ -e "$client_bin" ]]; then
      rm -rf "${server_file}"
      rm -rf "${web_file}"
    else
      rm -rf "${file}"
    fi
    if [[ -e "/usr/bin/caddy" ]]; then
      systemctl stop caddy
      systemctl disable caddy
      [[ ${release} == "debian" ]] && apt purge -y caddy
      [[ ${release} == "centos" ]] && yum -y remove caddy
      [[ ${release} == "archlinux" ]] && pacman -R caddy --noconfirm
    fi
    echo && echo "ServerStatus 解除安裝完成 !" && echo
  else
    echo && echo "解除安裝已取消..." && echo
  fi
}
Uninstall_ServerStatus_client() {
  check_installed_client_status
  echo "確定要解除安裝 ServerStatus 用戶端(如果同時安裝了伺服器端，則只會刪除用戶端) ? [y/N]"
  echo
  read -erp "(預設: n):" unyn
  [[ -z ${unyn} ]] && unyn="n"
  if [[ ${unyn} == [Yy] ]]; then
    Stop_service client uninstall
    if [[ -e "$server_bin" ]]; then
      rm -rf "${client_file}"
    else
      rm -rf "${file}"
    fi
    echo && echo "ServerStatus 解除安裝完成 !" && echo
  else
    echo && echo "解除安裝已取消..." && echo
  fi
}
View_ServerStatus_client() {
  check_installed_client_status
  Read_config_client
  clear && echo "————————————————————" && echo
  echo -e "  ServerStatus 用戶端設定資訊：

  IP \t: ${Green_font_prefix}${client_server}${Font_color_suffix}
  埠 \t: ${Green_font_prefix}${client_port}${Font_color_suffix}
  帳號 \t: ${Green_font_prefix}${client_user}${Font_color_suffix}
  密碼 \t: ${Green_font_prefix}${client_password}${Font_color_suffix}
  vnStat : ${Green_font_prefix}${client_vnstat}${Font_color_suffix}

————————————————————"
}
Update_Shell() {
  local staged
  staged=$(mktemp "${filepath}/.status.sh.XXXXXX") || exit 1
  if ! wget -O "$staged" "${github_prefix}/status.sh" || ! bash -n "$staged"; then
    rm -f "$staged"
    exit 1
  fi
  chmod 0755 "$staged" && mv -f "$staged" "$filepath/status.sh" || exit 1
  echo -e "${Info} 腳本已更新，請重新執行。"
}
menu_client() {
  echo && echo -e "  ServerStatus 一鍵安裝管理腳本 ${Red_font_prefix}[v${sh_ver}]${Font_color_suffix}
  -- Toyo | doub.io/shell-jc3 --
  --    Modified by APTX    --
 ${Green_font_prefix} 0.${Font_color_suffix} 升級腳本
 ————————————
 ${Green_font_prefix} 1.${Font_color_suffix} 安裝 用戶端
 ${Green_font_prefix} 2.${Font_color_suffix} 更新 用戶端
 ${Green_font_prefix} 3.${Font_color_suffix} 解除安裝 用戶端
————————————
 ${Green_font_prefix} 4.${Font_color_suffix} 啟動 用戶端
 ${Green_font_prefix} 5.${Font_color_suffix} 停止 用戶端
 ${Green_font_prefix} 6.${Font_color_suffix} 重新啟動 用戶端
————————————
 ${Green_font_prefix} 7.${Font_color_suffix} 修改用戶端設定
 ${Green_font_prefix} 8.${Font_color_suffix} 檢視 用戶端資訊
 ${Green_font_prefix} 9.${Font_color_suffix} 檢視 用戶端紀錄
————————————
 ${Green_font_prefix}10.${Font_color_suffix} 切換為 伺服器端選單" && echo
  if [[ ! -e "$client_bin" ]]; then
    echo -e " 目前狀態: 用戶端 ${Red_font_prefix}未安裝${Font_color_suffix}"
  elif systemctl is-active --quiet status-client.service; then
    echo -e " 目前狀態: 用戶端 ${Green_font_prefix}已啟動${Font_color_suffix}"
  else
    echo -e " 目前狀態: 用戶端 ${Red_font_prefix}未啟動${Font_color_suffix}"
  fi
  echo
  read -erp " 請輸入數字 [0-10]:" num
  case "$num" in
  0)
    Update_Shell
    ;;
  1)
    Install_ServerStatus_client
    ;;
  2)
    Update_ServerStatus_client
    ;;
  3)
    Uninstall_ServerStatus_client
    ;;
  4)
    Manage_service client start
    ;;
  5)
    Manage_service client stop
    ;;
  6)
    Manage_service client restart
    ;;
  7)
    Set_ServerStatus_client
    ;;
  8)
    View_ServerStatus_client
    ;;
  9)
    journalctl -fu status-client.service
    ;;
  10)
    menu_server
    ;;
  *)
    echo "請輸入正確數字 [0-10]"
    ;;
  esac
}
menu_server() {
  echo && echo -e "  ServerStatus 一鍵安裝管理腳本 ${Red_font_prefix}[v${sh_ver}]${Font_color_suffix}
  -- Toyo | doub.io/shell-jc3 --
  --    Modified by APTX    --
 ${Green_font_prefix} 0.${Font_color_suffix} 升級腳本
 ————————————
 ${Green_font_prefix} 1.${Font_color_suffix} 安裝 伺服器端
 ${Green_font_prefix} 2.${Font_color_suffix} 更新 伺服器端
 ${Green_font_prefix} 3.${Font_color_suffix} 解除安裝 伺服器端
————————————
 ${Green_font_prefix} 4.${Font_color_suffix} 啟動 伺服器端
 ${Green_font_prefix} 5.${Font_color_suffix} 停止 伺服器端
 ${Green_font_prefix} 6.${Font_color_suffix} 重新啟動 伺服器端
————————————
 ${Green_font_prefix} 7.${Font_color_suffix} 修改伺服器端設定
 ${Green_font_prefix} 8.${Font_color_suffix} 檢視 伺服器端資訊
 ${Green_font_prefix} 9.${Font_color_suffix} 檢視 伺服器端紀錄
————————————
 ${Green_font_prefix}10.${Font_color_suffix} 切換為 用戶端選單" && echo
  if [[ -e "$server_bin" ]]; then
    if systemctl is-active --quiet status-server.service; then
      echo -e " 目前狀態: 伺服器端 ${Green_font_prefix}已安裝${Font_color_suffix} 並 ${Green_font_prefix}已啟動${Font_color_suffix}"
    else
      echo -e " 目前狀態: 伺服器端 ${Green_font_prefix}已安裝${Font_color_suffix} 但 ${Red_font_prefix}未啟動${Font_color_suffix}"
    fi
  else
    echo -e " 目前狀態: 伺服器端 ${Red_font_prefix}未安裝${Font_color_suffix}"
  fi
  echo
  read -erp " 請輸入數字 [0-10]:" num
  case "$num" in
  0)
    Update_Shell
    ;;
  1)
    Install_ServerStatus_server
    ;;
  2)
    Update_ServerStatus_server
    ;;
  3)
    Uninstall_ServerStatus_server
    ;;
  4)
    Manage_service server start
    ;;
  5)
    Manage_service server stop
    ;;
  6)
    Manage_service server restart
    ;;
  7)
    Set_ServerStatus_server
    ;;
  8)
    List_ServerStatus_server
    ;;
  9)
    journalctl -fu status-server.service
    ;;
  10)
    menu_client
    ;;
  *)
    echo "請輸入正確數字 [0-10]"
    ;;
  esac
}
if [[ ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
  echo -e "${Error} ServerStatus 需要執行 systemd 的系統。"
  exit 1
fi
if [[ $2 == migrate ]]; then
  case "$1" in
    s) Install_service server "${filepath}/service/status-server.service" ;;
    c) Install_service client "${filepath}/service/status-client.service" ;;
    *) exit 1 ;;
  esac
  exit 0
fi
check_sys
action=$1
if [[ -n $action ]]; then
  if [[ $action == "s" ]]; then
    menu_server
  elif [[ $action == "c" ]]; then
    menu_client
  fi
else
  menu_client
fi
