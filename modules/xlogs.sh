# shellcheck shell=bash

ASN_DIR="$STATE_DIR/asn"
ASN_URL="https://iptoasn.com/data"
XL_FILES=()
XL_SRC=""
XL_ASN_ASKED=0

XL_AWK='
function pad4(h) { return substr("0000" tolower(h), length(h) + 1) }
function ip6x(ip,   n, l, r, a, b, nl, nr, i, out) {
    n = index(ip, "::")
    if (n) { l = substr(ip, 1, n - 1); r = substr(ip, n + 2) } else { l = ip; r = "" }
    nl = (l == "") ? 0 : split(l, a, ":")
    nr = (r == "") ? 0 : split(r, b, ":")
    out = ""
    for (i = 1; i <= nl; i++) out = out pad4(a[i])
    if (n) for (i = nl + nr; i < 8; i++) out = out "0000"
    for (i = 1; i <= nr; i++) out = out pad4(b[i])
    return out
}
function ip6c(ip,   x, g, i, bs, bl, cs, cl, out) {
    x = ip6x(ip)
    for (i = 1; i <= 8; i++) { g[i] = substr(x, i * 4 - 3, 4); sub(/^0+/, "", g[i]); if (g[i] == "") g[i] = "0" }
    bl = 0; cl = 0
    for (i = 1; i <= 8; i++) {
        if (g[i] != "0") { cl = 0; continue }
        if (cl == 0) cs = i
        cl++
        if (cl > bl) { bl = cl; bs = cs }
    }
    out = ""
    for (i = 1; i <= 8; i++) {
        if (bl >= 2 && i == bs) { out = out "::"; i += bl - 1; continue }
        out = out ((out == "" || out ~ /:$/) ? "" : ":") g[i]
    }
    return out
}
function hexv(h,   i, v) {
    v = 0; h = tolower(h)
    for (i = 1; i <= length(h); i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1
    return v
}
function ip4n(ip,   p) { split(ip, p, "."); return ((p[1] * 256 + p[2]) * 256 + p[3]) * 256 + p[4] }
function orgname(s,   w) {
    if (index(s, " - ")) return substr(s, index(s, " - ") + 3)
    split(s, w, " ")
    if (w[1] ~ /^[A-Z0-9-]+$/ && w[1] ~ /-|AS/ && length(s) > length(w[1])) return substr(s, length(w[1]) + 2)
    return s
}
function asn(ip,   f, k, l, x, r) {
    if (ip in ASNC) return ASNC[ip]
    r = ""
    if (db != "" && ip ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
        split(ip, x, "."); f = db "/v4/" (x[1] + 0); k = ip4n(ip)
        while ((getline l < f) > 0) {
            split(l, x, "\t")
            if (k < x[1] + 0) break
            if (k <= x[2] + 0) { r = x[3] "\t" x[4] "\t" orgname(x[5]); break }
        }
        close(f)
    } else if (db != "" && ip ~ /:/) {
        k = ip6x(ip); f = db "/v6/" substr(k, 1, 4)
        while ((getline l < f) > 0) {
            split(l, x, "\t")
            if (k < x[1]) break
            if (k <= x[2]) { r = x[3] "\t" x[4] "\t" orgname(x[5]); break }
        }
        close(f)
    }
    ASNC[ip] = r
    return r
}
function asn_name(ip,   x) { split(asn(ip), x, "\t"); return x[3] }
function asn_full(ip,   x) { split(asn(ip), x, "\t"); return x[1] == "" ? "" : "AS" x[1] " " x[2] " " x[3] }
function parse(   s, d, i, j, det) {
    if ($3 != "from") return 0
    DATE = $1; TIME = substr($2, 1, 8); ST = $5
    s = $4; sub(/^(tcp|udp):/, "", s)
    if (substr(s, 1, 1) == "[") IP = substr(s, 2, index(s, "]") - 2)
    else { IP = s; sub(/:[0-9]+$/, "", IP) }
    if (IP ~ /^::ffff:[0-9.]+$/) IP = substr(IP, 8)
    EM = ""; i = index($0, " email: ")
    if (i) { EM = substr($0, i + 8); sub(/[ \t\r]+$/, "", EM) }
    HOST = ""; PORT = ""; IN = ""; OUT = ""; WHY = ""
    if (ST != "accepted") {
        WHY = substr($0, index($0, " " ST " ") + length(ST) + 2)
        i = index(WHY, " email: "); if (i) WHY = substr(WHY, 1, i - 1)
        sub(/^ +/, "", WHY)
        return 1
    }
    d = $6; sub(/^(tcp|udp):/, "", d)
    if (substr(d, 1, 1) == "[") { j = index(d, "]"); HOST = substr(d, 2, j - 2); PORT = substr(d, j + 2) }
    else if (d ~ /:[0-9]+$/) { HOST = d; sub(/:[0-9]+$/, "", HOST); PORT = substr(d, length(HOST) + 2) }
    else HOST = d
    det = ""
    if (substr($7, 1, 1) == "[") for (j = 7; j <= NF; j++) { det = det (det == "" ? "" : " ") $j; if ($j ~ /\]$/) break }
    gsub(/^\[|\]$/, "", det)
    if (match(det, / (==>|->|>>) /)) { IN = substr(det, 1, RSTART - 1); OUT = substr(det, RSTART + RLENGTH) }
    else OUT = det
    return 1
}
function dest() { return HOST (PORT != "" ? ":" PORT : "") }
function when(s) { return substr(s, 9, 2) "." substr(s, 6, 2) " " substr(s, 12, 5) }
function stamp() { return substr(DATE, 9, 2) "." substr(DATE, 6, 2) " " TIME }
function dash(s) { return s == "" ? "-" : s }
function num(n,   s, r) {
    s = sprintf("%d", n); r = ""
    while (length(s) > 3) { r = " " substr(s, length(s) - 2) r; s = substr(s, 1, length(s) - 3) }
    return s r
}
function cut(s, n) { return length(s) > n ? substr(s, 1, n - 1) "~" : s }
function sp(n,   s) { s = ""; while (n-- > 0) s = s " "; return s }
'

XL_LIVE='
BEGIN {
    if (flt ~ /^#?[0-9]+$/) { idf = flt; sub(/^#/, "", idf) }
    else if (flt ~ /^[0-9A-Fa-f:]+$/ && (flt ~ /::/ || split(flt, parts, ":") == 8)) flt = ip6c(flt)
    else flt = tolower(flt)
    aw = w >= 120 ? 26 : (w >= 96 ? 20 : 14)
    room = w - 8 - 2 - 9 - 17 - aw - 5
    if (room < 16) room = 16
    afmt = "%-" aw "s"
    print dim "время" sp(5) "ID" sp(7) "IP" sp(15) "провайдер" sp(aw - 7) "куда" rst; fflush()
}
{
    if (!parse()) next
    if (idf != "") { if (EM != idf) next }
    else if (flt != "" && IP != flt && index(tolower(HOST), flt) == 0) next
    a = sprintf(afmt, cut(asn_name(IP), aw))
    if (ST != "accepted") {
        print sprintf("%s%s%s  %s✗%s        %-16s %s%s%s  %s%s%s", dim, TIME, rst, er, rst, IP, dim, a, rst, er, cut(WHY, room), rst); fflush()
        next
    }
    id = EM == "" ? "-" : "#" EM
    d = dest()
    s = sprintf("%s%s%s  %s%s%-9s%s%-16s %s%s%s  %s→%s %s", dim, TIME, rst, acc2, b, cut(id, 8), rst, IP, dim, a, rst, acc, rst, cut(d, room))
    tag = OUT; if (IN != "") tag = IN " > " OUT
    if (tag != "" && room - length(d) >= length(tag) + 3) s = s "  " mut tag rst
    print s; fflush()
}
'

XL_SUM='
{
    if (!parse()) next
    if (ST != "accepted") { rej++; next }
    st = DATE " " TIME
    if (first == "") first = st
    last = st; lines++
    if (!(IP in ips)) { ips[IP]; nip++ }
    if (EM == "") { noid++; next }
    if (!(EM in cnt)) ncl++
    cnt[EM]++; lst[EM] = st
    k = EM SUBSEP IP
    if (!(k in pair)) dist[EM]++
    pair[k]++
    if (pair[k] > best[EM]) { best[EM] = pair[k]; bip[EM] = IP }
}
END {
    print "T|" lines + 0 "|" ncl + 0 "|" nip + 0 "|" rej + 0 "|" first "|" last "|" noid + 0
    for (e in cnt) print "R|" e "|" cnt[e] "|" dist[e] "|" lst[e] "|" bip[e]
}
'

XL_ID='
{
    if (!parse() || ST != "accepted" || EM != id) next
    st = DATE " " TIME; n++
    if (first == "") first = st
    last = st
    if (!(IP in ipn)) nip++
    ipn[IP]++; ipl[IP] = st
    if (!(HOST in hn)) nh++
    hn[HOST]++; hl[HOST] = st
    rl[n % 15] = st "|" IP "|" dest() "|" OUT
}
END {
    print "T|" n + 0 "|" first "|" last "|" nip + 0 "|" nh + 0
    for (i in ipn) print "I|" ipn[i] "|" i "|" ipl[i]
    for (h in hn) print "H|" hn[h] "|" h "|" hl[h]
    m = n < 15 ? n : 15
    for (i = n - m + 1; i <= n; i++) print "L|" rl[i % 15]
}
'

XL_HOST='
{
    if (!parse() || ST != "accepted") next
    if (index(tolower(HOST), q) == 0) next
    st = DATE " " TIME; n++
    if (!(HOST in hn)) nh++
    hn[HOST]++
    if (EM == "") noid++
    else {
        if (!(EM in cnt)) { fst[EM] = st; ncl++ }
        cnt[EM]++; lst[EM] = st
        k = EM SUBSEP IP; pair[k]++
        if (pair[k] > best[EM]) { best[EM] = pair[k]; bip[EM] = IP }
    }
    rl[n % 20] = st "|" (EM == "" ? "-" : "#" EM) "|" IP "|" dest()
}
END {
    print "T|" n + 0 "|" ncl + 0 "|" noid + 0 "|" nh + 0
    for (h in hn) print "H|" hn[h] "|" h
    for (e in cnt) print "C|" cnt[e] "|" e "|" fst[e] "|" lst[e] "|" bip[e]
    m = n < 20 ? n : 20
    for (i = n - m + 1; i <= n; i++) print "L|" rl[i % 20]
}
'

XL_IP='
{
    if (!parse() || ST != "accepted" || IP != ip) next
    st = DATE " " TIME; n++
    if (first == "") first = st
    last = st
    e = EM == "" ? "-" : EM
    if (!(e in cnt)) { fst[e] = st; ncl++ }
    cnt[e]++; lst[e] = st
    if (!(HOST in hn)) nh++
    hn[HOST]++; hl[HOST] = st
    rl[n % 15] = st "|" (EM == "" ? "-" : "#" EM) "|" dest()
}
END {
    print "T|" n + 0 "|" first "|" last "|" ncl + 0 "|" nh + 0
    for (e in cnt) print "C|" cnt[e] "|" e "|" fst[e] "|" lst[e]
    for (h in hn) print "H|" hn[h] "|" h "|" hl[h]
    m = n < 15 ? n : 15
    for (i = n - m + 1; i <= n; i++) print "L|" rl[i % 15]
}
'

XL_ROWS='
{
    if (!parse() || ST != "accepted") next
    if (mode == "id") { if (EM == id) print stamp() "|" IP "|" dest() (OUT != "" ? "  (" OUT ")" : "") }
    else if (mode == "host") { if (index(tolower(HOST), q)) print stamp() "|" (EM == "" ? "-" : "#" EM) "|" IP "|" dest() }
    else if (IP == ip) print stamp() "|" (EM == "" ? "-" : "#" EM) "|" dest()
}
'

asn_db() { [ -f "$ASN_DIR/stamp" ] && echo "$ASN_DIR"; }

asn_label() {
    local d n
    if [ -f "$ASN_DIR/stamp" ]; then
        read -r d n <"$ASN_DIR/stamp"
        printf '%s  %sдиапазонов: %s%s' "$d" "$C_DIM" "$(ui_num "${n:-0}")" "$C_RST"
    else
        ui_badge_off "не скачана"
    fi
}

asn_build() {
    local src="$1" out="$2"
    rm -rf "$out"
    mkdir -p "$out/v4" "$out/v6"
    gzip -dc "$src/v4.gz" | LC_ALL=C awk -F'\t' -v dir="$out/v4" '
        $3 == 0 { next }
        {
            n++
            for (o = int($1 / 16777216); o <= int($2 / 16777216); o++) {
                f = dir "/" o
                if (f != cur) { if (cur != "") close(cur); cur = f }
                print $1 "\t" $2 "\t" $3 "\t" $4 "\t" $5 >> f
            }
        }
        END { print n + 0 > (dir "/../count") }' || return 1
    gzip -dc "$src/v6.gz" | LC_ALL=C awk -F'\t' -v dir="$out/v6" "$XL_AWK"'
        $3 == 0 { next }
        {
            s = ip6x($1); e = ip6x($2)
            a = hexv(substr(s, 1, 4)); b = hexv(substr(e, 1, 4))
            if (b - a > 4096) next
            n++
            for (o = a; o <= b; o++) {
                f = sprintf("%s/%04x", dir, o)
                if (f != cur) { if (cur != "") close(cur); cur = f }
                print s "\t" e "\t" $3 "\t" $4 "\t" $5 >> f
            }
        }
        END { print n + 0 >> (dir "/../count") }' || return 1
    printf '%s %s\n' "$(date +%d.%m.%Y)" "$(awk '{ s += $1 } END { print s + 0 }' "$out/count")" >"$out/stamp"
}

asn_update() {
    local tmp new="$ASN_DIR.new"
    title "База ASN"
    note "Источник: iptoasn.com (общественное достояние, обновляется каждый час), около 12 МБ."
    tmp=$(mktemp -d)
    pb_init 14
    if ! step_try 8 "Загрузка базы" \
        "curl -fsSL --proto '=https' --max-time 300 -o '$tmp/v4.gz' '$ASN_URL/ip2asn-v4-u32.tsv.gz' && \
         curl -fsSL --proto '=https' --max-time 300 -o '$tmp/v6.gz' '$ASN_URL/ip2asn-v6.tsv.gz'"; then
        rm -rf "$tmp"
        err "База ASN не скачалась — iptoasn.com недоступен?"
        return 1
    fi
    if ! stepf_try 6 "Подготовка индекса" asn_build "$tmp" "$new"; then
        rm -rf "$tmp" "$new"
        err "Не удалось разобрать базу ASN"
        return 1
    fi
    rm -rf "$tmp" "$ASN_DIR"
    mv "$new" "$ASN_DIR"
    ok "База ASN готова: $(asn_label)"
}

xl_when() { local s="$1"; printf '%s.%s %s' "${s:8:2}" "${s:5:2}" "${s:11:5}"; }

xl_set_current() {
    XL_FILES=("$(logs_host_dir)/access.log")
    XL_SRC="текущий access.log"
}

xl_size() { files_bytes "${XL_FILES[@]}"; }

xl_cat() { zcat -f -- "${XL_FILES[@]}" 2>/dev/null; }

xl_scan() {
    local pat="$1" prog="$2"; shift 2
    if [ -n "$pat" ]; then
        xl_cat | LC_ALL=C grep -aiF -- "$pat" | LC_ALL=C awk -v db="$(asn_db)" "$@" "$XL_AWK$prog"
    else
        xl_cat | LC_ALL=C awk -v db="$(asn_db)" "$@" "$XL_AWK$prog"
    fi
}

xl_fmt() { LC_ALL=C awk -F'|' -v db="$(asn_db)" "$XL_AWK$1"; }

xl_list() { grep "^$2|" <<<"$1" | sort -t'|' -k"$3,$3"nr | xl_fmt "{ print $4 }"; }

xl_head() { ui_box_line "${C_DIM}$(ui_cols "$@")${C_RST}"; }

xl_rows() {
    local line s
    while IFS= read -r line; do _ui_fields s "$line" "$@"; ui_box_line "$s"; done
}

xl_table() {
    local out="$1" tag="$2" key="$3" fmt="$4" lim="$5"; shift 5
    xl_head "$@"
    grep "^$tag|" <<<"$out" | sort -t'|' -k"$key,$key"nr | head -n "$lim" | xl_fmt "{ print $fmt }" | xl_rows "$@"
}

xl_rest() {
    local s
    _ui_cut s "… ещё $1  ·  весь список — в «Показать целиком» ниже" $(( UI_W - 6 ))
    ui_box_line "${C_DIM}$s${C_RST}"
}

xl_badge() { printf '%s%s%s' "$C_DIM" "$(ui_num "$1")" "$C_RST"; }

xl_more() {
    local __mv="$1"; shift
    [ "$#" -gt 0 ] || return 1
    echo
    if ui_menu "$__mv" "Показать целиком" -d "${!__mv:-back}" "$@" "back|Назад в меню логов||" && [ "${!__mv}" != back ]; then
        return 0
    fi
    UI_LAST=back
    return 1
}

xl_scan_note() {
    local sz
    sz=$(xl_size)
    if [ "$sz" -eq 0 ]; then
        warn "В «$XL_SRC» пусто"
        logs_panel_hint
        return 1
    fi
    info "Читаю $XL_SRC ($(ui_size "$sz"))…"
}

_xl_label() {
    local __n="${2##*/}"
    if [[ "$__n" =~ -([0-9]{4})([0-9]{2})([0-9]{2}) ]]; then
        printf -v "$1" '%s.%s.%s' "${BASH_REMATCH[3]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
    else
        printf -v "$1" '%(%d.%m.%Y)T' "$3"
    fi
}

xl_file_label() { local r; _xl_label r "$1" "$(stat -c %Y "$1" 2>/dev/null)"; printf '%s' "$r"; }

xl_choose_source() {
    local dir c t s f i lbl arch=() sizes=() times=() items=() total=0
    dir=$(logs_host_dir)
    while read -r t s f; do
        arch+=("$f"); sizes+=("$s"); times+=("${t%.*}"); total=$(( total + s ))
    done < <(find "$dir" -maxdepth 1 -type f -name 'access.log?*' -printf '%T@ %s %p\n' 2>/dev/null | sort -n)
    if read -r s < <(stat -c %s "$dir/access.log" 2>/dev/null); then
        _ui_size s "$s"
        items+=("cur|Текущий access.log|$s, пишется сейчас|")
    fi
    if [ "${#arch[@]}" -gt 0 ]; then
        _ui_size s "$total"
        items+=("all|Все файлы сразу|текущий и ${#arch[@]} архивов, $s; на больших логах это долго|")
        items+=("-|архив logrotate")
        for (( i = ${#arch[@]} - 1; i >= 0; i-- )); do
            _ui_size s "${sizes[$i]}"
            [[ "${arch[$i]}" == *.gz ]] && s+=", сжат"
            _xl_label lbl "${arch[$i]}" "${times[$i]}"
            items+=("${arch[$i]}|Архив от $lbl|$s|")
        done
    fi
    ui_screen "Логи Xray — источник"
    if [ "${#items[@]}" -eq 0 ]; then
        warn "В $dir нет логов Xray"
        logs_panel_hint
        return 1
    fi
    ui_menu c "Какие логи смотреть" "${items[@]}" || return 1
    case "$c" in
        cur) xl_set_current ;;
        all) XL_FILES=("${arch[@]}" "$dir/access.log"); XL_SRC="все логи (${#arch[@]} архивов + текущий)" ;;
        *)   XL_FILES=("$c"); XL_SRC="архив от $(xl_file_label "$c")" ;;
    esac
}

xl_live() {
    local f flt="" opt=()
    f="$(logs_host_dir)/access.log"
    ui_screen "Логи Xray — в реальном времени"
    if [ ! -f "$f" ]; then
        warn "Нет $f"
        logs_panel_hint
        return 0
    fi
    ui_input flt "Фильтр" "" "" "ID клиента, IP или часть адреса сайта  ·  Enter — все подключения" || return 0
    ui_screen "Логи Xray — в реальном времени"
    note "$f${flt:+  ·  фильтр: $flt}  ·  q, Esc или Enter — назад"
    echo
    [[ "$(awk -W version 2>&1 | head -n1)" == mawk* ]] && opt=(-W interactive)
    (
        tail -n "$([ -n "$flt" ] && echo 5000 || echo 40)" -F "$f" 2>/dev/null | LC_ALL=C awk "${opt[@]}" \
            -v db="$(asn_db)" -v flt="$flt" -v w="$(( ${UI_COLS:-100} - 1 ))" \
            -v dim="$C_DIM" -v rst="$C_RST" -v acc="$C_ACC" -v acc2="$C_ACC2" -v b="$C_B" -v er="$C_ERR" -v mut="$C_MUTED" \
            "$XL_AWK$XL_LIVE"
    ) &
    ui_follow $!
}

xl_summary() {
    local out lines ncl nip rej first last noid c="" ext=()
    local rfmt='"#" $2 "|" num($3) "|" $4 "|" when($5) "|" $6 "|" dash(asn_name($6))'
    local rcols=(8 ID 10 подключ. 4 IP 12 последнее 16 "основной IP" провайдер)
    ui_screen "Логи Xray — сводка по клиентам"
    xl_scan_note || return 0
    out=$(xl_scan "" "$XL_SUM")
    IFS='|' read -r _ lines ncl nip rej first last noid <<<"$(grep '^T|' <<<"$out")"
    if [ "${lines:-0}" -eq 0 ]; then
        warn "В «$XL_SRC» нет принятых подключений"
        return 0
    fi
    [ "$ncl" -gt 40 ] && ext+=("all|Все клиенты|по числу подключений, фильтр по ID, IP или провайдеру|$(xl_badge "$ncl")")
    while true; do
        ui_box_top "Клиенты — $XL_SRC"
        ui_kv "Период" "$(xl_when "$first") — $(xl_when "$last")"
        ui_kv "Клиентов" "${C_B}$ncl${C_RST}  ${C_DIM}подключений $(ui_num "$lines"), IP-адресов $nip, отклонено $(ui_num "$rej")${C_RST}"
        [ "$noid" -gt 0 ] && ui_kv "Без ID" "$(ui_num "$noid") подключений  ${C_DIM}служебные, без email${C_RST}"
        ui_box_sep "по числу подключений"
        xl_table "$out" R 3 "$rfmt" 40 "${rcols[@]}"
        [ "$ncl" -gt 40 ] && xl_rest "$(( ncl - 40 )) клиентов"
        ui_box_bottom
        xl_more c "${ext[@]}" || break
        ui_view "Все клиенты — $XL_SRC" "${rcols[@]}" < <(xl_list "$out" R 3 "$rfmt")
        ui_screen "Логи Xray — сводка по клиентам"
    done
}

xl_by_id() {
    local id out n first last nip nh c="" ext=()
    local ifmt='$3 "|" num($2) "|" when($4) "|" dash(asn_full($3))' icols=(17 IP 12 подключений 12 последнее провайдер)
    local hfmt='num($2) "|" when($4) "|" $3' hcols=(12 подключений 12 последнее адрес)
    local lfmt='when($2) "|" $3 "|" $4 ($5 != "" ? "  (" $5 ")" : "")' lcols=(12 когда 17 IP куда)
    ui_screen "Логи Xray — поиск по ID"
    ui_input id "ID клиента" "" valid_nonempty "то, что в логе после «email:», например 1234" || return 0
    id="${id#\#}"
    xl_scan_note || return 0
    out=$(xl_scan "email: $id" "$XL_ID" -v id="$id")
    IFS='|' read -r _ n first last nip nh <<<"$(grep '^T|' <<<"$out")"
    if [ "${n:-0}" -eq 0 ]; then
        warn "Клиента #$id нет в «$XL_SRC». Другой период — пункт «Источник»."
        return 0
    fi
    [ "$nip" -gt 15 ] && ext+=("ips|Все IP-адреса|с каких IP подключался и чьи это сети|$(xl_badge "$nip")")
    [ "$nh" -gt 20 ] && ext+=("hosts|Все адреса|куда подключался, по числу подключений|$(xl_badge "$nh")")
    [ "$n" -gt 15 ] && ext+=("conns|Все подключения|каждое: когда, с какого IP и куда|$(xl_badge "$n")")
    while true; do
        ui_box_top "Клиент #$id — $XL_SRC"
        ui_kv "Подключений" "${C_B}$(ui_num "$n")${C_RST}  ${C_DIM}с $(xl_when "$first") по $(xl_when "$last")${C_RST}"
        ui_kv "Разных" "IP-адресов: $nip, сайтов и адресов: $nh"
        ui_box_sep "с каких IP"
        xl_table "$out" I 2 "$ifmt" 15 "${icols[@]}"
        [ "$nip" -gt 15 ] && xl_rest "$(( nip - 15 )) IP"
        ui_box_sep "куда подключался"
        xl_table "$out" H 2 "$hfmt" 20 "${hcols[@]}"
        [ "$nh" -gt 20 ] && xl_rest "$(( nh - 20 )) адресов"
        ui_box_sep "последние подключения"
        xl_head "${lcols[@]}"
        grep '^L|' <<<"$out" | xl_fmt "{ print $lfmt }" | xl_rows "${lcols[@]}"
        ui_box_bottom
        xl_more c "${ext[@]}" || break
        case "$c" in
            ips)   ui_view "Клиент #$id — с каких IP" "${icols[@]}" < <(xl_list "$out" I 2 "$ifmt") ;;
            hosts) ui_view "Клиент #$id — куда подключался" "${hcols[@]}" < <(xl_list "$out" H 2 "$hfmt") ;;
            conns)
                xl_scan_note
                ui_view -e "Клиент #$id — все подключения" 15 когда 17 IP куда \
                    < <(xl_scan "email: $id" "$XL_ROWS" -v mode=id -v id="$id") ;;
        esac
        ui_screen "Логи Xray — поиск по ID"
    done
}

xl_by_host() {
    local q out n ncl noid nh c="" ext=()
    local hfmt='num($2) "|" $3' hcols=(12 подключений адрес)
    local cfmt='"#" $3 "|" num($2) "|" when($4) "|" when($5) "|" $6' ccols=(9 ID 12 подключений 12 первое 12 последнее IP)
    local lfmt='when($2) "|" $3 "|" $4 "|" $5' lcols=(12 когда 9 ID 17 IP куда)
    ui_screen "Логи Xray — поиск по сайту"
    ui_input q "Сайт или часть адреса" "" valid_nonempty "например x.com, telegram, googlevideo или 149.154" || return 0
    q="${q,,}"
    xl_scan_note || return 0
    out=$(xl_scan "$q" "$XL_HOST" -v q="$q")
    IFS='|' read -r _ n ncl noid nh <<<"$(grep '^T|' <<<"$out")"
    if [ "${n:-0}" -eq 0 ]; then
        warn "Подключений к «$q» в «$XL_SRC» нет"
        return 0
    fi
    [ "$nh" -gt 8 ] && ext+=("hosts|Все совпавшие адреса|где встречается «$q», по числу подключений|$(xl_badge "$nh")")
    [ "$ncl" -gt 30 ] && ext+=("clients|Все клиенты|кто подключался, по числу подключений|$(xl_badge "$ncl")")
    [ "$n" -gt 20 ] && ext+=("conns|Все подключения|каждое: когда, кто, с какого IP и куда|$(xl_badge "$n")")
    while true; do
        ui_box_top "«$q» — $XL_SRC"
        ui_kv "Подключений" "${C_B}$(ui_num "$n")${C_RST}  ${C_DIM}клиентов $ncl, адресов $nh$([ "$noid" -gt 0 ] && echo ", без ID $noid")${C_RST}"
        ui_box_sep "совпавшие адреса"
        xl_table "$out" H 2 "$hfmt" 8 "${hcols[@]}"
        [ "$nh" -gt 8 ] && xl_rest "$(( nh - 8 )) адресов"
        if [ "$ncl" -gt 0 ]; then
            ui_box_sep "клиенты"
            xl_table "$out" C 2 "$cfmt" 30 "${ccols[@]}"
            [ "$ncl" -gt 30 ] && xl_rest "$(( ncl - 30 )) клиентов"
        fi
        ui_box_sep "последние подключения"
        xl_head "${lcols[@]}"
        grep '^L|' <<<"$out" | xl_fmt "{ print $lfmt }" | xl_rows "${lcols[@]}"
        ui_box_bottom
        xl_more c "${ext[@]}" || break
        case "$c" in
            hosts)   ui_view "«$q» — совпавшие адреса" "${hcols[@]}" < <(xl_list "$out" H 2 "$hfmt") ;;
            clients) ui_view "«$q» — клиенты" "${ccols[@]}" < <(xl_list "$out" C 2 "$cfmt") ;;
            conns)
                xl_scan_note
                ui_view -e "«$q» — все подключения" 15 когда 9 ID 17 IP куда \
                    < <(xl_scan "$q" "$XL_ROWS" -v mode=host -v q="$q") ;;
        esac
        ui_screen "Логи Xray — поиск по сайту"
    done
}

xl_by_ip() {
    local ip out n first last ncl nh as c="" ext=()
    local cfmt='($3 == "-" ? "без ID" : "#" $3) "|" num($2) "|" when($4) "|" when($5)' ccols=(9 ID 12 подключений 12 первое последнее)
    local hfmt='num($2) "|" when($4) "|" $3' hcols=(12 подключений 12 последнее адрес)
    local lfmt='when($2) "|" $3 "|" $4' lcols=(12 когда 9 ID куда)
    ui_screen "Логи Xray — поиск по IP"
    ui_input ip "IP клиента" "" valid_ip "IPv4 или IPv6, с которого клиент подключается к ноде" || return 0
    [[ "$ip" == *:* ]] && ip=$(printf '%s\n' "$ip" | xl_fmt '{ print ip6c($1) }')
    xl_scan_note || return 0
    out=$(xl_scan "$ip" "$XL_IP" -v ip="$ip")
    IFS='|' read -r _ n first last ncl nh <<<"$(grep '^T|' <<<"$out")"
    if [ "${n:-0}" -eq 0 ]; then
        warn "С $ip подключений в «$XL_SRC» нет"
        return 0
    fi
    as=$(printf '%s\n' "$ip" | xl_fmt '{ print asn_full($1) }')
    [ "$ncl" -gt 20 ] && ext+=("clients|Все клиенты|какие ID подключались с этого IP|$(xl_badge "$ncl")")
    [ "$nh" -gt 15 ] && ext+=("hosts|Все адреса|куда подключались с этого IP, по числу подключений|$(xl_badge "$nh")")
    [ "$n" -gt 15 ] && ext+=("conns|Все подключения|каждое: когда, кто и куда|$(xl_badge "$n")")
    while true; do
        ui_box_top "IP $ip — $XL_SRC"
        ui_kv "Провайдер" "${as:-неизвестен}"
        ui_kv "Подключений" "${C_B}$(ui_num "$n")${C_RST}  ${C_DIM}с $(xl_when "$first") по $(xl_when "$last")${C_RST}"
        ui_box_sep "клиенты с этого IP"
        xl_table "$out" C 2 "$cfmt" 20 "${ccols[@]}"
        [ "$ncl" -gt 20 ] && xl_rest "$(( ncl - 20 )) клиентов"
        ui_box_sep "куда подключались"
        xl_table "$out" H 2 "$hfmt" 15 "${hcols[@]}"
        [ "$nh" -gt 15 ] && xl_rest "$(( nh - 15 )) адресов"
        ui_box_sep "последние подключения"
        xl_head "${lcols[@]}"
        grep '^L|' <<<"$out" | xl_fmt "{ print $lfmt }" | xl_rows "${lcols[@]}"
        ui_box_bottom
        xl_more c "${ext[@]}" || break
        case "$c" in
            clients) ui_view "IP $ip — клиенты" "${ccols[@]}" < <(xl_list "$out" C 2 "$cfmt") ;;
            hosts)   ui_view "IP $ip — куда подключались" "${hcols[@]}" < <(xl_list "$out" H 2 "$hfmt") ;;
            conns)
                xl_scan_note
                ui_view -e "IP $ip — все подключения" 15 когда 9 ID куда \
                    < <(xl_scan "$ip" "$XL_ROWS" -v mode=ip -v ip="$ip") ;;
        esac
        ui_screen "Логи Xray — поиск по IP"
    done
}

xl_errors() {
    local f
    f="$(logs_host_dir)/error.log"
    ui_screen "Логи Xray — ошибки"
    if [ ! -s "$f" ]; then
        ok "error.log пуст или его нет"
        return 0
    fi
    title "Последние 60 строк $f"
    tail -n 60 "$f" | LC_ALL=C awk -v e="$C_ERR" -v w="$C_WARN" -v d="$C_DIM" -v r="$C_RST" '
        { c = d; if ($0 ~ /\[Error\]/) c = e; else if ($0 ~ /\[Warning\]/) c = w; print "  " c $0 r }'
}

xl_offer_asn() {
    [ "$XL_ASN_ASKED" = 1 ] && return 0
    XL_ASN_ASKED=1
    [ -n "$(asn_db)" ] && return 0
    ui_screen "Логи Xray"
    info "Чтобы видеть провайдеров клиентов, нужна база ASN: около 12 МБ с iptoasn.com."
    ui_confirm "Скачать её сейчас?" y || return 0
    asn_update
    ui_pause
}

action_xlogs() {
    local c=""
    [ "${#XL_FILES[@]}" -gt 0 ] || xl_set_current
    xl_offer_asn
    while true; do
        ui_screen "Логи Xray"
        ui_box_top "Логи Xray"
        ui_kv "Источник" "$XL_SRC  ${C_DIM}$(ui_size "$(xl_size)")${C_RST}"
        ui_kv "База ASN" "$(asn_label)"
        ui_box_bottom
        echo
        ui_menu c "Что показать" -d "$c" \
            "live|В реальном времени|новые подключения по мере появления, можно фильтр по ID, IP или сайту|" \
            "sum|Сводка по клиентам|подключения, IP-адреса, провайдеры и последний раз по каждому ID|" \
            "id|Поиск по ID клиента|его IP-адреса и провайдеры, куда и когда подключался|" \
            "host|Поиск по сайту или адресу|например x.com: кто из клиентов и когда туда ходил|" \
            "ip|Поиск по IP клиента|какие ID подключались с этого адреса и куда|" \
            "err|Ошибки Xray|последние строки error.log|" \
            "src|Источник: $XL_SRC|текущий лог, любой архив logrotate или все файлы сразу|" || return 0
        case "$c" in
            live) xl_live ;;
            sum)  xl_summary ;;
            id)   xl_by_id ;;
            host) xl_by_host ;;
            ip)   xl_by_ip ;;
            err)  xl_errors ;;
            src)  xl_choose_source; UI_LAST=back ;;
        esac
        ui_done
    done
}
