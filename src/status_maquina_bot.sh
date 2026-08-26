#!/usr/bin/env bash

set -uo pipefail

LOCK_FILE="/var/run/${SERVICE_NAME:-status-maquina-bot}.lock"

exec 200>"$LOCK_FILE"
flock -n 200 || {
    echo "Outra instancia ja esta rodando"
    exit 1
}

LOGFILE="${WORK_DIR}/monitor.log"
LAST_VALUE=""
LAST_STATUS=""
STATUS_START_TIME="$(date +%s)"
SLEEP_SECONDS="${SLEEP_SECONDS:-4.5}"
DDC="${DDC:-/usr/bin/ddcutil}"
MIN_OFF_TIME="${MIN_OFF_TIME:-600}"
SCREENSHOT_USER_SERVICE="${SCREENSHOT_USER_SERVICE:-screenshot-telegram.service}"

mkdir -p "$WORK_DIR"
touch "$LOGFILE"

required_env() {
    local key="$1"
    if [[ -z "${!key:-}" ]]; then
        echo "Variavel obrigatoria ausente: $key" >&2
        exit 1
    fi
}

validate_config() {
    required_env TELEGRAM_TOKEN
    required_env TELEGRAM_CHAT_ID
    required_env WORK_DIR
    required_env OFFSET_FILE
    required_env DESKTOP_USER
    required_env SCREENSHOT_FILE
    required_env SERVICE_NAME
}

log_msg() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $*" >> "$LOGFILE"
}

ler_brilho() {
    local raw
    local num

    raw="$($DDC getvcp 10 2>/dev/null || true)"
    num="$(echo "$raw" | awk '{print $NF}' | grep -E '^[0-9]+$' || true)"

    if [[ -z "$raw" || -z "$num" ]]; then
        echo "ERRO"
    else
        echo "$num"
    fi
}

formatar_duracao() {
    local s="$1"
    local m=$((s / 60))
    local ss=$((s % 60))

    if (( s < 60 )); then
        echo "${ss}s"
    elif (( s < 3600 )); then
        echo "${m}m ${ss}s"
    else
        local h=$((s / 3600))
        local mm=$(((s % 3600) / 60))
        echo "${h}h ${mm}m"
    fi
}

send_telegram() {
    local endpoint="$1"
    shift

    local i
    for i in 1 2 3; do
        if curl -fsS --connect-timeout 5 --max-time 20 \
            -X POST "https://api.telegram.org/bot${TELEGRAM_TOKEN}/${endpoint}" \
            "$@" >/dev/null; then
            return 0
        fi
        sleep 1
    done

    log_msg "Falha Telegram endpoint=${endpoint}"
    return 1
}

enviar_telegram() {
    local msg="$1"
    send_telegram sendMessage \
        -d chat_id="${TELEGRAM_CHAT_ID}" \
        --data-urlencode text="$msg" || log_msg "Falha ao enviar mensagem: $msg"
}

restart_anydesk() {
    local user_logado
    local display_var
    local xauth
    local anydesk_id

    user_logado="$(loginctl list-sessions --no-legend | awk '{print $3}' | grep -v '^root$' | head -n1 || true)"
    user_logado="${user_logado:-$DESKTOP_USER}"

    killall -9 anydesk 2>/dev/null || true
    pkill -9 anydesk 2>/dev/null || true
    systemctl restart anydesk.service || true

    display_var="$(w -h "$user_logado" 2>/dev/null | awk '{print $3}' | head -n1 || true)"
    xauth="/run/user/$(id -u "$user_logado")/gdm/Xauthority"

    if [[ -n "$display_var" ]]; then
        sudo -u "$user_logado" DISPLAY="$display_var" XAUTHORITY="$xauth" anydesk >/dev/null 2>&1 &
    fi

    sleep 3
    anydesk_id="$(anydesk --get-id 2>/dev/null || true)"

    if pgrep anydesk >/dev/null; then
        enviar_telegram "AnyDesk reiniciado. ID: $anydesk_id"
    else
        enviar_telegram "Falha ao reiniciar AnyDesk"
    fi
}

anydesk_status() {
    local anydesk_id=""

    if pgrep anydesk >/dev/null; then
        anydesk_id="$(anydesk --get-id 2>/dev/null || true)"
        enviar_telegram "AnyDesk rodando. ID: $anydesk_id"
    else
        enviar_telegram "AnyDesk nao esta rodando"
    fi
}

screenshot() {
    rm -f "$SCREENSHOT_FILE"

    sudo -u "$DESKTOP_USER" \
        XDG_RUNTIME_DIR="/run/user/$(id -u "$DESKTOP_USER")" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u "$DESKTOP_USER")/bus" \
        systemctl --user start "$SCREENSHOT_USER_SERVICE" >> "$LOGFILE" 2>&1 || true

    sleep 2

    if [[ -s "$SCREENSHOT_FILE" ]]; then
        send_telegram sendPhoto \
            -F chat_id="$TELEGRAM_CHAT_ID" \
            -F photo=@"$SCREENSHOT_FILE" || log_msg "Falha ao enviar screenshot"
    else
        enviar_telegram "Falha screenshot via user service"
    fi
}

get_log() {
    if [[ -f "$LOGFILE" ]]; then
        send_telegram sendDocument \
            -F chat_id="$TELEGRAM_CHAT_ID" \
            -F document=@"$LOGFILE" || log_msg "Falha ao enviar log"
    else
        enviar_telegram "Logfile nao encontrado"
    fi
}

kill_process() {
    local proc="${1:-}"
    local pids=""

    if [[ -z "$proc" ]]; then
        enviar_telegram "Uso: /kill nome_processo"
        return
    fi

    case "$proc" in
        systemd|init|bash|sshd|dbus|network*)
            enviar_telegram "Processo protegido: $proc"
            return
            ;;
    esac

    pids="$(pgrep "$proc" || true)"
    if [[ -z "$pids" ]]; then
        enviar_telegram "Nenhum processo encontrado: $proc"
        return
    fi

    log_msg "kill solicitado: $proc ($pids)"
    pkill "$proc" 2>/dev/null || true
    sleep 2

    if pgrep "$proc" >/dev/null; then
        pkill -9 "$proc" 2>/dev/null || true
    fi

    sleep 1

    if pgrep "$proc" >/dev/null; then
        enviar_telegram "Falha ao finalizar: $proc"
    else
        enviar_telegram "Processo finalizado: $proc"
    fi
}

show_status() {
    local sts_monitor="Monitor DESLIGADO"
    local ip_local
    local ip_publico
    local user_logado
    local load_avg
    local mem

    if [[ "$LAST_STATUS" == "ON" ]]; then
        sts_monitor="Monitor LIGADO"
    fi

    ip_local="$(hostname -I | awk '{print $1}')"
    ip_publico="$(curl -fsS --connect-timeout 3 --max-time 5 ifconfig.me 2>/dev/null || echo "indisponivel")"
    user_logado="$(who | awk '{print $1}' | head -n1)"
    load_avg="$(uptime | awk -F'load average:' '{print $2}')"
    mem="$(free -h | awk 'NR==2 {print $3 "/" $2}')"

    enviar_telegram "Status da maquina

Host: $(hostname)
Usuario: $user_logado
Uptime: $(uptime -p)

$sts_monitor

IP Local: $ip_local
IP Publico: $ip_publico
Memoria: $mem
Load:$load_avg"
}

monitor_status() {
    if [[ "$LAST_STATUS" == "ON" ]]; then
        enviar_telegram "Monitor LIGADO"
    else
        enviar_telegram "Monitor DESLIGADO"
    fi
}

HELP_BOT="Comandos disponiveis:

/status
/restart_anydesk
/anydesk_status
/screenshot
/monitor_status
/restart_script
/reboot
/log
/kill <program_name>
/help
"

check_telegram_commands() {
    local url="https://api.telegram.org/bot${TELEGRAM_TOKEN}/getUpdates"
    local resp=""
    local curl_exit=0

    if [[ -f "$OFFSET_FILE" ]]; then
        local offset
        offset="$(cat "$OFFSET_FILE")"
        resp="$(curl -fsS --connect-timeout 5 --max-time 20 "$url?offset=$offset" 2>/dev/null)"
        curl_exit=$?
    else
        resp="$(curl -fsS --connect-timeout 5 --max-time 20 "$url" 2>/dev/null)"
        curl_exit=$?
    fi

    if [[ $curl_exit -ne 0 ]]; then
        log_msg "ERRO Telegram getUpdates (curl exit=$curl_exit)"
        return
    fi

    if [[ -z "$resp" ]]; then
        log_msg "Resposta vazia Telegram"
        return
    fi

    echo "$resp" | jq -c '.result[]?' | while IFS= read -r update; do
        local update_id
        local chat_id
        local text
        local proc

        update_id="$(echo "$update" | jq '.update_id')"
        chat_id="$(echo "$update" | jq -r '.message.chat.id // empty')"
        text="$(echo "$update" | jq -r '.message.text // empty')"

        [[ -n "$update_id" ]] && echo $((update_id + 1)) > "$OFFSET_FILE"

        if [[ -z "$chat_id" || "$chat_id" != "$TELEGRAM_CHAT_ID" ]]; then
            continue
        fi

        log_msg "comando: $text"

        case "$text" in
            "/status")
                show_status
                ;;
            "/restart_anydesk")
                restart_anydesk
                ;;
            "/anydesk_status")
                anydesk_status
                ;;
            "/screenshot")
                screenshot
                ;;
            "/monitor_status")
                monitor_status
                ;;
            "/restart_script")
                sleep 1
                systemctl restart "${SERVICE_NAME}.service"
                ;;
            "/reboot")
                sleep 1
                systemctl reboot
                ;;
            "/log")
                get_log
                ;;
            "/kill "*)
                proc="$(echo "$text" | cut -d' ' -f2)"
                kill_process "$proc"
                ;;
            "/help")
                enviar_telegram "$HELP_BOT"
                ;;
        esac
    done
}

rotate_log() {
    local size=0

    if [[ -f "$LOGFILE" ]]; then
        size="$(stat -c%s "$LOGFILE")"
        if (( size > 1048576 )); then
            mv "$LOGFILE" "$LOGFILE.1"
            touch "$LOGFILE"
        fi
    fi
}

main() {
    local brilho
    local novo
    local conf
    local duracao
    local off_for

    validate_config

    brilho="$(ler_brilho)"
    if [[ "$brilho" == "ERRO" ]]; then
        LAST_STATUS="OFF"
    else
        LAST_STATUS="ON"
    fi

    LAST_VALUE="$brilho"
    STATUS_START_TIME="$(date +%s)"

    sleep 5

    enviar_telegram "Monitor script iniciado
Host: $(hostname)

$HELP_BOT"

    while true; do
        sleep "$SLEEP_SECONDS"

        check_telegram_commands
        rotate_log

        novo="$(ler_brilho)"
        if [[ "$novo" == "$LAST_VALUE" ]]; then
            continue
        fi

        sleep 1.5
        conf="$(ler_brilho)"
        if [[ "$novo" != "$conf" ]]; then
            continue
        fi

        duracao=$(( $(date +%s) - STATUS_START_TIME ))

        if [[ "$novo" == "ERRO" ]]; then
            LAST_STATUS="OFF"
        else
            if [[ "$LAST_STATUS" == "OFF" ]]; then
                off_for="$duracao"
                if (( off_for >= MIN_OFF_TIME )); then
                    enviar_telegram "Monitor ligou apos $(formatar_duracao "$off_for")"
                fi
            fi
            LAST_STATUS="ON"
        fi

        LAST_VALUE="$novo"
        STATUS_START_TIME="$(date +%s)"
    done
}

main "$@"
