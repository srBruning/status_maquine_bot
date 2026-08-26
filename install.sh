#!/usr/bin/env bash

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_SCRIPT="$PROJECT_DIR/src/status_maquina_bot.sh"
SERVICE_TEMPLATE="$PROJECT_DIR/systemd/status-maquina-bot.service.tpl"

DEFAULT_SERVICE_NAME="status-maquina-bot"
DEFAULT_WORK_DIR="/var/lib/status-maquina-bot"
DEFAULT_ENV_FILE="/etc/status-maquina-bot.env"
DEFAULT_INSTALL_PATH="/usr/local/bin/status_maquina_bot.sh"
DEFAULT_SCREENSHOT_FILE='.cache/screenshot_telegram.png'

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "Este instalador precisa ser executado com sudo."
        echo "Uso: sudo ./install.sh"
        exit 1
    fi
}

prompt_value() {
    local prompt="$1"
    local default_value="${2:-}"
    local secret="${3:-false}"
    local value=""

    while [[ -z "$value" ]]; do
        if [[ -n "$default_value" ]]; then
            if [[ "$secret" == "true" ]]; then
                read -r -s -p "$prompt [$default_value]: " value
                echo
            else
                read -r -p "$prompt [$default_value]: " value
            fi
            value="${value:-$default_value}"
        else
            if [[ "$secret" == "true" ]]; then
                read -r -s -p "$prompt: " value
                echo
            else
                read -r -p "$prompt: " value
            fi
        fi
    done

    printf '%s\n' "$value"
}

detect_default_user() {
    local detected=""
    detected="$(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $3}' | grep -v '^root$' | head -n1 || true)"
    if [[ -z "$detected" && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        detected="$SUDO_USER"
    fi
    printf '%s\n' "$detected"
}

check_dependency() {
    local binary="$1"
    if ! command -v "$binary" >/dev/null 2>&1; then
        echo "Dependencia ausente: $binary"
        return 1
    fi
}

install_files() {
    local service_name="$1"
    local work_dir="$2"
    local env_file="$3"
    local desktop_user="$4"
    local screenshot_file="$5"
    local telegram_token="$6"
    local telegram_chat_id="$7"
    local install_path="$8"

    mkdir -p "$(dirname "$install_path")"
    install -m 0755 "$SOURCE_SCRIPT" "$install_path"

    mkdir -p "$work_dir"

    {
        printf 'TELEGRAM_TOKEN=%q\n' "$telegram_token"
        printf 'TELEGRAM_CHAT_ID=%q\n' "$telegram_chat_id"
        printf 'WORK_DIR=%q\n' "$work_dir"
        printf 'OFFSET_FILE=%q\n' "$work_dir/telegram_offset"
        printf 'DESKTOP_USER=%q\n' "$desktop_user"
        printf 'SCREENSHOT_FILE=%q\n' "/home/$desktop_user/$screenshot_file"
        printf 'SERVICE_NAME=%q\n' "$service_name"
    } > "$env_file"
    chmod 600 "$env_file"

    sed \
        -e "s|__SERVICE_DESCRIPTION__|Status Maquina Bot|g" \
        -e "s|__EXEC_START__|$install_path|g" \
        -e "s|__ENV_FILE__|$env_file|g" \
        "$SERVICE_TEMPLATE" > "/etc/systemd/system/${service_name}.service"

    systemctl daemon-reload
    systemctl enable --now "${service_name}.service"

    echo
    echo "Instalacao concluida."
    echo "Servico: ${service_name}.service"
    echo "Env file: $env_file"
    echo "Status: systemctl status ${service_name}.service"
}

main() {
    require_root

    check_dependency curl
    check_dependency jq
    check_dependency ddcutil
    check_dependency systemctl
    check_dependency flock

    local default_user
    default_user="$(detect_default_user)"

    echo "Configuracao do bot"
    local telegram_token
    local telegram_chat_id
    local desktop_user
    local service_name
    local work_dir
    local env_file
    local install_path
    local screenshot_file

    telegram_token="$(prompt_value "Telegram bot token" "" true)"
    telegram_chat_id="$(prompt_value "Telegram chat ID")"
    desktop_user="$(prompt_value "Usuario da sessao grafica" "$default_user")"
    service_name="$(prompt_value "Nome do servico" "$DEFAULT_SERVICE_NAME")"
    work_dir="$(prompt_value "Diretorio de dados" "$DEFAULT_WORK_DIR")"
    env_file="$(prompt_value "Arquivo de ambiente" "$DEFAULT_ENV_FILE")"
    install_path="$(prompt_value "Caminho de instalacao do script" "$DEFAULT_INSTALL_PATH")"
    screenshot_file="$(prompt_value "Caminho do screenshot relativo ao HOME do usuario" "$DEFAULT_SCREENSHOT_FILE")"

    install_files \
        "$service_name" \
        "$work_dir" \
        "$env_file" \
        "$desktop_user" \
        "$screenshot_file" \
        "$telegram_token" \
        "$telegram_chat_id" \
        "$install_path"
}

main "$@"
