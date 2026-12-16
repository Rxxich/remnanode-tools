# shellcheck shell=bash

LOG_KEEP_DEFAULT=30

logs_host_dir() {
    local src
    src=$(node_mount_source "$CONTAINER_LOG_DIR")
    echo "${src:-$LOG_DIR}"
}

logs_keep_days() { awk '$1 == "rotate" { print $2; exit }' "$LOGROTATE_FILE" 2>/dev/null; }

logs_archives() {
    find "$1" -maxdepth 1 -type f -name "$2?*" -printf '%T@ %p\n' 2>/dev/null | sort -n | cut -d' ' -f2-
}

logs_archive_stats() {
    find "$1" -maxdepth 1 -type f -name "$2?*" -printf '%s\n' 2>/dev/null | awk '{ n++; s += $1 } END { print n + 0, s + 0 }'
}

logs_write_rotate() {
    cat >"$LOGROTATE_FILE" <<EOF
$1/*.log {
    daily
    rotate $2
    maxsize 500M
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    dateext
}
EOF
}

valid_days() { [[ "$1" =~ ^[0-9]{1,4}$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 3650 ]; }

logs_ask_days() {
    local __c __cur
    __cur=$(logs_keep_days); __cur="${__cur:-$LOG_KEEP_DEFAULT}"
    ui_menu __c "Сколько дней хранить логи" -d "$__cur" \
        "3|3 дня||" \
        "7|Неделю||" \
        "14|2 недели||" \
        "30|Месяц|рекомендуется|" \
        "90|3 месяца||" \
        "365|Год|на занятой ноде это десятки гигабайт|" \
        "custom|Своё число дней|от 1 до 3650|" || return 1
    if [ "$__c" = "custom" ]; then
        __c="$__cur"
        ui_input __c "Сколько дней хранить" "$__cur" valid_days "от 1 до 3650" || return 1
    fi
    printf -v "$1" '%s' "$__c"
}

setup_xray_logs() {
    local days="${1:-}" dir
    [ -n "$days" ] || days=$(logs_keep_days)
    days="${days:-$LOG_KEEP_DEFAULT}"
    dir=$(logs_host_dir)
    title "Логи Xray и logrotate"
    pb_init 8
    step 1 "Создание $dir" "mkdir -p '$dir'"
    has logrotate || step 6 "Установка logrotate" "apt-get ${APT_OPTS[*]} install logrotate"
    logs_write_rotate "$dir" "$days"
    step 1 "Проверка конфигурации logrotate" "logrotate -d '$LOGROTATE_FILE'"
    XRAY_LOGS="yes"
    cfg_save
    ok "Logrotate: каждый день, хранить $days дн. ${C_DIM}($LOGROTATE_FILE)${C_RST}"
}

logs_panel_hint() {
    [ -f "$(logs_host_dir)/access.log" ] && return 0
    echo
    info "access.log пока нет. Включи логи в конфиге Xray на панели, например:"
    printf '%s' "$C_DIM"
    cat <<EOF
      "log": { "loglevel": "warning",
        "access": "$CONTAINER_LOG_DIR/access.log",
        "error":  "$CONTAINER_LOG_DIR/error.log" }
EOF
    printf '%s' "$C_RST"
    [ "$(logs_host_dir)" != "$CONTAINER_LOG_DIR" ] && note "На хосте файлы лягут в $(logs_host_dir)."
    return 0
}

logs_status_box() {
    local cn="$1" mnt="$2" dir acc days size mtime n sum
    dir="${mnt:-$LOG_DIR}"; acc="$dir/access.log"
    days=$(logs_keep_days)
    ui_box_top "Логи"
    if [ -z "$cn" ]; then
        ui_kv "Нода" "$(ui_badge_off "контейнер не найден")"
    elif [ -n "$mnt" ]; then
        ui_kv "Каталог логов" "$(ui_badge_ok "подключён к ноде")  ${C_DIM}$dir${C_RST}"
    else
        ui_kv "Каталог логов" "$(ui_badge_off "не подключён к ноде")"
    fi
    if read -r size mtime < <(stat -c '%s %Y' "$acc" 2>/dev/null); then
        ui_kv "access.log" "$(ui_size "$size")  ${C_DIM}записан $(ui_ago "$mtime")${C_RST}"
    elif [ -n "$mnt" ]; then
        ui_kv "access.log" "$(ui_badge_warn "нет")  ${C_DIM}включи access-лог в конфиге Xray на панели${C_RST}"
    fi
    if [ -n "$days" ]; then
        ui_kv "Ротация" "каждый день, хранить ${C_B}$days дн.${C_RST}, старые сжимаются"
    else
        ui_kv "Ротация" "$(ui_badge_off "не настроена")"
    fi
    read -r n sum < <(logs_archive_stats "$dir" access.log)
    [ "$n" -gt 0 ] && ui_kv "Архив" "файлов: $n, $(ui_size "$sum")"
    ui_kv "База ASN" "$(asn_label)"
    ui_box_bottom
}

logs_ready() { [ -n "${1-$(node_mount_source "$CONTAINER_LOG_DIR")}" ] && [ -f "$LOGROTATE_FILE" ]; }

action_logs_setup() {
    ui_screen "Подключение логов Xray"
    local days
    logs_ask_days days || return 0
    setup_xray_logs "$days"
    if [ -z "$(node_mount_source "$CONTAINER_LOG_DIR")" ]; then
        node_attach_mount "$LOG_DIR:$CONTAINER_LOG_DIR" "логи Xray" || return 0
    fi
    logs_panel_hint
}

action_logs_keep() {
    ui_screen "Срок хранения логов"
    if [ ! -f "$LOGROTATE_FILE" ]; then
        warn "Ротация логов не настроена — сначала «Подключить логи Xray + logrotate»."
        return 0
    fi
    local days dir base old=() sum list=()
    logs_ask_days days || return 0
    dir=$(logs_host_dir)
    logs_write_rotate "$dir" "$days"
    if ! logrotate -d "$LOGROTATE_FILE" >/dev/null 2>&1; then
        err "logrotate не принял конфиг $LOGROTATE_FILE"
        return 0
    fi
    ok "Теперь логи хранятся $days дн. ${C_DIM}($LOGROTATE_FILE)${C_RST}"
    for base in access.log error.log; do
        mapfile -t list < <(logs_archives "$dir" "$base")
        [ "${#list[@]}" -gt "$days" ] && old+=("${list[@]:0:$(( ${#list[@]} - days ))}")
    done
    [ "${#old[@]}" -gt 0 ] || return 0
    sum=$(files_bytes "${old[@]}")
    echo
    info "Архивов старше срока: ${#old[@]}, $(ui_size "$sum"). Иначе logrotate уберёт их постепенно."
    ui_confirm "Удалить их сейчас?" y || return 0
    rm -f -- "${old[@]}"
    ok "Удалено ${#old[@]} файлов, освобождено $(ui_size "$sum")"
}

action_node_logs() {
    local cn c
    cn=$(find_node_container)
    ui_screen "Логи Remnanode"
    if [ -z "$cn" ]; then
        warn "Контейнер ноды не найден"
        return 0
    fi
    ui_menu c "Логи контейнера $cn" \
        "tail|Последние 100 строк||" \
        "live|В реальном времени|новые строки по мере появления, q или Esc — назад|" \
        "err|Только ошибки и предупреждения|из последних 3000 строк|" || return 0
    case "$c" in
        tail)
            title "Последние 100 строк — $cn"
            docker logs --tail 100 "$cn" 2>&1 | sed 's/^/  /' ;;
        live)
            ui_screen "Логи Remnanode — в реальном времени"
            note "Контейнер $cn  ·  q, Esc или Enter — назад"
            echo
            docker logs -f --tail 30 "$cn" 2>&1 &
            ui_follow $! ;;
        err)
            title "Ошибки и предупреждения — $cn"
            docker logs --tail 3000 "$cn" 2>&1 | grep -aiE 'error|warn|fail|fatal|exception|panic' | tail -n 100 | sed 's/^/  /'
            [ "${PIPESTATUS[1]}" = 0 ] || ok "Ошибок и предупреждений нет" ;;
    esac
}

action_logs_menu() {
    local c="" items setup_label cn mnt
    while true; do
        cn=$(find_node_container)
        mnt=""; [ -n "$cn" ] && mnt=$(node_mount_source "$CONTAINER_LOG_DIR" "$cn")
        ui_screen "Логи Xray и Remnanode"
        logs_status_box "$cn" "$mnt"
        echo
        items=(
            "xray|Логи Xray|в реальном времени, сводка по клиентам, поиск по ID, сайту и IP, архив|"
            "node|Логи Remnanode|последние строки, в реальном времени или только ошибки|"
            "keep|Срок хранения логов|сколько дней logrotate держит архив, лишнее можно удалить сразу|"
            "asn|База ASN|провайдеры клиентов по IP: скачать или обновить (iptoasn.com)|"
        )
        if ! logs_ready "$mnt"; then
            setup_label="Подключить логи Xray + logrotate"
            [ -n "$mnt" ] && setup_label="Настроить ротацию логов"
            items+=("setup|$setup_label|каталог логов в ноду и ротация; docker-compose не перезаписывается|")
        fi
        ui_menu c "Логи" -d "$c" "${items[@]}" || return 0
        case "$c" in
            xray)  action_xlogs ;;
            node)  action_node_logs ;;
            keep)  action_logs_keep ;;
            asn)   ui_screen "База ASN"; asn_update ;;
            setup) action_logs_setup ;;
        esac
        ui_done
    done
}
