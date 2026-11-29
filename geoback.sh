#!/usr/bin/env bash
# =============================================================================
#  GeoBack · IP 归位 —— Google「送中」拉回与保养
#  GeoBack: https://github.com/Kyoma1013/GeoBack
#  交流群: https://t.me/Impart_Chat
#
#  一键安装:
#    bash <(curl -fsSL https://raw.githubusercontent.com/Kyoma1013/GeoBack/main/geoback.sh)
#
#  用法（安装后可用全局命令 gb 或 geoback）:
#    gb          未安装时直接安装；已安装时打开菜单
#    gb -n       查看状态（模式、体检记录、日志）
#    gb -p       立即体检 IPv4 / IPv6
#    gb -r       立即在后台跑一轮全量养护
#    gb -l       实时查看日志（Ctrl+C 退出）
#    gb -s       暂停 / 恢复定时任务
#    gb -i       重新安装（重新体检、可换城市）
#    gb -v       更新 GeoBack（只更新代码，不重新体检，不动定时任务和模式）
#    gb -u       卸载（删除定时任务；加 --purge 连程序和数据一起删）
#
#  两种模式，每个协议族独立，完全按体检结果双向自动切换（不看天数）:
#    治疗  每 20 分钟全量一轮（每轮末尾体检）
#    保养  每 6 小时轻量一轮(2 个动作+体检) + 每 24 小时全量一轮，其余唤醒跳过
#
#    保养 → 治疗：任意一次体检出现 CN_LOCKED / DRIFT，立刻升级
#    治疗 → 保养：最近连续 3 次体检都是 OK（约 1 小时），视为已恢复，降级
#    体检失败（PROBE_FAIL，多为网络问题）不计入，既不升级也不打断连续 OK
#
#  选项:
#    --region CODE    手动指定城市代码（如 TW-Taipei），不给则按 IP 位置自动选
#    --family 4|6|both 只处理指定协议族（默认本机有的 v4/v6 都处理）
#    --dir PATH       安装目录，默认 /root/google_ip
#    --update         更新 GeoBack（保留数据）
#    -y, --yes        不询问，全部默认确认
#    --purge          配合 uninstall：同时删除程序目录和 ~/.ip-reanchor 数据
#
#  安装后本脚本会复制到 <安装目录>/geoback.sh，并创建全局命令 gb、geoback 指向它。
#
#  主要面向: Debian 12 (bookworm) / Debian 13 (trixie)
#  也兼容:   Ubuntu / CentOS 7+ / Rocky / Alma（需 root）
# =============================================================================

set -o pipefail

VERSION="v1.0.2"
VERSION_DATE="2026.11.29"
PAUSE_TAG="#GB_PAUSED# "

REPO_TARBALL="https://github.com/alexliyu7352/google_ip/archive/refs/heads/main.tar.gz"
INSTALL_DIR="/root/google_ip"
STATE_DIR="${REANCHOR_HOME:-$HOME/.ip-reanchor}"
MARK="# geoback"
GOOGLE_FORM="https://support.google.com/websearch/workflow/9308722"
CHAT_URL="https://t.me/Impart_Chat"
SELF_URL="https://raw.githubusercontent.com/Kyoma1013/GeoBack/main/geoback.sh"

MAINT_LIGHT_H=6     # 保养：轻量一轮的间隔（小时）
MAINT_FULL_H=24     # 保养：全量一轮的间隔（小时）
RECOVER_OK=3        # 治疗 → 保养：需要最近连续几次体检 OK（防单次误报来回跳）

CMD="install"
REGION_OVERRIDE=""
FAMILY_OVERRIDE=""
ASSUME_YES=0
DO_UPDATE=0
PURGE=0
UV=""

V4=""; V6=""
RA4=""; RA6=""; RD4=""; RD6=""
BIND4=""; BIND6=""
VERDICT4=""; VERDICT6=""

# ----------------------------------------------------------------------------- 输出
c_red=$'\033[31m'; c_grn=$'\033[32m'; c_ylw=$'\033[33m'; c_cyn=$'\033[36m'; c_bld=$'\033[1m'; c_dim=$'\033[2m'; c_rst=$'\033[0m'
c_bred=$'\033[91m'; c_bgrn=$'\033[92m'; c_bylw=$'\033[93m'; c_bmag=$'\033[95m'; c_bcyn=$'\033[96m'; c_ul=$'\033[4m'
step() { printf '\n%s==> %s%s\n' "$c_bld$c_cyn" "$*" "$c_rst"; }
info() { printf '  %s\n' "$*"; }
ok()   { printf '  %s✔%s %s\n' "$c_grn" "$c_rst" "$*"; }
warn() { printf '  %s!%s %s\n' "$c_ylw" "$c_rst" "$*"; }
die()  { printf '\n%s✘ %s%s\n' "$c_red" "$*" "$c_rst" >&2; exit 1; }

banner() {
    printf '%s' "$c_bld$c_cyn"
    printf '============================================================\n'
    printf '   GeoBack · IP 归位 —— Google「送中」拉回与保养\n'
    printf '   项目:   https://github.com/Kyoma1013/GeoBack\n'
    printf '   交流群: %s\n' "$CHAT_URL"
    printf '============================================================\n'
    printf '%s' "$c_rst"
}

confirm() {
    [ "$ASSUME_YES" = 1 ] && return 0
    local a
    # 没有可用终端（如 cron / 管道）时按默认确认，不卡住
    { true </dev/tty; } 2>/dev/null || return 0
    # read -p 的提示打印在 stderr，所以提示和输入都直接走 /dev/tty，不能屏蔽 stderr
    printf '  %s%s [Y/n]%s ' "$c_ylw" "$1" "$c_rst" >/dev/tty
    read -r a </dev/tty || return 0
    case "$a" in n|N|no|NO|No) return 1 ;; esac
    return 0
}

usage() {
    if [ -f "$0" ]; then
        awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"
        printf '\n版本 %s (%s)\n' "$VERSION" "$VERSION_DATE"
    else
        echo "用法见: https://github.com/Kyoma1013/GeoBack （或安装后运行 bash /root/google_ip/geoback.sh --help）"
    fi
    exit 0
}

# ----------------------------------------------------------------------------- 参数
parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            install|status|uninstall|menu) CMD="$1" ;;
            -i)         CMD=install ;;
            -n)         CMD=status ;;
            -p|probe)   CMD=probe ;;
            -r|run)     CMD=runnow ;;
            -l|log|logs) CMD=logs ;;
            -s|pause)   CMD=toggle ;;
            -u)         CMD=uninstall ;;
            -v|update)  CMD=update; DO_UPDATE=1 ;;
            --region)   REGION_OVERRIDE="${2:-}"; shift ;;
            --region=*) REGION_OVERRIDE="${1#*=}" ;;
            --family)   FAMILY_OVERRIDE="${2:-}"; shift ;;
            --family=*) FAMILY_OVERRIDE="${1#*=}" ;;
            --dir)      INSTALL_DIR="${2:-}"; shift ;;
            --dir=*)    INSTALL_DIR="${1#*=}" ;;
            --update)   DO_UPDATE=1 ;;
            --purge)    PURGE=1 ;;
            -y|--yes)   ASSUME_YES=1 ;;
            -h|--help|help) usage ;;
            *) die "未知参数: $1（--help 查看用法）" ;;
        esac
        shift
    done
    case "$FAMILY_OVERRIDE" in ""|4|6|both) ;; *) die "--family 只能是 4 / 6 / both" ;; esac
    [ -n "$INSTALL_DIR" ] || die "--dir 不能为空"
}

need_root() { [ "$(id -u)" = 0 ] || die "请用 root 运行（sudo -i 后再执行）"; }

# ----------------------------------------------------------------------------- 系统依赖
install_pkgs() {
    local pm="" missing=() pkgs=()
    if command -v apt-get >/dev/null 2>&1; then pm=apt
    elif command -v dnf >/dev/null 2>&1; then pm=dnf
    elif command -v yum >/dev/null 2>&1; then pm=yum
    fi

    command -v curl    >/dev/null 2>&1 || missing+=(curl)
    command -v tar     >/dev/null 2>&1 || missing+=(tar)
    command -v gzip    >/dev/null 2>&1 || missing+=(gzip)
    command -v crontab >/dev/null 2>&1 || missing+=(crontab)
    # Debian 精简镜像可能没有根证书，curl 访问 https 会失败
    [ -s /etc/ssl/certs/ca-certificates.crt ] || [ -s /etc/pki/tls/certs/ca-bundle.crt ] \
        || missing+=(ca-certificates)

    if [ ${#missing[@]} -eq 0 ]; then ok "curl / tar / crontab / 根证书 都已就绪"; return; fi
    [ -n "$pm" ] || die "缺少 ${missing[*]}，且找不到 apt/dnf/yum，请手动安装"

    local m
    for m in "${missing[@]}"; do
        if [ "$m" = crontab ]; then
            [ "$pm" = apt ] && pkgs+=(cron) || pkgs+=(cronie)
        else
            pkgs+=("$m")
        fi
    done
    [[ " ${pkgs[*]} " == *" ca-certificates "* ]] || pkgs+=(ca-certificates)
    info "安装: ${pkgs[*]}"
    if [ "$pm" = apt ]; then
        apt-get update -qq || warn "apt-get update 有报错，继续尝试安装（失败请先修复软件源）"
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${pkgs[@]}" \
            || die "apt 安装失败：请先确认 apt-get update 正常（/etc/apt/sources.list 或 /etc/apt/sources.list.d/debian.sources）"
    else
        if ! $pm install -y "${pkgs[@]}"; then
            if grep -q 'release 7' /etc/centos-release 2>/dev/null; then
                die "yum 安装失败。CentOS 7 已停止维护，需先把软件源换到 vault：
  sed -i -e 's|^mirrorlist=|#mirrorlist=|' -e 's|^#\{0,1\}baseurl=http://mirror.centos.org|baseurl=http://vault.centos.org|' /etc/yum.repos.d/CentOS-*.repo
  yum clean all && yum makecache
然后重新运行本脚本"
            fi
            die "$pm 安装失败"
        fi
    fi
    ok "系统依赖已安装"
}

ensure_cron_service() {
    local svc
    if command -v systemctl >/dev/null 2>&1; then
        for svc in crond cron; do
            if systemctl list-unit-files "$svc.service" 2>/dev/null | grep -q "^$svc.service"; then
                systemctl enable "$svc" >/dev/null 2>&1
                systemctl start "$svc" >/dev/null 2>&1
                if systemctl is-active --quiet "$svc"; then ok "定时服务 $svc 运行中"; return; fi
            fi
        done
    fi
    for svc in crond cron; do
        service "$svc" start >/dev/null 2>&1 && { ok "定时服务 $svc 已启动"; return; }
    done
    warn "没能确认 cron 服务在运行，请手动检查（systemctl status crond 或 cron）"
}

ensure_uv() {
    if command -v uv >/dev/null 2>&1; then UV="$(command -v uv)"
    elif [ -x "$HOME/.local/bin/uv" ]; then UV="$HOME/.local/bin/uv"
    else
        info "安装 uv ..."
        curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1 || die "uv 安装失败"
        [ -x "$HOME/.local/bin/uv" ] || die "uv 安装后找不到 $HOME/.local/bin/uv"
        UV="$HOME/.local/bin/uv"
        grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
    fi
    ok "uv: $UV"
}

fetch_code() {
    if [ -f "$INSTALL_DIR/reanchor.py" ] && [ "$DO_UPDATE" = 0 ]; then
        ok "已存在 $INSTALL_DIR（要更新代码加 --update）"
        return
    fi
    mkdir -p "$INSTALL_DIR" || die "无法创建 $INSTALL_DIR"
    curl -fsSL "$REPO_TARBALL" | tar xz -C "$INSTALL_DIR" --strip-components=1 \
        || die "下载项目失败（检查到 github.com 的网络）"
    [ -f "$INSTALL_DIR/reanchor.py" ] || die "下载后找不到 reanchor.py"
    ok "代码已下载到 $INSTALL_DIR"
}

uv_sync() {
    (cd "$INSTALL_DIR" && "$UV" sync) || die "uv sync 失败"
    ok "Python 依赖已安装"
}

patch_zh_traditional() {
    # 台湾/香港/澳门区域用 zh-TW/zh-HK，地图本地词改成繁体，更像当地人（幂等）
    sed -i -e 's/附近的便利店/附近的便利商店/' -e 's/附近的咖啡店/附近的咖啡廳/' \
           -e 's/附近的药店/附近的藥局/'     -e 's/附近的停车场/附近的停車場/' \
           -e 's/附近的邮局/附近的郵局/'     -e 's/附近的面包店/附近的麵包店/' \
           "$INSTALL_DIR/reanchor.py"
}

run_py() { (cd "$INSTALL_DIR" && "$UV" run -q python reanchor.py "$@" 2>&1); }

# ----------------------------------------------------------------------------- 出口 IP 与区域
detect_ips() {
    V4=$(curl -4 -s --max-time 8 https://api.ip.sb/ip 2>/dev/null | tr -d '[:space:]')
    [[ "$V4" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || V4=""
    V6=$(curl -6 -s --max-time 8 https://api.ip.sb/ip 2>/dev/null | tr -d '[:space:]')
    [[ "$V6" == *:* && "$V6" =~ ^[0-9a-fA-F:]+$ ]] || V6=""
    [ -n "$V4" ] && ok "IPv4 出口: $V4" || info "IPv4: 无"
    [ -n "$V6" ] && ok "IPv6 出口: $V6" || info "IPv6: 无"
    [ -n "$V4$V6" ] || die "IPv4 和 IPv6 都检测不到出口，检查网络"
}

# 多个公网 IPv6 时锁定出口地址，避免每轮换源地址导致人设/住址/Cookie 跟着变
detect_bind() {
    command -v ip >/dev/null 2>&1 || return
    if [ -n "$V6" ]; then
        local list n
        list=$(ip -6 addr show scope global 2>/dev/null | grep inet6 | grep -v -E 'temporary|deprecated' \
               | awk '{print $2}' | cut -d/ -f1 | grep -v -i -E '^f[cd]')
        n=$(printf '%s\n' "$list" | grep -c .)
        if [ "$n" -gt 1 ] && printf '%s\n' "$list" | grep -qix "$V6"; then
            BIND6="--bind $V6"
            info "检测到 $n 个公网 IPv6，养护将锁定 $V6"
        fi
    fi
}

# $1=ip  输出两行：区域参数 / 说明
pick_region() {
    local ip="$1" json
    if [ -n "$REGION_OVERRIDE" ]; then
        printf '%s\n%s\n' "--region $REGION_OVERRIDE" "手动指定 $REGION_OVERRIDE"
        return
    fi
    json=$(curl -s --max-time 10 "https://ipinfo.io/$ip/json" 2>/dev/null)
    (cd "$INSTALL_DIR" && IPINFO_JSON="$json" "$UV" run -q python - <<'PY'
import json, math, os, sys
regions = json.load(open("regions.json", encoding="utf-8"))["regions"]
try:
    info = json.loads(os.environ.get("IPINFO_JSON") or "{}")
    lat, lon = (float(x) for x in info["loc"].split(","))
    cc = (info.get("country") or "").upper()
    assert cc
except Exception:
    print("FAIL"); print("ipinfo.io 查询失败"); sys.exit(0)

def km(a1, o1, a2, o2):
    p = math.pi / 180
    h = (math.sin((a2 - a1) * p / 2) ** 2
         + math.cos(a1 * p) * math.cos(a2 * p) * math.sin((o2 - o1) * p / 2) ** 2)
    return 12742 * math.asin(math.sqrt(h))

where = f"{info.get('city') or '?'}, {cc}（{info.get('org') or ''}）"
same = [r for r in regions if r["gl"].upper() == cc]
if same:
    best = min(same, key=lambda r: km(lat, lon, r["lat"], r["lon"]))
    d = km(lat, lon, best["lat"], best["lon"])
    if d <= 300:
        print(f"--region {best['code']}")
        print(f"{where} → 内置城市 {best['code']}（约 {d:.0f} km）")
    else:
        print(f"--lat={lat} --lon={lon} --gl {cc} --hl {best['hl']}")
        print(f"{where} → 最近内置城市 {best['code']} 相距 {d:.0f} km，改用坐标 {lat},{lon}")
else:
    print(f"--lat={lat} --lon={lon} --gl {cc}")
    print(f"{where} → 内置表无该国家，用坐标 {lat},{lon}（语言借最近城市）")
PY
    )
}

resolve_regions() {
    local out
    if [ -n "$REGION_OVERRIDE" ]; then
        grep -q "\"code\": \"$REGION_OVERRIDE\"" "$INSTALL_DIR/regions.json" \
            || die "未知城市代码 $REGION_OVERRIDE（查看列表: cd $INSTALL_DIR && $UV run python reanchor.py regions）"
    fi
    if [ -n "$V4" ]; then
        out=$(pick_region "$V4"); RA4=$(sed -n 1p <<<"$out"); RD4=$(sed -n 2p <<<"$out")
        case "$RA4" in --region*|--lat*) ;; *) die "查不到 IPv4 位置，请用 --region 手动指定（如 --region US-Los_Angeles）
$out" ;; esac
        ok "IPv4 位置: $RD4"
    fi
    if [ -n "$V6" ]; then
        out=$(pick_region "$V6"); RA6=$(sed -n 1p <<<"$out"); RD6=$(sed -n 2p <<<"$out")
        case "$RA6" in --region*|--lat*) ;; *) die "查不到 IPv6 位置，请用 --region 手动指定（如 --region TW-Taipei）
$out" ;; esac
        ok "IPv6 位置: $RD6"
    fi
}

# ----------------------------------------------------------------------------- 体检
parse_verdict() { sed -n 's/.*\[PROBE\] \[[^]]*\] \([A-Z_]*\).*/\1/p' | tail -n 1; }

probe_all() {
    local out
    if [ -n "$V4" ]; then
        # shellcheck disable=SC2086
        out=$(run_py probe $RA4 --ip-version 4)
        VERDICT4=$(parse_verdict <<<"$out"); [ -n "$VERDICT4" ] || VERDICT4="PROBE_FAIL"
        show_verdict 4 "$VERDICT4" "$out"
    fi
    if [ -n "$V6" ]; then
        # shellcheck disable=SC2086
        out=$(run_py probe $RA6 --ip-version 6)
        VERDICT6=$(parse_verdict <<<"$out"); [ -n "$VERDICT6" ] || VERDICT6="PROBE_FAIL"
        show_verdict 6 "$VERDICT6" "$out"
    fi
}

show_verdict() {
    local line
    line=$(grep '\[PROBE\]' <<<"$3" | tail -n 1 | sed 's/.*\[PROBE\] \[[^]]*\] //')
    [ -n "$line" ] || line=$(tail -n 3 <<<"$3")
    case "$2" in
        OK)        ok   "IPv$1: $line" ;;
        CN_LOCKED) printf '  %s✘%s IPv%s: %s\n' "$c_red" "$c_rst" "$1" "$line" ;;
        *)         warn "IPv$1: $line" ;;
    esac
}

# ----------------------------------------------------------------------------- 定时任务
# 每个协议族一条任务，每 20 分钟唤醒一次本脚本的 tick（v4 在 :00/:20/:40，v6 在 :10/:30/:50），
# 当前是治疗还是保养、这次跑不跑、跑多少，全由 tick 按状态文件和体检历史决定。
cron_line() { # $1=fam
    local fam="$1" ra bind sched
    if [ "$fam" = 4 ]; then ra="$RA4"; bind="$BIND4"; sched="*/20 * * * *"
    else ra="$RA6"; bind="$BIND6"; sched="10-59/20 * * * *"; fi
    printf '%s bash %s/geoback.sh tick %s %s%s >/dev/null 2>&1 %s-v%s\n' \
        "$sched" "$INSTALL_DIR" "$fam" "$ra" "${bind:+ $bind}" "$MARK" "$fam"
}

mode_file() { echo "$STATE_DIR/geoback_mode_v$1"; }
get_mode()  { local m; m=$(cat "$(mode_file "$1")" 2>/dev/null); [ "$m" = maint ] && echo maint || echo treat; }

# 输出 "最近一次有效体检结论 尾部连续OK次数"；PROBE_FAIL 跳过不计。无记录输出 "NONE 0"
probe_tail() { # $1=fam
    grep -s "\"ip_version\": \"$1\"" "$STATE_DIR/probe_history.jsonl" | tail -n 50 \
        | sed -n 's/.*"verdict": "\([A-Z_]*\).*/\1/p' | tac \
        | awk '$1=="PROBE_FAIL"{next} !seen{last=$1; seen=1} $1=="OK"{s++; next} {exit}
               END{print (seen ? last : "NONE"), s+0}'
}

# 本脚本写过的行 + 手动加的 reanchor 行，都视为要替换的旧任务
OUR_CRON_RE='# geoback|geoback\.sh tick|ip-reanchor-oneclick|oneclick\.sh tick|reanchor\.py run'

remove_cron_lines() {
    local cur
    cur=$(crontab -l 2>/dev/null)
    if grep -Eq "$OUR_CRON_RE" <<<"$cur"; then
        grep -Ev "$OUR_CRON_RE" <<<"$cur" | crontab -
        return 0
    fi
    return 1
}

write_cron() { # 参数: 协议族列表
    local cur fam lines=""
    cur=$(crontab -l 2>/dev/null | grep -Ev "$OUR_CRON_RE")
    if crontab -l 2>/dev/null | grep -Eq "$OUR_CRON_RE"; then
        info "已移除旧的定时任务，换成新的"
    fi
    for fam in "$@"; do lines+="$(cron_line "$fam")"$'\n'; done
    { [ -n "$cur" ] && printf '%s\n' "$cur"; printf '%s' "$lines"; } | crontab - || die "写入 crontab 失败"
    ok "定时任务已写入："
    crontab -l | grep "$MARK" | sed 's/^/      /'
}

# 安装时把自己放到安装目录，供 cron 的 tick 和以后的 status 使用
#   bash geoback.sh            → $0 是文件，直接复制
#   bash <(curl ...) / curl|bash → $0 不是普通文件，从 GitHub 重新下载一份
#   --update                   → 一律从 GitHub 拉最新版
install_self() {
    local dst="$INSTALL_DIR/geoback.sh"
    if [ "$DO_UPDATE" = 1 ] || ! [ -f "$0" ]; then
        curl -fsSL "$SELF_URL" -o "$dst.tmp" && [ -s "$dst.tmp" ] && mv -f "$dst.tmp" "$dst" \
            || { rm -f "$dst.tmp"; die "下载 geoback.sh 失败：$SELF_URL"; }
    elif ! [ "$0" -ef "$dst" ]; then
        cp -f "$0" "$dst" || die "无法复制脚本到 $dst"
    fi
    chmod +x "$dst"
    link_commands "$dst"
}

# 全局命令 gb / geoback：任何目录下都能用。已被别的程序占用的名字不覆盖
link_commands() {
    local dst="$1" name
    for name in geoback gb; do
        local p="/usr/local/bin/$name"
        if [ -e "$p" ] && ! [ -L "$p" ]; then
            warn "$p 已被其他程序占用，跳过（可用 bash $dst）"; continue
        fi
        if [ -L "$p" ] && ! [ "$(readlink -f "$p")" = "$(readlink -f "$dst")" ] \
           && ! readlink "$p" | grep -q 'geoback'; then
            warn "$p 指向其他程序，跳过"; continue
        fi
        ln -sf "$dst" "$p" 2>/dev/null || warn "没能创建 $p"
    done
}

trial_run() { # $1=fam
    local fam="$1" ra bind out
    if [ "$fam" = 4 ]; then ra="$RA4"; bind="$BIND4"; else ra="$RA6"; bind="$BIND6"; fi
    info "IPv$fam 试跑 1 个动作（几秒钟）..."
    # shellcheck disable=SC2086
    out=$(run_py run $ra --ip-version "$fam" $bind --actions 1 --fast --no-probe)
    grep -E '\[(EXEC|WARN|ERROR)' <<<"$out" | sed 's/.*\] \[[^]]*\] /      /'
    if grep -Eq 'HTTP [23][0-9]{2}' <<<"$out"; then ok "IPv$fam 试跑正常"
    else warn "IPv$fam 试跑没拿到 HTTP 2xx/3xx，仍会写入定时任务，稍后用 status 看日志"; fi
}

# ----------------------------------------------------------------------------- 命令
cmd_install() {
    need_root
    step "1/7 系统依赖";         install_pkgs; ensure_cron_service
    step "2/7 安装 uv";          ensure_uv
    step "3/7 下载程序";         fetch_code
    step "4/7 安装 Python 依赖"; uv_sync; patch_zh_traditional
    step "5/7 检测出口 IP 与位置"; detect_ips; detect_bind; resolve_regions
    step "6/7 体检（Google 跳转 / YouTube Premium / YouTube Music）"; probe_all

    # ---- 按本次体检决定每个协议族的起始模式（之后由 tick 按体检结果双向自动切换）
    local fams=() f v mode treated=()
    case "$FAMILY_OVERRIDE" in
        4)       [ -n "$V4" ] && fams=(4) || die "本机没有 IPv4 出口" ;;
        6)       [ -n "$V6" ] && fams=(6) || die "本机没有 IPv6 出口" ;;
        both|"") [ -n "$V4" ] && fams+=(4); [ -n "$V6" ] && fams+=(6) ;;
    esac

    step "7/7 养护计划"
    for f in "${fams[@]}"; do
        if [ "$f" = 4 ]; then v="$VERDICT4"; else v="$VERDICT6"; fi
        case "$v" in
            CN_LOCKED*|DRIFT*) mode=treat; treated+=("$f")
                printf '  %sIPv%s  治疗%s  每 20 分钟全量一轮，直到连续 %s 次体检 OK 再降为保养\n' \
                    "$c_red" "$f" "$c_rst" "$RECOVER_OK" ;;
            *) mode=maint
                printf '  %sIPv%s  保养%s  每 %s 小时轻量一轮 + 每 %s 小时全量一轮，体检一出现送中立刻升级为治疗\n' \
                    "$c_grn" "$f" "$c_rst" "$MAINT_LIGHT_H" "$MAINT_FULL_H"
                [ "$v" = PROBE_FAIL ] && warn "IPv$f 本次体检失败，先按保养；之后体检若发现送中会自动升级" ;;
        esac
        if [ "$f" = 4 ]; then MODE4="$mode"; else MODE6="$mode"; fi
    done
    confirm "按以上计划写入定时任务？" || die "已取消"

    install_self
    rm -f "$INSTALL_DIR/oneclick.sh"   # 改名前（oneclick）留下的旧副本
    mkdir -p "$STATE_DIR"
    for f in "${fams[@]}"; do
        # 重新安装：清掉旧的保养计时和旧版遗留标记，按本次体检重新开始
        rm -f "$STATE_DIR/geoback_maint_v$f" \
              "$STATE_DIR/oneclick_escalated_v$f" "$STATE_DIR/oneclick_mode_v$f" "$STATE_DIR/oneclick_maint_v$f"
        if [ "$f" = 4 ]; then echo "$MODE4" > "$(mode_file 4)"; else echo "$MODE6" > "$(mode_file 6)"; fi
    done
    for f in "${fams[@]}"; do trial_run "$f"; done
    write_cron "${fams[@]}"

    step "完成"
    info "约 30 分钟后查看运行情况：  ${c_bld}gb -n${c_rst}    打开菜单：  ${c_bld}gb${c_rst}"
    info "（gb 等同于 bash $INSTALL_DIR/geoback.sh，任何目录下都能用）"
    info "定时任务不要删：拉回后也要靠保养维持，停掉可能慢慢滑回 CN。"
    info "有问题或想交流效果：交流群 $CHAT_URL"
    if [ ${#treated[@]} -gt 0 ]; then
        echo
        info "${c_bld}还有一件事：${c_rst}到 Google 提交 IP 更正（与脚本并行，当保底）"
        info "  $GOOGLE_FORM"
        for f in "${treated[@]}"; do
            [ "$f" = 4 ] && info "  IP 填 $V4"
            [ "$f" = 6 ] && info "  IP 填 $V6"
        done
        info "  国家填这台服务器实际所在的国家/地区"
        echo
        warn "拉回之前，别让人在国内的手机用这个 IP 当代理出口，否则会继续被往中国喂。"
        warn "预期以周为单位看结果；IPv6 常按整段判定，1–2 周仍 CN_LOCKED 就考虑让 Google 流量走 IPv4。"
    fi
}

# ----------------------------------------------------------------------------- 保养调度（cron 调用）
# 用法: geoback.sh tick <4|6> <reanchor 的区域参数...>
tick_log() { # $1=fam $2=msg
    mkdir -p "$STATE_DIR"
    printf '[%s UTC] [INFO ] [geoback-v%s] %s\n' "$(date -u '+%F %T')" "$1" "$2" >> "$STATE_DIR/reanchor.log"
}

cmd_tick() {
    local fam="$1"; shift
    case "$fam" in 4|6) ;; *) echo "tick: 协议族必须是 4 或 6" >&2; exit 2 ;; esac
    local dir
    dir=$(dirname "$(readlink -f "$0")") || exit 1   # 经 gb / geoback 软链调用时也能找到安装目录
    cd "$dir" || exit 1
    # 直接用 venv 里的 python，不经过 uv run：少一个常驻进程，启动也更快
    local -a PY
    if [ -x "$dir/.venv/bin/python" ]; then PY=("$dir/.venv/bin/python")
    elif [ -x "$HOME/.local/bin/uv" ]; then PY=("$HOME/.local/bin/uv" run python)
    else tick_log "$fam" "找不到 .venv/bin/python 和 uv，跳过"; exit 1; fi
    mkdir -p "$STATE_DIR"

    local st="$STATE_DIR/geoback_maint_v$fam" mode last streak now

    mode=$(get_mode "$fam")
    read -r last streak < <(probe_tail "$fam")
    [[ "$streak" =~ ^[0-9]+$ ]] || streak=0
    now=$(date +%s)

    # ---- 状态切换：只看体检结果，不看天数
    if [ "$mode" = maint ] && [[ "$last" == CN_LOCKED || "$last" == DRIFT ]]; then
        mode=treat
        echo treat > "$(mode_file "$fam")"
        tick_log "$fam" "保养 → 治疗：最近体检 $last，改为每 20 分钟全量"
    elif [ "$mode" = treat ] && [ "$streak" -ge "$RECOVER_OK" ]; then
        mode=maint
        echo maint > "$(mode_file "$fam")"
        echo "$now $now" > "$st"   # 刚治疗完，从现在起按保养节奏计时
        tick_log "$fam" "治疗 → 保养：已连续 $streak 次体检 OK，判定恢复"
    fi

    # ---- 治疗：每次唤醒都全量一轮（--no-maintain 关掉 reanchor 自带的按天数降频）
    if [ "$mode" = treat ]; then
        exec "${PY[@]}" reanchor.py run "$@" --ip-version "$fam" --no-maintain
    fi

    # ---- 保养：每 MAINT_FULL_H 小时全量一轮，其间每 MAINT_LIGHT_H 小时轻量一轮，其余唤醒直接跳过
    local lf=0 ll=0
    [ -f "$st" ] && read -r lf ll < "$st"
    [[ "$lf" =~ ^[0-9]+$ ]] || lf=0
    [[ "$ll" =~ ^[0-9]+$ ]] || ll=0
    if (( now - lf >= MAINT_FULL_H * 3600 )); then
        echo "$now $now" > "$st"
        tick_log "$fam" "保养：全量一轮（每 ${MAINT_FULL_H} 小时）"
        exec "${PY[@]}" reanchor.py run "$@" --ip-version "$fam" --no-maintain
    elif (( now - ll >= MAINT_LIGHT_H * 3600 )); then
        echo "$lf $now" > "$st"
        tick_log "$fam" "保养：轻量一轮（2 个动作 + 体检，每 ${MAINT_LIGHT_H} 小时）"
        exec "${PY[@]}" reanchor.py run "$@" --ip-version "$fam" --actions 2 --no-maintain
    fi
    exit 0
}

# ----------------------------------------------------------------------------- 菜单与快捷命令
is_installed()   { [ -f "$INSTALL_DIR/reanchor.py" ] && [ -f "$INSTALL_DIR/geoback.sh" ]; }
need_installed() {
    [ -f "$INSTALL_DIR/reanchor.py" ] && [ -x "$INSTALL_DIR/.venv/bin/python" ] \
        || die "还没安装，先运行：gb -i（或 bash geoback.sh）"
}

# 从定时任务行里取出某协议族的区域参数（暂停中的行也能取）
cron_args() { # $1=fam
    crontab -l 2>/dev/null | grep -E "geoback\.sh tick $1 " | head -n 1 \
        | sed -E "s/.*geoback\.sh tick $1 (.*) >\/dev\/null.*/\1/"
}

cron_paused() { crontab -l 2>/dev/null | grep -q "^${PAUSE_TAG}.*geoback\.sh tick"; }
cron_active() { crontab -l 2>/dev/null | grep -v "^${PAUSE_TAG}" | grep -q 'geoback\.sh tick'; }

# 正在运行的 reanchor 进程：输出 "个数 内存MB"
proc_usage() {
    command -v pgrep >/dev/null 2>&1 || { echo "? ?"; return; }
    local pids kb=0 p n=0
    pids=$(pgrep -f 'reanchor\.py (run|probe)')
    for p in $pids; do
        n=$((n + 1)); kb=$((kb + $(ps -o rss= -p "$p" 2>/dev/null || echo 0)))
    done
    echo "$n $((kb / 1024))"
}

cmd_probe_now() {
    need_installed
    local f args out v any=0
    for f in 4 6; do
        args=$(cron_args "$f"); [ -n "$args" ] || continue
        any=1
        info "IPv$f 体检中..."
        # shellcheck disable=SC2086
        out=$(cd "$INSTALL_DIR" && ./.venv/bin/python reanchor.py probe $args --ip-version "$f" 2>&1)
        v=$(parse_verdict <<<"$out"); [ -n "$v" ] || v=PROBE_FAIL
        show_verdict "$f" "$v" "$out"
    done
    if [ "$any" = 1 ]; then info "结果已记入体检历史，下次定时唤醒会据此自动切换模式"
    else warn "没有找到 GeoBack 定时任务，先安装：gb -i"; fi
}

cmd_runnow() {
    need_installed
    local f args started=0
    for f in 4 6; do
        args=$(cron_args "$f"); [ -n "$args" ] || continue
        if command -v pgrep >/dev/null 2>&1 && pgrep -f "reanchor\.py run .*--ip-version $f" >/dev/null; then
            warn "IPv$f 已有一轮在运行，跳过"; continue
        fi
        # shellcheck disable=SC2086
        (cd "$INSTALL_DIR" && nohup ./.venv/bin/python reanchor.py run $args --ip-version "$f" --no-maintain \
            >/dev/null 2>&1 &)
        ok "IPv$f 已在后台开始一轮全量养护（先随机等 0–3 分钟，整轮约 5–12 分钟）"
        started=1
    done
    if [ "$started" = 1 ]; then info "实时查看：gb -l"
    else warn "没有可运行的任务（未安装或都在运行中）"; fi
}

cmd_logs() {
    [ -f "$STATE_DIR/reanchor.log" ] || die "还没有日志：$STATE_DIR/reanchor.log"
    info "实时日志（Ctrl+C 退出）"
    tail -n 30 -f "$STATE_DIR/reanchor.log"
}

cmd_toggle() {
    need_root
    local cur
    cur=$(crontab -l 2>/dev/null)
    if cron_paused; then
        sed "s/^${PAUSE_TAG}//" <<<"$cur" | crontab - && ok "已恢复定时任务"
    elif grep -q 'geoback\.sh tick' <<<"$cur"; then
        confirm "暂停后不再养护（正在跑的这一轮会跑完），确认暂停？" || exit 0
        sed -E "/geoback\.sh tick/ s/^/${PAUSE_TAG}/" <<<"$cur" | crontab - && ok "已暂停，恢复用：gb -s"
    else
        warn "没有 GeoBack 定时任务，先安装：gb -i"
    fi
}

ip_geo() { # $1=ip → "国家  运营商"（去掉 AS 号）
    local j c o
    j=$(curl -s --max-time 4 "https://ipinfo.io/$1/json" 2>/dev/null)
    c=$(sed -n 's/.*"country": *"\([^"]*\)".*/\1/p' <<<"$j" | head -n 1)
    o=$(sed -n 's/.*"org": *"\([^"]*\)".*/\1/p' <<<"$j" | head -n 1 | sed 's/^AS[0-9]* //')
    echo "${c:-?}  ${o}"
}

# 地区信息高亮：国家码绿色加粗，运营商暗色
geo_hl() { local g c o; g=$(ip_geo "$1"); c=${g%%  *}; o=${g#*  }; printf '%s%s%s  %s%s%s' "$c_bld$c_bgrn" "$c" "$c_rst" "$c_dim" "$o" "$c_rst"; }
# 终端显示宽度：ASCII 记 1，中文（UTF-8 三字节）记 2。只用于本脚本自己的中英文标签
dwidth() {
    local nb na
    nb=$(printf '%s' "$1" | LC_ALL=C wc -c)
    na=$(printf '%s' "$1" | LC_ALL=C tr -d '\000-\177' | LC_ALL=C wc -c)
    echo $(( nb - na + na / 3 * 2 ))
}
# 按显示宽度右侧补空格，让中英文混排也能对齐
pad() { local d; d=$(dwidth "$1"); printf '%s%*s' "$1" $(( $2 > d ? $2 - d : 0 )) ''; }

# 体检结论上色：OK 绿、CN_LOCKED 红、其他黄、无记录暗色
vcolor() {
    case "$1" in
        OK)        printf '%s%s%s' "$c_bgrn" "OK" "$c_rst" ;;
        CN_LOCKED) printf '%s%s%s' "$c_bred" "CN_LOCKED" "$c_rst" ;;
        NONE|"")   printf '%s%s%s' "$c_dim" "暂无" "$c_rst" ;;
        *)         printf '%s%s%s' "$c_bylw" "$1" "$c_rst" ;;
    esac
}

fam_brief() { # $1=fam
    if ! crontab -l 2>/dev/null | grep -q "geoback\.sh tick $1 "; then echo "${c_dim}未养护${c_rst}"; return; fi
    local last streak
    read -r last streak < <(probe_tail "$1")
    if [ "$(get_mode "$1")" = treat ]; then
        echo "${c_bld}${c_red}● 治疗中${c_rst}  最近体检 $(vcolor "$last")  恢复进度 ${c_bylw}$streak/$RECOVER_OK${c_rst}"
    else
        echo "${c_bld}${c_grn}● 保养中${c_rst}  最近体检 $(vcolor "$last")"
    fi
}

# 清屏，开新一页（只在终端里清，重定向到文件时不清）
cls() { [ -t 1 ] || return 0; clear 2>/dev/null || printf '\033[H\033[2J'; }

# 子页面标题
page() {
    cls
    printf '%s================================================================%s\n' "$c_cyn" "$c_rst"
    printf '  %sGeoBack · IP 归位%s  ›  %s%s%s\n' "$c_bld$c_bcyn" "$c_rst" "$c_bld" "$1" "$c_rst"
    printf '%s================================================================%s\n' "$c_cyn" "$c_rst"
}

# 子页面结束：回车返回主菜单，输入 0 退出
back_to_menu() {
    local a
    { true </dev/tty; } 2>/dev/null || exit 0
    printf '\n  %s按回车返回主菜单，输入 0 退出:%s ' "$c_dim" "$c_rst" >/dev/tty
    read -r a </dev/tty || exit 0
    [ "$a" = 0 ] && exit 0
    cmd_menu
}

cmd_menu() {
    local hr sep os virt v4 v6 n mb task proc choice w toggle g4 g6 b4 b6
    [ -t 1 ] && printf '  %s正在获取系统信息...%s\r' "$c_dim" "$c_rst"
    hr="================================================================"
    sep="----------------------------------------------------------------"
    os=$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}")
    virt=$(systemd-detect-virt 2>/dev/null || echo unknown)
    v4=$(curl -4 -s --max-time 4 https://api.ip.sb/ip 2>/dev/null | tr -d '[:space:]')
    [[ "$v4" =~ ^[0-9.]+$ ]] || v4=""
    v6=$(curl -6 -s --max-time 4 https://api.ip.sb/ip 2>/dev/null | tr -d '[:space:]')
    [[ "$v6" == *:* && "$v6" =~ ^[0-9a-fA-F:]+$ ]] || v6=""
    read -r n mb < <(proc_usage)
    if cron_paused;   then task="${c_bld}${c_bylw}● 已暂停${c_rst}"; toggle="恢复定时任务"
    elif cron_active; then task="${c_bld}${c_bgrn}● 运行中${c_rst}"; toggle="暂停定时任务"
    else                   task="${c_bld}${c_bred}● 未安装${c_rst}"; toggle="暂停定时任务"; fi
    if [ "$n" != "?" ] && [ "$n" -gt 0 ] 2>/dev/null; then proc="${c_bgrn}$n 个运行中${c_rst}  内存 ${c_bcyn}$mb MB${c_rst}"
    else proc="${c_dim}空闲${c_rst}"; fi
    # IP 列宽取两者较长的，让后面的地区信息对齐
    w=${#v4}; [ ${#v6} -gt "$w" ] && w=${#v6}
    # 需要联网的地区信息先查好，清屏后一次画完，不会出现画到一半卡住
    [ -n "$v4" ] && { g4=$(geo_hl "$v4"); b4=$(fam_brief 4); }
    [ -n "$v6" ] && { g6=$(geo_hl "$v6"); b6=$(fam_brief 6); }

    cls
    printf '%s%s%s\n' "$c_cyn" "$hr" "$c_rst"
    printf '  %sGeoBack · IP 归位%s   %s%s%s %s(%s)%s\n' "$c_bld$c_bcyn" "$c_rst" "$c_bgrn" "$VERSION" "$c_rst" "$c_dim" "$VERSION_DATE" "$c_rst"
    printf '  Google「送中」拉回与保养\n'
    printf '%s%s%s\n' "$c_cyn" "$hr" "$c_rst"
    printf '  %s%s  %s  %s\n' "$(pad 系统 10)" "$os" "$(uname -m)" "$virt"
    printf '  %s%s\n' "$(pad 内核 10)" "$(uname -r)"
    echo
    if [ -n "$v4" ]; then
        printf '  %s%s%-*s%s  %s\n' "$(pad IPv4 10)" "$c_bmag" "$w" "$v4" "$c_rst" "$g4"
        printf '  %s%s\n' "$(pad '' 10)" "$b4"
    else printf '  %s%s无%s\n' "$(pad IPv4 10)" "$c_dim" "$c_rst"; fi
    if [ -n "$v6" ]; then
        printf '  %s%s%-*s%s  %s\n' "$(pad IPv6 10)" "$c_bmag" "$w" "$v6" "$c_rst" "$g6"
        printf '  %s%s\n' "$(pad '' 10)" "$b6"
    else printf '  %s%s无%s\n' "$(pad IPv6 10)" "$c_dim" "$c_rst"; fi
    echo
    printf '  %s%s    %s%s\n' "$(pad 定时任务 10)" "$task" "$(pad 养护进程 10)" "$proc"
    printf '%s\n' "$sep"

    # 两列菜单：左 1–4，右 5–8；标签按显示宽度补齐。编号黄色加粗，快捷命令青色高亮
    menu_item() { printf '  %s%s.%s %s%s%s%s' "$c_bld$c_bylw" "$1" "$c_rst" "$(pad "$2" 18)" "$c_bcyn" "$3" "$c_rst"; }
    menu_row()  { menu_item "$1" "$2" "$3"; printf '    '; menu_item "$4" "$5" "$6"; echo; }
    menu_row 1 "查看状态"       "gb -n"   5 "$toggle"          "gb -s"
    menu_row 2 "立即体检"       "gb -p"   6 "重新安装/换城市"  "gb -i"
    menu_row 3 "立即养护一轮"   "gb -r"   7 "更新 GeoBack"     "gb -v"
    menu_row 4 "实时日志"       "gb -l"   8 "卸载"             "gb -u"
    printf '  %s0.%s 退出\n' "$c_bld$c_bylw" "$c_rst"
    printf '%s\n' "$sep"
    # 链接只上色、不加下划线：下划线的控制字符会干扰部分终端识别链接
    printf '  %s项目%s %sgithub.com/Kyoma1013/GeoBack%s    %s交流群%s %s%s%s\n' \
        "$c_dim" "$c_rst" "$c_bcyn" "$c_rst" "$c_dim" "$c_rst" "$c_bcyn" "${CHAT_URL#https://}" "$c_rst"
    printf '%s%s%s\n' "$c_cyn" "$hr" "$c_rst"
    { true </dev/tty; } 2>/dev/null || exit 0
    printf '  %s请选择%s %s[0-8]%s: ' "$c_bld" "$c_rst" "$c_bylw" "$c_rst" >/dev/tty
    read -r choice </dev/tty || exit 0
    case "$choice" in
        1) page "查看状态";        cmd_status;    back_to_menu ;;
        2) page "立即体检";        cmd_probe_now; back_to_menu ;;
        3) page "立即养护一轮";    cmd_runnow;    back_to_menu ;;
        4) page "实时日志";        cmd_logs ;;
        5) page "$toggle";         cmd_toggle;    back_to_menu ;;
        6) page "重新安装 / 换城市"
           printf '  城市代码（如 TW-Taipei，直接回车 = 按 IP 位置自动选）: ' >/dev/tty
           read -r REGION_OVERRIDE </dev/tty || true
           cmd_install ;;
        7) page "更新 GeoBack";    DO_UPDATE=1; cmd_update ;;
        8) page "卸载";            cmd_uninstall
           info "要连程序和数据一起删除：gb -u --purge" ;;
        0|"") exit 0 ;;
        *) cmd_menu ;;
    esac
}

fmt_epoch() { [ -n "$1" ] && [ "$1" != 0 ] && date -u -d "@$1" '+%m-%d %H:%M UTC' 2>/dev/null || echo "还没有"; }

cmd_status() {
    step "定时任务与模式"
    local lines line f st lf ll last streak
    lines=$(crontab -l 2>/dev/null | grep -E "$OUR_CRON_RE")
    if [ -z "$lines" ]; then warn "没有 GeoBack 定时任务"; fi
    cron_paused && warn "定时任务已暂停（恢复：gb -s）"
    local pn pmb
    read -r pn pmb < <(proc_usage)
    if [ "$pn" != "?" ] && [ "$pn" -gt 0 ] 2>/dev/null; then
        info "养护进程：$pn 个运行中，内存占用 $pmb MB"
    else
        info "养护进程：空闲"
    fi
    for f in 4 6; do
        line=$(grep -E "geoback\.sh tick $f |--ip-version $f( |$)" <<<"$lines" | head -n 1)
        [ -n "$line" ] || continue
        if ! grep -q 'geoback.sh tick' <<<"$line"; then
            warn "IPv$f 是旧版任务（不会自动切换模式），重新运行一次安装即可换成新版"
            continue
        fi
        read -r last streak < <(probe_tail "$f")
        if [ "$(get_mode "$f")" = treat ]; then
            printf '  %sIPv%s  治疗%s  每 20 分钟全量；最近体检 %s，已连续 OK %s/%s 次（满了降为保养）\n' \
                "$c_red" "$f" "$c_rst" "$last" "$streak" "$RECOVER_OK"
        else
            st="$STATE_DIR/geoback_maint_v$f"; lf=0; ll=0
            [ -f "$st" ] && read -r lf ll < "$st"
            printf '  %sIPv%s  保养%s  最近体检 %s；上次全量 %s，上次轻量 %s\n' "$c_grn" "$f" "$c_rst" \
                "$last" "$(fmt_epoch "$lf")" "$(fmt_epoch "$ll")"
        fi
    done

    local hist="$STATE_DIR/probe_history.jsonl" recs
    for f in 4 6; do
        step "IPv$f 最近体检"
        recs=$(grep -s "\"ip_version\": \"$f\"" "$hist" | tail -n 8)
        if [ -z "$recs" ]; then info "（无记录）"; continue; fi
        sed -E 's/.*"ts": "([0-9-]+)T([0-9:]{5})[^"]*".*"verdict": "([^"]*)".*/  \1 \2 UTC  \3/' <<<"$recs"
    done

    step "最近日志（$STATE_DIR/reanchor.log）"
    tail -n 12 "$STATE_DIR/reanchor.log" 2>/dev/null | sed 's/^/  /' || info "（无日志）"
}

# 只更新代码：GeoBack 自身 + 程序本体 + 依赖。不重新体检，不动定时任务、模式和保养计时
cmd_update() {
    need_root
    if ! is_installed; then
        warn "还没安装，改为执行完整安装"
        cmd_install; return
    fi
    local old new
    old=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$INSTALL_DIR/geoback.sh" | head -n 1)
    step "1/3 更新 GeoBack"
    install_self
    new=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$INSTALL_DIR/geoback.sh" | head -n 1)
    ok "GeoBack ${old:-?} → ${new:-?}"
    step "2/3 更新程序"
    ensure_uv; fetch_code; uv_sync; patch_zh_traditional
    step "3/3 检查定时任务"
    if crontab -l 2>/dev/null | grep -q 'geoback\.sh tick'; then
        ok "定时任务、模式和体检历史保持不变"
        cron_paused && warn "定时任务当前是暂停状态（恢复：gb -s）"
    else
        warn "没有找到 GeoBack 定时任务，运行 gb -i 重新安装"
    fi
    step "完成"
    info "打开菜单：gb"
}

cmd_uninstall() {
    need_root
    step "删除定时任务"
    if remove_cron_lines; then ok "已删除 GeoBack 定时任务"; else info "没有找到 GeoBack 定时任务"; fi
    if [ "$PURGE" = 1 ]; then
        step "删除程序和数据"
        confirm "确认删除 $INSTALL_DIR 和 $STATE_DIR ？" || die "已取消"
        case "$INSTALL_DIR" in /|/root|/home|/usr|/etc|"") die "拒绝删除危险路径: $INSTALL_DIR" ;; esac
        case "$STATE_DIR"   in /|/root|/home|/usr|/etc|"") die "拒绝删除危险路径: $STATE_DIR" ;; esac
        local n
        for n in geoback gb; do
            [ -L "/usr/local/bin/$n" ] && readlink "/usr/local/bin/$n" | grep -q 'geoback' \
                && rm -f "/usr/local/bin/$n" && ok "已删除 $n 命令"
        done
        [ -f "$INSTALL_DIR/reanchor.py" ] && rm -rf "$INSTALL_DIR" && ok "已删除 $INSTALL_DIR"
        [ -d "$STATE_DIR" ] && rm -rf "$STATE_DIR" && ok "已删除 $STATE_DIR"
    else
        info "程序和数据保留（要一起删加 --purge）"
    fi
}

main() {
    if [ "${1:-}" = tick ]; then shift; cmd_tick "$@"; fi   # cron 调用，不打印横幅
    # 从已安装的副本（含 gb / geoback 软链）运行时，以副本所在目录为安装目录（兼容 --dir 自定义路径）
    local self_dir
    if [ -f "$0" ]; then
        self_dir=$(dirname "$(readlink -f "$0")")
        [ -f "$self_dir/reanchor.py" ] && INSTALL_DIR="$self_dir"
    fi
    # 已安装但还没有 gb / geoback 命令（例如用旧版装的），顺手补上；已存在的同名命令不动
    if is_installed && [ "$(id -u)" = 0 ]; then
        local n
        # 通过 bash <(curl ...) 运行、且本机装的副本版本号不同：把副本同步成当前版本，
        # 否则 gb 打开的还是旧版（旧版可能连菜单都没有）
        if ! [ -f "$0" ] && ! grep -q "^VERSION=\"$VERSION\"" "$INSTALL_DIR/geoback.sh" 2>/dev/null; then
            curl -fsSL "$SELF_URL" -o "$INSTALL_DIR/geoback.sh.tmp" 2>/dev/null \
                && [ -s "$INSTALL_DIR/geoback.sh.tmp" ] \
                && mv -f "$INSTALL_DIR/geoback.sh.tmp" "$INSTALL_DIR/geoback.sh" \
                && chmod +x "$INSTALL_DIR/geoback.sh"
            rm -f "$INSTALL_DIR/geoback.sh.tmp"
        fi
        for n in gb geoback; do
            [ -e "/usr/local/bin/$n" ] || ln -s "$INSTALL_DIR/geoback.sh" "/usr/local/bin/$n" 2>/dev/null
        done
    fi
    # 不带参数：已安装 → 菜单；未安装 → 直接安装
    if [ $# -eq 0 ] && is_installed; then CMD=menu; fi
    parse_args "$@"
    [ "$CMD" = menu ] || banner
    case "$CMD" in
        menu)      cmd_menu ;;
        install)   cmd_install ;;
        update)    cmd_update ;;
        status)    cmd_status ;;
        probe)     cmd_probe_now ;;
        runnow)    cmd_runnow ;;
        logs)      cmd_logs ;;
        toggle)    cmd_toggle ;;
        uninstall) cmd_uninstall ;;
    esac
}

main "$@"
