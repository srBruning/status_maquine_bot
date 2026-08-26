# Status Maquina Bot

Bot em Bash para monitorar o estado do monitor e responder a comandos via Telegram.

## O que este projeto faz

- Detecta se o monitor parece ligado/desligado via `ddcutil`
- Envia notificacoes para o Telegram
- Responde a comandos como `/status`, `/screenshot`, `/reboot` e `/restart_anydesk`
- Instala um servico `systemd` sem salvar credenciais do Telegram no projeto

## Estrutura

- `src/status_maquina_bot.sh`: codigo-fonte do bot
- `systemd/status-maquina-bot.service.tpl`: template do servico
- `install.sh`: instalador interativo

## Como instalar

Execute:

```bash
cd /caminho/do/projeto
sudo ./install.sh
```

O instalador vai pedir:

- token do bot do Telegram
- chat ID autorizado
- usuario da sessao grafica para screenshots
- nome do servico
- pasta de dados

As credenciais ficam em:

```bash
/etc/status-maquina-bot.env
```

Esse arquivo e gerado na instalacao e nao faz parte do projeto.

## Dependencias esperadas

- `bash`
- `curl`
- `jq`
- `ddcutil`
- `systemd`
- `flock` (geralmente via `util-linux`)

## Comandos do bot

- `/status`
- `/monitor_status`
- `/anydesk_status`
- `/restart_anydesk`
- `/screenshot`
- `/log`
- `/restart_script`
- `/reboot`
- `/kill nome_processo`
- `/help`
