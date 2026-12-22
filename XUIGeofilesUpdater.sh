#!/bin/bash
# Тихий запуск неинтерактивной операции. INSTALL_VERBOSE=1 — полный вывод.
# Рабочая команда остаётся на переднем плане; отдельный процесс только рисует спиннер.
run_with_progress() (
    trap - EXIT ERR
    progress_label=$1; shift
    progress_start=$SECONDS
    progress_log=''
    progress_pid=''
    progress_finish() {
        progress_rc=$?
        trap - EXIT INT TERM HUP
        if [[ -n $progress_pid ]]; then
            kill "$progress_pid" 2>/dev/null || :
            wait "$progress_pid" 2>/dev/null || :
            printf '\r\033[K'
        fi
        if ((progress_rc == 0)); then
            printf '[OK] %s (%s с)\n' "$progress_label" "$((SECONDS-progress_start))"
        else
            printf '[ERROR] %s (код %s)\n' "$progress_label" "$progress_rc" >&2
            [[ -z $progress_log ]] || cat -- "$progress_log" >&2 || :
        fi
        [[ -z $progress_log ]] || rm -f -- "$progress_log" || :
        exit "$progress_rc"
    }
    trap progress_finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if [[ ${INSTALL_VERBOSE:-0} == 1 || ${SNOWY_INSTALL_VERBOSE:-0} == 1 ]] || ! progress_log=$(mktemp "${TMPDIR:-/tmp}/installer-progress.XXXXXXXX"); then
        printf '[INFO] %s...\n' "$progress_label"
        "$@" || exit "$?"
        exit 0
    fi
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        progress_parent=$BASHPID
        (
            trap - EXIT ERR
            trap 'exit 0' INT TERM HUP
            frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
            i=0
            while kill -0 "$progress_parent" 2>/dev/null; do
                elapsed=$((SECONDS-progress_start))
                printf '\r\033[K\033[0;36m%s\033[0m %s [%02d:%02d]' "${frames[i]}" "$progress_label" "$((elapsed/60))" "$((elapsed%60))"
                i=$(((i+1)%${#frames[@]}))
                sleep 0.12
            done
        ) &
        progress_pid=$!
    else
        printf '[INFO] %s...\n' "$progress_label"
    fi
    "$@" > "$progress_log" 2>&1 || exit "$?"
    exit 0
)

# Главное меню: только при интерактивном запуске без аргументов.
if [[ $# == 0 && -t 0 ]]; then
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
        printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'XUIGeofilesUpdater' 'Автоматическое обновление геофайлов 3X-UI' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    else
        printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'XUIGeofilesUpdater' 'Автоматическое обновление геофайлов 3X-UI' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
    fi
    printf '%s\n' '  1. Установить / обновить' '  2. Удалить' '  0. Выход'
    read -r -p 'Выберите действие [0–2]: ' _ui_action || exit 1
    case "$_ui_action" in 1) ;; 2) set -- --uninstall ;; 0) exit 0 ;; *) printf '[ERROR] Неверный выбор.\n' >&2; exit 2 ;; esac
    unset _ui_action
fi
# Установка ежедневного обновления геофайлов 3X-UI.
set -u
set -o pipefail
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
BOLD='\033[1m'; B_CYAN='\033[1;36m'; B_GREEN='\033[1;32m'; B_YELLOW='\033[1;33m'; B_RED='\033[1;31m'; NC='\033[0m'
if [[ ! -t 1 || ${TERM:-dumb} == dumb || -n ${NO_COLOR+x} ]]; then
    BOLD=''; B_CYAN=''; B_GREEN=''; B_YELLOW=''; B_RED=''; NC=''
fi
WRAPPER=/usr/local/bin/xui-geofiles-update.sh
LOCK=/var/lock/xui-geofiles.lock
BASE=/var/backups/xui-geofiles
WORK='' BACKUP='' INSTALLED=0 CRON_CHANGED=0 HAD_WRAPPER=0 HAD_CRON=0 DONE=0
info() { printf '%b\n' "${B_CYAN}[INFO]${NC} $*"; }
ok() { printf '%b\n' "${B_GREEN}[OK]${NC} $*"; }
fail() { printf '%b\n' "${B_RED}[ERROR]${NC} $*" >&2; exit 1; }
safe_file() { [[ ! -L $1 && -f $1 && $(stat -c %h -- "$1") == 1 ]]; }
atomic_install() {
    local src=$1 dest=$2 mode=$3 tmp
    [[ ! -L $dest ]] && { [[ ! -e $dest ]] || safe_file "$dest"; } || return 1
    tmp=$(mktemp --tmpdir="${dest%/*}" .xui-geo-installer.XXXXXXXX) || return 1
    if ! install -m "$mode" -- "$src" "$tmp" || ! mv -fT -- "$tmp" "$dest"; then rm -f -- "$tmp"; return 1; fi
}
read_cron() {
    local file=$1 err=$2
    if crontab -l > "$file" 2> "$err"; then return 0; fi
    if grep -Eq '^no crontab for ' "$err"; then : > "$file"; return 2; fi
    cat "$err" >&2; return 1
}
# Только известные прямые вызовы, без произвольного grep по всей строке.
# Не трогаем комментарии, переменные и команды, где имя встретилось в аргументе.
filter_cron() {
    awk -v wrapper="$WRAPPER" -v action="$2" '
        function managed(    i,cmd,tail) {
            if ($0 ~ /^[[:space:]]*#/ || NF < 6) return 0
            for(i=1;i<=5;i++) if ($i !~ /^[0-9*][0-9*,\/-]*$/) return 0
            if ($6 == wrapper) i=7
            else if (($6 == "x-ui" || $6 == "/usr/bin/x-ui" || $6 == "/usr/local/bin/x-ui") && $7 == "update-all-geofiles") i=8
            else return 0
            tail=""; for(;i<=NF;i++) tail=tail (tail==""?"":" ") $i
            return tail=="" || tail=="> /dev/null 2>&1" || tail==">/dev/null 2>&1" || tail=="2>&1" || tail ~ /^>>? \/var\/log\/[A-Za-z0-9_.\/-]+( 2>&1)?$/
        }
        { m=managed(); if(action=="time") { if(m && $1~/^[0-9]+$/ && $2~/^[0-9]+$/ && $3=="*" && $4=="*" && $5=="*" && $1+0<60 && $2+0<24) printf "%02d:%02d\n",$2,$1 } else if(!m) print }
    ' "$1"
}
cleanup() {
    local rc=$? rollback_failed=0
    trap - EXIT; trap '' INT TERM HUP
    if ((DONE==0)) && [[ -n $BACKUP ]]; then
        if ((CRON_CHANGED)); then
            read_cron "$WORK/crontab.rollback" "$WORK/cron.err"; local cron_rc=$?
            if [[ $cron_rc == 0 || $cron_rc == 2 ]] && cmp -s "$WORK/crontab.rollback" "$WORK/crontab.new"; then
                if ((HAD_CRON)); then crontab "$BACKUP/crontab" || rollback_failed=1; else crontab -r || rollback_failed=1; fi
            elif ! cmp -s "$WORK/crontab.rollback" "$BACKUP/crontab"; then rollback_failed=1; fi
        fi
        if ((INSTALLED)); then
            if ((HAD_WRAPPER)); then atomic_install "$BACKUP/wrapper" "$WRAPPER" "$(stat -c %a "$BACKUP/wrapper")" || rollback_failed=1; else rm -f -- "$WRAPPER" || rollback_failed=1; fi
        fi
        if ((rollback_failed)); then printf 'Не удалось полностью откатить установку. Копия: %s\n' "$BACKUP" >&2; rc=1; fi
    fi
    [[ -z $WORK ]] || rm -rf -- "$WORK"
    exit "$rc"
}
[[ $EUID == 0 ]] || fail 'Запустите скрипт от имени root.'
[[ $# == 0 || ( $# == 1 && $1 == --uninstall ) ]] || fail 'Использование: XUIGeofilesUpdater.sh [--uninstall]'
for cmd in systemctl flock curl timeout sha256sum logger mktemp install stat awk ps; do command -v "$cmd" >/dev/null || fail "Не найдена команда $cmd"; done
if [[ ${1:-} != --uninstall ]] && ! command -v crontab >/dev/null; then
    info 'Установка cron...'
    if command -v apt-get >/dev/null; then
        DEBIAN_FRONTEND=noninteractive run_with_progress 'Обновление индексов APT' apt-get update -qq && DEBIAN_FRONTEND=noninteractive run_with_progress 'Установка cron' apt-get install -y --no-install-recommends cron || fail 'Не удалось установить cron.'
        cron_unit=cron.service
    elif command -v dnf >/dev/null; then
        run_with_progress 'Установка cron' dnf -y install cronie || fail 'Не удалось установить cronie.'
        cron_unit=crond.service
    else fail 'Установите cron штатным способом.'; fi
    run_with_progress 'Запуск cron' systemctl enable --now "$cron_unit" && systemctl is-enabled --quiet "$cron_unit" || fail 'Автозапуск cron не подтверждён.'
fi
command -v crontab >/dev/null || fail 'Не найдена команда crontab.'
systemctl is-active --quiet cron.service || systemctl is-active --quiet crond.service || fail 'Планировщик cron не запущен. Проверьте systemctl status cron.service'
[[ ! -L $LOCK && ! -L $BASE ]] || fail 'Небезопасный путь блокировки или резервных копий'
[[ ! -e $LOCK ]] || { safe_file "$LOCK" && [[ $(stat -c %u "$LOCK") == 0 ]]; } || fail "Небезопасный lock: $LOCK"
exec 9>>"$LOCK" || fail 'Не удалось открыть блокировку'
flock -n 9 || fail 'Уже выполняется обновление или установка'

[[ ! -e $BASE ]] || { [[ -d $BASE && ! -L $BASE && $(stat -c '%u:%a' "$BASE") == 0:700 ]] || fail 'Небезопасный каталог резервных копий'; }
if [[ ${1:-} != --uninstall ]]; then install -d -m 0700 "$BASE" || fail 'Не удалось создать каталог резервных копий'; fi
[[ ! -e $BASE/pending && ! -L $BASE/pending ]] || fail "Обнаружено незавершённое обновление: $BASE/pending"
[[ ! -L $WRAPPER ]] && { [[ ! -e $WRAPPER ]] || { safe_file "$WRAPPER" && [[ $(stat -c %u "$WRAPPER") == 0 ]]; }; } || fail "Небезопасный файл $WRAPPER"
WORK=$(mktemp -d) || fail 'Не удалось создать временный каталог'
trap cleanup EXIT; trap 'exit 130' INT; trap 'exit 143' TERM HUP
read_cron "$WORK/crontab.old" "$WORK/cron.err"; rc=$?
case $rc in 0) HAD_CRON=1;; 2) HAD_CRON=0;; *) fail 'Не удалось прочитать crontab';; esac
if [[ ${1:-} == --uninstall ]]; then
    if [[ -e $WRAPPER ]]; then
        safe_file "$WRAPPER" && [[ $(stat -c %u "$WRAPPER") == 0 ]] && grep -Fxq '# XUI GeoFiles: обновление штатных геофайлов с проверкой и откатом.' "$WRAPPER" || fail 'Не подтверждена принадлежность обновлятора.'
    fi
    # Удаляем только прямое задание собственной обёртки, не штатный x-ui update-all-geofiles.
    awk -v s="$WRAPPER" '
        /^[[:space:]]*#/ {print;next}
        index($0,s) {
            if ($6==s && $1~/^[0-9]+$/ && $2~/^[0-9]+$/ && $3=="*" && $4=="*" && $5=="*" && NF==9 && $7==">" && $8=="/dev/null" && $9=="2>&1") next
            print "Неоднозначное задание: "$0 > "/dev/stderr"; exit 1
        }
        {print}' "$WORK/crontab.old" > "$WORK/crontab.new" || fail 'Не удалось проверить cron.'
    info 'Удаляются собственный обновлятор и его расписание. Резервные копии удаляются; рабочие геофайлы и панель сохраняются.'
    read -r -p 'Подтвердите удаление [y/N]: ' answer || fail 'Ввод прерван.'
    [[ $answer == y || $answer == Y ]] || { DONE=1; info 'Удаление отменено.'; exit 0; }
    if [[ ! -e $BASE ]]; then install -d -m 0700 "$BASE" || fail 'Не удалось создать каталог копий.'; fi
    awk -v p="$BASE" '$5==p || index($5,p "/")==1 {found=1} END{exit found?1:0}' /proc/self/mountinfo || fail 'Точка монтирования в каталоге копий.'
    BACKUP=$(mktemp -d "$BASE/uninstall.XXXXXXXX") || fail 'Не удалось создать копию.'
    cp -a -- "$WORK/crontab.old" "$BACKUP/crontab" || fail 'Не удалось сохранить crontab.'
    if [[ -f $WRAPPER ]]; then cp -a -- "$WRAPPER" "$BACKUP/wrapper" || fail 'Не удалось сохранить обёртку.'; HAD_WRAPPER=1; fi
    read_cron "$WORK/crontab.check" "$WORK/cron.err"; rc=$?
    [[ $rc == 0 || $rc == 2 ]] && cmp -s "$WORK/crontab.old" "$WORK/crontab.check" || fail 'Crontab изменился параллельно.'
    if ! cmp -s "$WORK/crontab.old" "$WORK/crontab.new"; then
        CRON_CHANGED=1
        crontab "$WORK/crontab.new" && read_cron "$WORK/crontab.check" "$WORK/cron.err" && cmp -s "$WORK/crontab.new" "$WORK/crontab.check" || fail 'Не удалось подтвердить cron.'
    fi
    if ((HAD_WRAPPER)); then INSTALLED=1; rm -- "$WRAPPER" || fail 'Не удалось удалить обёртку.'; fi
    DONE=1
    [[ -d $BASE && ! -L $BASE && $(stat -c %u "$BASE") == 0 ]] && ! mountpoint -q "$BASE" && rm -rf --one-file-system -- "$BASE" || fail 'Не удалось удалить собственные копии.'
    ok 'Обновлятор и резервные копии удалены.'
    exit 0
fi
PREV=$(filter_cron "$WORK/crontab.old" time | sort -u) || fail 'Не удалось определить прежнее расписание'
[[ $PREV != *$'\n'* ]] || PREV=''
# Экран установки.
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR+x} ]]; then
    printf '\033[1;36m%s\n%s\033[0m\n%s\n\033[1;36m%s\033[0m\n\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'XUIGeofilesUpdater' 'Автоматическое обновление геофайлов 3X-UI' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
else
    printf '%s\n' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' 'XUIGeofilesUpdater' 'Автоматическое обновление геофайлов 3X-UI' '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━' ''
fi
if [[ -n $PREV ]]; then
    read -r -p "Время [ЧЧ:ММ, Enter = $PREV]: " USER_TIME || fail 'Ввод прерван'
    USER_TIME=${USER_TIME:-$PREV}
else
    read -r -p 'Время ежедневного обновления [ЧЧ:ММ]: ' USER_TIME || fail 'Ввод прерван'
fi
[[ $USER_TIME =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || fail 'Неверный формат времени. Используйте ЧЧ:ММ (например, 03:30).'
CRON_HOUR=$((10#${USER_TIME%:*})); CRON_MIN=$((10#${USER_TIME#*:}))
C_JOB="$CRON_MIN $CRON_HOUR * * * $WRAPPER > /dev/null 2>&1"
filter_cron "$WORK/crontab.old" clean > "$WORK/crontab.new" && printf '%s\n' "$C_JOB" >> "$WORK/crontab.new" || fail 'Не удалось подготовить расписание'
cat > "$WORK/wrapper" <<'UPDATER_EOF'
#!/bin/bash
# XUI GeoFiles: обновление штатных геофайлов с проверкой и откатом.
set -u
set -o pipefail
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
UNIT=x-ui.service
BASE=/var/backups/xui-geofiles
LOCK=/var/lock/xui-geofiles.lock
FILES=(geoip.dat geosite.dat geoip_IR.dat geosite_IR.dat geoip_RU.dat geosite_RU.dat)
WORK='' BACKUP='' BIN_DIR='' XRAY='' CONFIG='' CWD='' ID='' MAIN_ID='' PHASE=idle RESTARTED=0
log() { printf '%s\n' "$*" >&2; logger -t xui-geofiles -- "$*" || :; }
fail() { log "[ERROR] $*"; exit 1; }
safe_file() { [[ ! -L $1 && -f $1 && $(stat -c %h -- "$1") == 1 ]]; }
# Идентификатор включает время старта из /proc, а не только PID.
identity() { local s; s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1; s=${s##*) }; local -a f; read -ra f <<< "$s"; [[ ${f[0]:-} != Z && ${f[19]:-} =~ ^[0-9]+$ ]] || return 1; printf '%s:%s\n' "$1" "${f[19]}"; }
# Только потомок MainPID именно этой панели, в той же cgroup.
detect() {
    local main p parent exe path cg maincg q id
    local -a queue=() found=()
    timeout 10 systemctl is-active --quiet "$UNIT" || return 1
    main=$(timeout 10 systemctl show -p MainPID --value "$UNIT") || return 1
    [[ $main =~ ^[1-9][0-9]*$ ]] || return 1
    MAIN_ID=$(identity "$main") || return 1
    maincg=$(cat "/proc/$main/cgroup") || return 1
    queue=("$main")
    for ((q=0;q<${#queue[@]};q++)); do
        p=${queue[q]}
        ((q<4096)) || return 1
        while read -r parent; do [[ $parent =~ ^[1-9][0-9]*$ ]] && queue+=("$parent"); done < <(ps -o pid= --ppid "$p" 2>/dev/null)
        [[ $p != "$main" ]] || continue
        exe=$(readlink "/proc/$p/exe" 2>/dev/null) || continue
        [[ ${exe##*/} == xray || ${exe##*/} == xray-linux-* ]] || continue
        cg=$(cat "/proc/$p/cgroup" 2>/dev/null) || continue
        [[ $cg == "$maincg" ]] || continue
        found+=("$p")
    done
    ((${#found[@]}==1)) || return 1
    p=${found[0]}; ID=$(identity "$p") || return 1
    PID=$p
    XRAY=$(readlink -e "/proc/$p/exe") || return 1
    CWD=$(readlink -e "/proc/$p/cwd") || return 1
    [[ -x $XRAY && -d $CWD ]] || return 1
    # В штатной 3X-UI Xray получает один JSON-файл через -c/-config.
    local -a args=() vars=()
    local i arg value asset='' count=0 key
    mapfile -d '' -t args < "/proc/$p/cmdline" || return 1
    CONFIG=''
    for ((i=1;i<${#args[@]};i++)); do
        arg=${args[i]}
        case "$arg" in
            run) ;;
            -c|-config|--config) ((i+=1)); CONFIG=${args[i]:-}; ((count+=1)); ;;
            -c=*|-config=*|--config=*) CONFIG=${arg#*=}; ((count+=1)); ;;
            *) return 1 ;;
        esac
    done
    [[ $count == 1 && -n $CONFIG ]] || return 1
    [[ $CONFIG == /* ]] || CONFIG="$CWD/$CONFIG"
    CONFIG=$(readlink -e -- "$CONFIG") || return 1
    [[ -f $CONFIG && -r $CONFIG ]] || return 1
    mapfile -d '' -t vars < "/proc/$p/environ" || return 1
    XRAY_ENV=()
    for value in "${vars[@]}"; do
        key=${value%%=*}
        case "$key" in
            XRAY_LOCATION_ASSET|xray.location.asset)
                [[ -z $asset || $asset == "${value#*=}" ]] || return 1
                asset=${value#*=} ;;
            XRAY_*|xray.*) XRAY_ENV+=("$value") ;;
        esac
    done
    asset=${asset:-${XRAY%/*}}
    [[ $asset == /* ]] || asset="$CWD/$asset"
    BIN_DIR=$(readlink -e -- "$asset") || return 1
    [[ -d $BIN_DIR && $BIN_DIR != / ]] || return 1
    # Отказываемся от нестандартной установки с другим каталогом assets/bin.
    [[ $BIN_DIR == "${XRAY%/*}" ]] || return 1
    [[ $(identity "$p") == "$ID" && $(identity "$main") == "$MAIN_ID" ]]
}
stable() {
    local previous=${1:-} i last='' lastmain='' consecutive=0 deadline=$((SECONDS+60))
    # 30 попыток; каждый опрос systemd также ограничен по времени.
    for ((i=0;i<30 && SECONDS<deadline;i++)); do
        if detect && [[ -z $previous || $ID != "$previous" ]]; then
            if [[ $ID == "$last" && $MAIN_ID == "$lastmain" ]]; then ((consecutive+=1)); else consecutive=1; last=$ID; lastmain=$MAIN_ID; fi
            ((consecutive>=4)) && return 0
        else consecutive=0; last=''; lastmain=''; fi
        sleep 2
    done
    return 1
}
sha() { local out; out=$(sha256sum -- "$1") || return 1; printf '%s\n' "${out%% *}"; }
source_url() { local f=$1 repo remote=${1%%_*}; case "$f" in *_IR.dat) repo=FDeghy/Iran-v2ray-rules; remote+=.dat;; *_RU.dat) repo=runetfreedom/russia-v2ray-rules-dat; remote+=.dat;; *) repo=Loyalsoldier/v2ray-rules-dat;; esac; printf 'https://github.com/%s/releases/latest/download/%s\n' "$repo" "$remote"; }
fetch() { curl --disable -fSsL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time "$3" --retry 2 --retry-max-time "$3" --max-filesize "$4" -o "$2" "$1"; }
# Публикуемый checksum проверяется отдельно; не доверяем имени из sha256sum-файла.
fetch_expected() {
    local url=$1 file=$2 h rest
    fetch "$url.sha256sum" "$file" 30 65536 || return 1
    read -r h rest < "$file" || [[ -n ${h:-} ]] || return 1
    [[ $h =~ ^[0-9a-fA-F]{64}$ ]] || return 1
    printf '%s\n' "${h,,}"
}
atomic_copy() {
    local src=$1 dest=$2 reference=${3:-} tmp
    [[ ! -L $dest ]] || return 1
    [[ ! -e $dest ]] || safe_file "$dest" || return 1
    tmp=$(mktemp --tmpdir="${dest%/*}" .xui-geo.XXXXXXXX) || return 1
    if ! cp -- "$src" "$tmp" || { [[ -n $reference ]] && { ! chmod --reference="$reference" "$tmp" || ! chown --reference="$reference" "$tmp"; }; } || { [[ -z $reference ]] && ! chmod 0644 "$tmp"; } || ! mv -fT -- "$tmp" "$dest"; then
        rm -f -- "$tmp"; return 1
    fi
}
# Пробная конфигурация не запускает listener; сохраняем cwd и настройки Xray.
validate_config() {
    local assets=$1 cfg=$2
    (cd "$CWD" && timeout -k 5 90 env "${XRAY_ENV[@]}" XRAY_LOCATION_ASSET="$assets" xray.location.asset="$assets" "$XRAY" run -test -config "$cfg") >> "$WORK/test.log" 2>&1
}
# Состояние операции хранится на диске до первой замены. При аварийном
# завершении следующий запуск откажется обновлять файлы до ручного восстановления.
rollback() {
    local f rc=0 saved_bin current_id=''
    log "[WARNING] Откат; резервная копия: $BACKUP"
    for f in "${CHANGED[@]}"; do
        if [[ -f $BACKUP/old/$f ]]; then
            if [[ -e $TARGET_BIN/$f || -L $TARGET_BIN/$f ]]; then
                if ! safe_file "$TARGET_BIN/$f"; then rc=1; continue; fi
                local live_hash
                live_hash=$(sha "$TARGET_BIN/$f") || { rc=1; continue; }
                [[ $live_hash != "${BEFORE[$f]}" ]] || continue
                [[ $live_hash == "${EXPECTED[$f]}" ]] || { log "[ERROR] $f изменён извне; не перезаписываю"; rc=1; continue; }
            fi
            atomic_copy "$BACKUP/old/$f" "$TARGET_BIN/$f" "$BACKUP/old/$f" && [[ $(sha "$TARGET_BIN/$f") == "${BEFORE[$f]}" ]] || rc=1
        else
            # Удаляем только файл, которого не было до операции, и только если
            # это именно наш скачанный файл, а не изменение администратора.
            if [[ -e $TARGET_BIN/$f || -L $TARGET_BIN/$f ]]; then
                if safe_file "$TARGET_BIN/$f" && [[ $(sha "$TARGET_BIN/$f") == "${EXPECTED[$f]}" ]]; then rm -- "$TARGET_BIN/$f" || rc=1; else rc=1; fi
            fi
        fi
    done
    ((rc==0)) || { log '[ERROR] Не все файлы восстановлены; резервная копия сохранена'; return 1; }
    # Если перезапуск ещё не делали и исходный процесс жив, лишний restart не нужен.
    if ((RESTARTED)) || ! detect || [[ $ID != "$ORIGINAL_ID" || $MAIN_ID != "$ORIGINAL_MAIN" ]]; then
        current_id=${ID:-}
        timeout -k 10 120 systemctl restart "$UNIT" >> "$WORK/restart.log" 2>&1 && stable "$current_id" || { log '[ERROR] После отката Xray не подтвердил готовность'; return 1; }
    fi
    printf 'rolled-back\n' > "$BACKUP/status" || return 1
    rm -f -- "$BASE/pending" || return 1
    log '[SUCCESS] Откат выполнен; резервная копия сохранена'
}
cleanup() {
    local rc=$?
    trap - EXIT; trap '' INT TERM HUP
    if [[ $PHASE == applying ]]; then rollback || rc=1; rc=1; fi
    if [[ -n $WORK && -d $WORK ]]; then
        if ((rc!=0)); then
            if [[ -z $BACKUP ]]; then BACKUP=$(mktemp -d "$BASE/failed-$(date -u +%Y%m%d-%H%M%S)-XXXXXXXX") || BACKUP=''; fi
            if [[ -n $BACKUP && -d $BACKUP ]]; then
                local diagnostic
                for diagnostic in "$WORK/download.log" "$WORK/test.log" "$WORK/restart.log"; do [[ ! -f $diagnostic ]] || cp -- "$diagnostic" "$BACKUP/" || :; done
                log "[INFO] Диагностика: $BACKUP"
            fi
        fi
        rm -rf -- "$WORK"
    fi
    exit "$rc"
}
prune() {
    local d n=0
    # Удаляются исключительно успешные операции; failed/pending/rollback остаются.
    while IFS= read -r d; do
        [[ -d $BASE/$d && ! -L $BASE/$d && -f $BASE/$d/status && $(cat "$BASE/$d/status") == success ]] || continue
        ((n+=1)); if ((n>3)); then rm -rf -- "$BASE/$d" || log "[WARNING] Не удалось удалить старую копию $d"; fi
    done < <(find "$BASE" -mindepth 1 -maxdepth 1 -type d -name '20*-*' -printf '%f\n' | sort -r)
}
main() {
    [[ $EUID == 0 ]] || fail 'Запустите от root'
    local cmd f path url actual mode
    for cmd in curl timeout flock systemctl sha256sum mktemp stat ps logger env; do command -v "$cmd" >/dev/null || fail "Не найдена команда $cmd"; done
    if [[ ${1:-} == --check ]]; then
        [[ $# == 1 ]] || fail 'Лишние аргументы.'
        # Только чтение: установщик уже удерживает общую блокировку.
        detect || fail 'Не удалось однозначно определить запущенный Xray и его конфигурацию (x-ui.service)'
        sha "$CONFIG" >/dev/null || fail 'Не удалось прочитать конфигурацию Xray'
        return 0
    fi
    [[ ! -L $LOCK ]] && { [[ ! -e $LOCK ]] || { safe_file "$LOCK" && [[ $(stat -c %u "$LOCK") == 0 ]]; }; } || fail "Небезопасный lock: $LOCK"
    exec 9>>"$LOCK" || fail 'Не удалось открыть блокировку'
    if ! flock -n 9; then log '[INFO] Уже выполняется обновление или установка'; exit 0; fi
    [[ ! -L $BASE ]] || fail "Небезопасный каталог $BASE"
    install -d -m 0700 "$BASE" || fail 'Не удалось создать каталог резервных копий'
    [[ ! -e $BASE/pending && ! -L $BASE/pending ]] || fail "Есть незавершённое обновление: $BASE/pending; проверьте резервную копию перед повторным запуском"
    detect || fail 'Не удалось однозначно определить запущенный Xray и его конфигурацию (x-ui.service)'
    ORIGINAL_ID=$ID; ORIGINAL_MAIN=$MAIN_ID; TARGET_BIN=$BIN_DIR; ORIGINAL_XRAY=$XRAY; ORIGINAL_CONFIG=$CONFIG; ORIGINAL_CWD=$CWD
    ORIGINAL_CFG_SHA=$(sha "$CONFIG") || fail 'Не удалось прочитать конфигурацию Xray'
    WORK=$(mktemp -d "$BASE/.work.XXXXXXXX") || fail 'Не удалось создать временный каталог'
    trap cleanup EXIT; trap 'exit 130' INT; trap 'exit 143' TERM HUP
    mkdir "$WORK/assets" || fail 'Не удалось создать временный каталог assets'
    declare -gA EXPECTED=() BEFORE=()
    declare -ga CHANGED=()
    for f in "${FILES[@]}"; do
        path="$TARGET_BIN/$f"
        if [[ -e $path || -L $path ]]; then
            safe_file "$path" || fail "Небезопасный целевой файл $path"
            BEFORE[$f]=$(sha "$path") || fail "Не удалось прочитать $path"
        else BEFORE[$f]='absent'; fi
        url=$(source_url "$f")
        EXPECTED[$f]=$(fetch_expected "$url" "$WORK/$f.sha256" 2>> "$WORK/download.log") || { cat "$WORK/download.log" >&2; fail "Не удалось подтвердить опубликованную SHA-256 для $f"; }
        if [[ ${EXPECTED[$f]} == "${BEFORE[$f]}" ]]; then continue; fi
        fetch "$url" "$WORK/assets/$f" 180 536870912 2>> "$WORK/download.log" || { cat "$WORK/download.log" >&2; fail "Не удалось скачать $f"; }
        [[ -s $WORK/assets/$f && $(sha "$WORK/assets/$f") == "${EXPECTED[$f]}" ]] || fail "Контрольная сумма $f не совпадает; файлы не изменены"
        CHANGED+=("$f")
    done
    if ((${#CHANGED[@]}==0)); then log '[SUCCESS] Все шесть геофайлов актуальны; перезапуск не требуется'; return 0; fi
    # Снимок пользовательских .dat нужен только для предварительной проверки; оригиналы не меняем.
    shopt -s nullglob
    for path in "$TARGET_BIN"/*.dat; do
        [[ -f $path ]] || fail "Нечитаемый файл $path"
        [[ -e $WORK/assets/${path##*/} ]] || cp -L -- "$path" "$WORK/assets/${path##*/}" || fail "Не удалось подготовить $path"
    done
    for f in "${FILES[@]}"; do [[ $(sha "$WORK/assets/$f") == "${EXPECTED[$f]}" ]] || fail "Не подтверждён временный файл $f"; done
    # Не применяем изменения, если панель/Xray или конфигурация изменились за время загрузки.
    detect && [[ $ID == "$ORIGINAL_ID" && $MAIN_ID == "$ORIGINAL_MAIN" && $BIN_DIR == "$TARGET_BIN" && $XRAY == "$ORIGINAL_XRAY" && $CONFIG == "$ORIGINAL_CONFIG" && $CWD == "$ORIGINAL_CWD" && $(sha "$CONFIG") == "$ORIGINAL_CFG_SHA" ]] || fail 'Состояние Xray изменилось во время скачивания; повторите позже'
    # Встроенный env в JSON может переопределить путь assets даже у тестового
    # процесса. В таком случае не можем гарантировать использование staged-файлов.
    if grep -Eiq '"(XRAY_LOCATION_ASSET|xray\.location\.asset)"[[:space:]]*:' "$CONFIG"; then
        fail 'Конфигурация Xray содержит собственное переопределение assets; безопасная проверка не гарантирована'
    fi
    # Тест исходного и нового набора отличает предсуществующие ошибки от ошибок обновления.
    validate_config "$TARGET_BIN" "$CONFIG" || { cat "$WORK/test.log" >&2; fail 'Исходная конфигурация не прошла тест Xray'; }
    validate_config "$WORK/assets" "$CONFIG" || { cat "$WORK/test.log" >&2; fail 'Новая конфигурация не прошла тест Xray'; }
    BACKUP=$(mktemp -d "$BASE/$(date -u +%Y%m%d-%H%M%S)-XXXXXXXX") || fail 'Не удалось создать резервную копию'
    mkdir "$BACKUP/old" || fail 'Не удалось создать каталог копии'
    printf '%s\n' "$TARGET_BIN" > "$BACKUP/asset-dir" || fail 'Не удалось записать путь'
    printf '%s\n' "${CHANGED[@]}" > "$BACKUP/changed" || fail 'Не удалось сохранить список изменений'
    for f in "${FILES[@]}"; do
        path="$TARGET_BIN/$f"
        if [[ ${BEFORE[$f]} == absent ]]; then
            [[ ! -e $path && ! -L $path ]] || fail "Файл $f появился во время проверки"
        else
            safe_file "$path" && [[ $(sha "$path") == "${BEFORE[$f]}" ]] || fail "Файл $f изменился во время проверки"
        fi
    done
    for f in "${CHANGED[@]}"; do
        if [[ ${BEFORE[$f]} != absent ]]; then
            cp -a -- "$TARGET_BIN/$f" "$BACKUP/old/$f" && [[ $(sha "$BACKUP/old/$f") == "${BEFORE[$f]}" ]] || fail "Не удалось подтвердить резервную копию $f"
        fi
        printf '%s %s %s\n' "$f" "${BEFORE[$f]}" "${EXPECTED[$f]}" >> "$BACKUP/manifest" || fail 'Не удалось записать manifest'
    done
    detect && [[ $ID == "$ORIGINAL_ID" && $MAIN_ID == "$ORIGINAL_MAIN" && $BIN_DIR == "$TARGET_BIN" && $CONFIG == "$ORIGINAL_CONFIG" && $(sha "$CONFIG") == "$ORIGINAL_CFG_SHA" ]] || fail 'Состояние Xray изменилось перед применением'
    cp -- "$WORK/test.log" "$BACKUP/test.log" 2>/dev/null || :
    printf 'pending\n' > "$BACKUP/status" && printf '%s\n' "$BACKUP" > "$BASE/pending" || fail 'Не удалось зафиксировать начало операции'
    PHASE=applying
    sync -f "$BASE" || fail 'Не удалось синхронизировать резервную копию'
    for f in "${CHANGED[@]}"; do
        path="$TARGET_BIN/$f"
        if [[ ${BEFORE[$f]} == absent ]]; then
            [[ ! -e $path && ! -L $path ]] || fail "Файл $f появился при применении"
            atomic_copy "$WORK/assets/$f" "$path" || fail "Не удалось установить $f"
        else
            safe_file "$path" && [[ $(sha "$path") == "${BEFORE[$f]}" ]] || fail "Файл $f изменился при применении"
            atomic_copy "$WORK/assets/$f" "$path" "$BACKUP/old/$f" || fail "Не удалось установить $f"
        fi
        [[ $(sha "$path") == "${EXPECTED[$f]}" ]] || fail "Не удалось подтвердить $f"
    done
    RESTARTED=1
    timeout -k 10 120 systemctl restart "$UNIT" >> "$WORK/restart.log" 2>&1 || fail 'Перезапуск x-ui завершился ошибкой'
    stable "$ORIGINAL_ID" || fail 'Новый Xray не подтвердил стабильную работу'
    [[ $BIN_DIR == "$TARGET_BIN" && $XRAY == "$ORIGINAL_XRAY" ]] || fail 'После перезапуска обнаружена другая установка Xray'
    for f in "${FILES[@]}"; do [[ $(sha "$TARGET_BIN/$f") == "${EXPECTED[$f]}" ]] || fail "После перезапуска изменился $f"; done
    printf 'success\n' > "$BACKUP/status" && rm -f -- "$BASE/pending" || fail 'Не удалось зафиксировать успешное обновление'
    PHASE=idle
    prune
    log "[SUCCESS] Обновлены: ${CHANGED[*]}; Xray работает (PID $PID); копия $BACKUP"
}
main "$@"
UPDATER_EOF
bash -n "$WORK/wrapper" || fail 'Ошибка синтаксиса обёртки'
if [[ ! -e $WRAPPER ]]; then
    run_with_progress 'Проверка Xray' bash "$WORK/wrapper" --check || fail 'Первичная проверка Xray не пройдена. Расписание и обновлятор не изменены.'
    ok 'Работающий Xray и его конфигурация подтверждены.'
fi
# Установка не запускает обновление и не перезапускает панель.
BACKUP=$(mktemp -d "$BASE/install-$(date -u +%Y%m%d-%H%M%S)-XXXXXXXX") || fail 'Не удалось создать копию'
cp -a -- "$WORK/crontab.old" "$BACKUP/crontab" || fail 'Не удалось сохранить crontab'
if [[ -e $WRAPPER ]]; then
    safe_file "$WRAPPER" && cp -a -- "$WRAPPER" "$BACKUP/wrapper" && cmp -s -- "$WRAPPER" "$BACKUP/wrapper" || fail 'Не удалось сохранить прежнюю обёртку'
    HAD_WRAPPER=1
fi
# Обнаруживаем изменение crontab извне, чтобы не потерять чужие задания.
read_cron "$WORK/crontab.check" "$WORK/cron.err"; rc=$?
[[ $rc == 0 || $rc == 2 ]] && cmp -s "$WORK/crontab.old" "$WORK/crontab.check" || fail 'crontab изменился во время установки'
if [[ ! -f $WRAPPER ]] || ! cmp -s -- "$WORK/wrapper" "$WRAPPER" || [[ $(stat -c %a "$WRAPPER") != 755 ]]; then
    INSTALLED=1
    atomic_install "$WORK/wrapper" "$WRAPPER" 0755 || fail 'Не удалось установить обёртку'
fi
if ! cmp -s "$WORK/crontab.old" "$WORK/crontab.new"; then
    CRON_CHANGED=1
    run_with_progress 'Установка расписания' crontab "$WORK/crontab.new" || fail 'Не удалось установить расписание'
fi
read_cron "$WORK/crontab.check" "$WORK/cron.err" && cmp -s "$WORK/crontab.new" "$WORK/crontab.check" || fail 'Расписание не подтверждено'
[[ -x $WRAPPER ]] && cmp -s -- "$WORK/wrapper" "$WRAPPER" || fail 'Обёртка не подтверждена'
DONE=1
if ! systemctl is-enabled --quiet cron.service && ! systemctl is-enabled --quiet crond.service; then printf '%b\n' "${B_YELLOW}[!]${NC} Автозапуск cron не подтверждён; проверьте systemctl is-enabled cron.service"; fi
ok 'Задача cron успешно создана!'
printf 'Геофайлы будут проверяться ежедневно в %s (локальное время cron).\n' "$USER_TIME"
rm -rf --one-file-system -- "$BACKUP" || fail 'Не удалось удалить временную копию.'
printf 'При отсутствии изменений Xray не перезапускается.\nЖурнал: journalctl -t xui-geofiles\n'
