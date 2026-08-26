[Unit]
Description=__SERVICE_DESCRIPTION__
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=__ENV_FILE__
ExecStart=__EXEC_START__
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
