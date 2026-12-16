# shellcheck shell=bash

IPV6_SYSCTL="/etc/sysctl.d/99-disable-ipv6.conf"
IPV6_NETPLAN="/etc/netplan/90-$KIT_NAME-no-ipv6.yaml"
IPV6_BACKUP="$STATE_DIR/ipv6"

IPV6_IFACE_AWK='
function v6(s) {
    return s ~ /[ \t]-6([ \t]|$)/ || s ~ /inet6/ || s ~ /::/ ||
           s ~ /[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+:[0-9a-fA-F]+/
}
$1 ~ /^(iface|auto|mapping|source|source-directory|rename|no-auto-down|no-scripts)$/ || $1 ~ /^allow-/ {
    skip = ($1 == "iface" && $3 == "inet6" && $2 != "lo")
}
$1 == "auto" || $1 ~ /^allow-/ {
    out = $1; cut = 0
    for (i = 2; i <= NF; i++) { if (index(only, " " $i " ")) cut = 1; else out = out " " $i }
    if (cut) { if (out != $1) print out; next }
}
skip && NF && $1 !~ /^#/ { next }
!skip && $1 ~ /^(up|down|pre-up|post-up|pre-down|post-down)$/ && v6($0) { next }
{ print }
'

ipv6_live_ifaces() {
    local f n out=""
    for f in /proc/sys/net/ipv6/conf/*/disable_ipv6; do
        n="${f%/disable_ipv6}"; n="${n##*/}"
        case "$n" in all|default|lo) continue ;; esac
        [ "$(cat "$f" 2>/dev/null)" = "0" ] && out+="$n "
    done
    printf '%s' "${out% }"
}

ipv6_state() {
    if [ ! -f /proc/net/if_inet6 ]; then echo kernel
    elif [ "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null)" != "1" ]; then echo on
    elif [ -n "$(ipv6_live_ifaces)" ]; then echo partial
    else echo off
    fi
}

ipv6_iface_files() {
    local f
    for f in /etc/network/interfaces /etc/network/interfaces.d/*; do
        [ -f "$f" ] && printf '%s\n' "$f"
    done
}

ipv6_v6only_ifaces() {
    ipv6_iface_files | xargs -r -d '\n' cat 2>/dev/null | LC_ALL=C awk '
        $1 == "iface" && $3 == "inet6" { v6[$2] = 1 }
        $1 == "iface" && $3 != "inet6" { other[$2] = 1 }
        END { for (n in v6) if (!(n in other) && n != "lo") printf " %s", n; print " " }'
}

ipv6_iface_clean() { LC_ALL=C awk -v only="$2" "$IPV6_IFACE_AWK" "$1"; }

ipv6_iface_dirty() {
    local f only
    has ifup || return 1
    only=$(ipv6_v6only_ifaces)
    while IFS= read -r f; do
        ipv6_iface_clean "$f" "$only" | cmp -s - "$f" || return 0
    done < <(ipv6_iface_files)
    return 1
}

ipv6_backup_key() { printf '%s/%s' "$IPV6_BACKUP" "${1//\//%}"; }

ipv6_backup_path() { local n="${1##*/}"; n="${n%.orig}"; printf '%s' "${n//%//}"; }

ipv6_ifupdown_off() {
    local f key tmp only valid=0 changed=()
    mkdir -p "$IPV6_BACKUP"; chmod 700 "$IPV6_BACKUP"
    ifquery -l >/dev/null 2>&1 && valid=1
    only=$(ipv6_v6only_ifaces)
    while IFS= read -r f; do
        tmp=$(mktemp)
        ipv6_iface_clean "$f" "$only" >"$tmp"
        if cmp -s "$tmp" "$f"; then rm -f "$tmp"; continue; fi
        key=$(ipv6_backup_key "$f")
        cp -p "$f" "$key.orig"
        cat "$tmp" >"$f"
        rm -f "$tmp"
        sha256sum <"$f" | cut -d' ' -f1 >"$key.sha"
        changed+=("$f")
        echo "$f: IPv6 вынесен, копия $key.orig"
    done < <(ipv6_iface_files)
    if [ "$valid" = 1 ] && ! ifquery -l >/dev/null 2>&1; then
        for f in "${changed[@]}"; do
            key=$(ipv6_backup_key "$f")
            cat "$key.orig" >"$f"
            rm -f "$key.orig" "$key.sha"
        done
        echo "ifquery не принял исправленные файлы — вернул как было"
        return 1
    fi
    return 0
}

ipv6_ifupdown_on() {
    local o f
    for o in "$IPV6_BACKUP"/*.orig; do
        [ -f "$o" ] || continue
        f=$(ipv6_backup_path "$o")
        if [ -f "$f" ] && [ "$(sha256sum <"$f" | cut -d' ' -f1)" = "$(cat "${o%.orig}.sha" 2>/dev/null)" ]; then
            cat "$o" >"$f"
            rm -f "$o" "${o%.orig}.sha"
            echo "$f: IPv6 возвращён"
        else
            echo "$f менялся после отключения IPv6 — оставил как есть, прежняя версия: $o"
        fi
    done
    return 0
}

ipv6_netplan_used() { has netplan && compgen -G '/etc/netplan/*.yaml' >/dev/null; }

ipv6_netplan_ids() {
    netplan get ethernets 2>/dev/null | awk '/^[^ #-][^:]*:/ { sub(/:.*/, ""); gsub(/"/, ""); print }'
}

ipv6_netplan_static() {
    netplan get "ethernets.$1.addresses" 2>/dev/null | grep -qE '^- "?[0-9a-fA-F]*:' && return 0
    netplan get "ethernets.$1.routes" 2>/dev/null | grep -qE '(to|via): "?[0-9a-fA-F]*:' && return 0
    netplan get "ethernets.$1.gateway6" 2>/dev/null | grep -q ':'
}

ipv6_netplan_off() {
    local ids id
    rm -f "$IPV6_NETPLAN"
    mapfile -t ids < <(ipv6_netplan_ids)
    [ "${#ids[@]}" -gt 0 ] || return 0
    {
        printf 'network:\n  version: 2\n  ethernets:\n'
        for id in "${ids[@]}"; do
            printf '    "%s":\n      link-local: []\n      accept-ra: false\n      dhcp6: false\n' "$id"
        done
    } >"$IPV6_NETPLAN"
    chmod 600 "$IPV6_NETPLAN"
    if ! netplan generate; then
        rm -f "$IPV6_NETPLAN"
        netplan generate
        return 1
    fi
    return 0
}

ipv6_netplan_on() {
    rm -f "$IPV6_NETPLAN"
    netplan generate
}

ipv6_write_sysctl() {
    cat >"$IPV6_SYSCTL" <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 0
EOF
}

ipv6_apply_off() { sysctl -p "$IPV6_SYSCTL" || true; }

ipv6_apply_on() {
    sysctl -w net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0 net.ipv6.conf.lo.disable_ipv6=0 || true
}

ipv6_other_rules() {
    grep -HnE '^[[:space:]]*net\.ipv6\.conf\.[^=]*disable_ipv6[[:space:]]*=[[:space:]]*1' \
        /etc/sysctl.conf /etc/sysctl.d/*.conf 2>/dev/null | grep -vF "$IPV6_SYSCTL:"
}

ipv6_drop_other_rules() {
    local f
    mkdir -p "$IPV6_BACKUP"; chmod 700 "$IPV6_BACKUP"
    while IFS= read -r f; do
        cp -p "$f" "$(ipv6_backup_key "$f").sysctl"
        sed -i -E '/^[[:space:]]*net\.ipv6\.conf\.[^=]*disable_ipv6[[:space:]]*=[[:space:]]*1/d' "$f"
    done < <(ipv6_other_rules | cut -d: -f1 | xargs -r readlink -f | sort -u)
    ipv6_apply_on
}

ipv6_grub_files() { grep -ls 'ipv6\.disable=1' /etc/default/grub /etc/default/grub.d/*.cfg; }

ipv6_networking_failed_by_ipv6() {
    systemctl is-failed --quiet networking.service 2>/dev/null \
        && journalctl -b -u networking.service --no-pager 2>/dev/null | grep -q 'IPv6 is disabled'
}

ipv6_show_status() {
    local st live a
    st=$(ipv6_state); live=$(ipv6_live_ifaces)
    ui_box_top "IPv6"
    case "$st" in
        kernel)  ui_kv "Состояние" "$(ui_badge_warn "выключен в ядре")  ${C_DIM}ipv6.disable=1${C_RST}" ;;
        off)     ui_kv "Состояние" "$(ui_badge_warn "выключен")" ;;
        partial) ui_kv "Состояние" "$(ui_badge_err "выключен, но снова включён на: $(ui_cut "$live" 16)")" ;;
        on)
            ui_kv "Состояние" "$(ui_badge_ok "включён")"
            while read -r a; do [ -n "$a" ] && ui_kv "" "$a"; done < <(ip -6 addr show scope global 2>/dev/null | awk '/inet6/{print $2}') ;;
    esac
    if [ "$st" != "kernel" ]; then
        if [ "$(sysctl -n net.ipv6.conf.lo.disable_ipv6 2>/dev/null)" = "0" ]; then
            ui_kv "::1 на lo" "$(ui_badge_ok "работает")"
        else
            ui_kv "::1 на lo" "$(ui_badge_err "выключен")  ${C_DIM}службы на ::1 (exim4 и др.) упадут${C_RST}"
        fi
    fi
    [ -f "$IPV6_SYSCTL" ] && ui_kv "Правило" "${C_DIM}$IPV6_SYSCTL${C_RST}"
    compgen -G "$IPV6_BACKUP/*.orig" >/dev/null && ui_kv "interfaces" "IPv6 вынесен  ${C_DIM}копия: $IPV6_BACKUP${C_RST}"
    if [ "$st" != "on" ] && ipv6_iface_dirty; then
        ui_kv "interfaces" "$(ui_badge_err "есть inet6")  ${C_DIM}networking.service упадёт при загрузке${C_RST}"
    fi
    [ -f "$IPV6_NETPLAN" ] && ui_kv "netplan" "${C_DIM}$IPV6_NETPLAN${C_RST}"
    systemctl is-failed --quiet networking.service 2>/dev/null && ui_kv "networking" "$(ui_badge_err "служба упала")  ${C_DIM}systemctl status networking${C_RST}"
    [ -n "$(ipv6_grub_files)" ] && ui_kv "GRUB" "${C_DIM}ipv6.disable=1 (меняется только с перезагрузкой)${C_RST}"
    ui_box_bottom
    return 0
}

ipv6_disable() {
    title "Отключение IPv6"
    local w=3 iface=0 np=0 o id files
    ipv6_iface_dirty && { iface=1; w=$(( w + 2 )); }
    ipv6_netplan_used && { np=1; w=$(( w + 2 )); }
    pb_init "$w"
    stepf 1 "Правило $IPV6_SYSCTL" ipv6_write_sysctl
    stepf 2 "Выключение IPv6, ::1 на lo остаётся" ipv6_apply_off
    if [ "$iface" = 1 ] && ! stepf_try 2 "IPv6 из /etc/network/interfaces — в резервную копию" ipv6_ifupdown_off; then
        warn "Файлы interfaces не изменены: исправленный вариант не прошёл проверку ifquery."
    fi
    if [ "$np" = 1 ] && ! stepf_try 2 "netplan: без IPv6 link-local, RA и DHCPv6" ipv6_netplan_off; then
        warn "netplan не принял $IPV6_NETPLAN — файл убран."
    fi
    echo
    for o in "$IPV6_BACKUP"/*.orig; do
        [ -f "$o" ] && ok "$(ipv6_backup_path "$o"): IPv6 вынесен, networking.service больше не упадёт ${C_DIM}(копия: $o)${C_RST}"
    done
    if [ "$np" = 1 ]; then
        for id in $(ipv6_netplan_ids); do
            ipv6_netplan_static "$id" || continue
            files=$(grep -l '::' /etc/netplan/*.yaml 2>/dev/null | grep -vxF "$IPV6_NETPLAN" | paste -sd' ' -)
            warn "netplan: у $id прописан статический IPv6 — systemd-networkd включит его обратно при загрузке."
            note "Убери IPv6-адрес и маршрут вручную${files:+ из $files}."
        done
    fi
    if ipv6_networking_failed_by_ipv6 && ! ipv6_iface_dirty; then
        systemctl reset-failed networking.service 2>/dev/null
        note "networking.service падал из-за IPv6 в interfaces — причина убрана, отметка о сбое сброшена."
    fi
    case "$(ipv6_state)" in
        off|kernel) ok "IPv6 выключен, ::1 на lo работает. После перезагрузки всё сохранится." ;;
        partial)    warn "IPv6 всё ещё включён на: $(ipv6_live_ifaces)" ;;
        *)          warn "Не удалось выключить IPv6 «на лету» (бывает в контейнерах/LXC). Правило применится после перезагрузки." ;;
    esac
    note "Если у ноды была AAAA-запись — трафик по ней больше не пойдёт."
    return 0
}

ipv6_enable() {
    title "Включение IPv6"
    local w=3 o rules grubs
    compgen -G "$IPV6_BACKUP/*.orig" >/dev/null && w=$(( w + 1 ))
    [ -f "$IPV6_NETPLAN" ] && w=$(( w + 1 ))
    pb_init "$w"
    stepf 1 "Удаление правила $IPV6_SYSCTL" rm -f "$IPV6_SYSCTL"
    stepf 2 "Включение IPv6" ipv6_apply_on
    compgen -G "$IPV6_BACKUP/*.orig" >/dev/null && stepf 1 "Возврат IPv6 в /etc/network/interfaces" ipv6_ifupdown_on
    [ -f "$IPV6_NETPLAN" ] && stepf 1 "netplan: снова с IPv6" ipv6_netplan_on
    for o in "$IPV6_BACKUP"/*.orig; do
        [ -f "$o" ] || continue
        warn "$(ipv6_backup_path "$o") менялся после отключения IPv6 — IPv6-блоки верни вручную из $o"
    done

    rules=$(ipv6_other_rules)
    if [ -n "$rules" ]; then
        echo
        warn "IPv6 выключают и другие файлы:"
        printf '%s\n' "$rules" | sed "s/^/    ${C_DIM}/;s/\$/${C_RST}/"
        if ui_confirm "Убрать эти строки? Копии файлов — в $IPV6_BACKUP" y; then
            ipv6_drop_other_rules >>"$LOG_FILE" 2>&1
            ok "Строки убраны"
        fi
    fi

    grubs=$(ipv6_grub_files)
    if [ -n "$grubs" ]; then
        echo
        warn "В $(paste -sd' ' - <<<"$grubs") стоит ipv6.disable=1 — ядро отключает IPv6 ещё до sysctl."
        if ui_confirm "Убрать параметр из GRUB (нужна перезагрузка)?" y; then
            pb_init 6
            step 1 "Правка настроек GRUB" "sed -i -E 's/ ?ipv6\.disable=1//g' $(paste -sd' ' - <<<"$grubs")"
            step 5 "Обновление загрузчика" "update-grub"
            warn "Перезагрузи сервер, чтобы изменение вступило в силу."
        fi
    fi
    if [ "$(ipv6_state)" = "on" ]; then ok "IPv6 включён."; else warn "IPv6 всё ещё выключен на уровне ядра."; fi
    note "Адреса из interfaces/netplan и по SLAAC вернутся после перезагрузки или перезапуска сети."
    return 0
}

action_ipv6() {
    ui_screen "Управление IPv6"
    ipv6_show_status
    echo
    local c
    ui_menu c "Что сделать" \
        "off|Отключить IPv6|наружу IPv6 выключен, ::1 остаётся; inet6 из interfaces — в резервную копию|" \
        "on|Включить IPv6|вернуть interfaces и netplan, снять запреты sysctl и GRUB|"
    case "$c" in
        off) ipv6_disable ;;
        on)  ipv6_enable ;;
        *)   return 0 ;;
    esac
}
