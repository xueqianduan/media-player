#!/usr/bin/env bash
set -euo pipefail
umask 077

engine=qbt
case "${1:-}" in
    --libtorrent) engine=libtorrent ;;
    '') ;;
    *) printf '%s\n' 'Usage: install-magnet-jobs.sh [--libtorrent]' >&2; exit 2 ;;
esac

if [[ $(id -u) == 0 ]]; then
    printf '%s\n' "Run as the VPS user that owns the gdrive rclone configuration." >&2
    exit 1
fi

for command in python3 qbittorrent-nox rclone systemctl loginctl; do
    command -v "$command" >/dev/null || {
        printf 'Missing command: %s\n' "$command" >&2
        exit 1
    }
done

if [[ "$engine" == libtorrent ]] && ! /usr/bin/python3 -c 'import libtorrent'; then
    printf '%s\n' 'Install the Ubuntu python3-libtorrent package before enabling libtorrent.' >&2
    exit 1
fi

remotes=$(rclone listremotes)
if ! grep -Fxq 'gdrive:' <<< "$remotes"; then
    printf '%s\n' 'Configure the VPS rclone remote as gdrive: before installing.' >&2
    exit 1
fi

source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
state_dir="$HOME/.local/share/lumiplayer-magnet"
unit_dir="$HOME/.config/systemd/user"
install -d -m 700 "$state_dir" "$unit_dir"
install -m 700 "$source_dir/magnet_jobs.py" "$source_dir/magnet_libtorrent.py" \
    "$source_dir/magnet_drive_cache.py" "$state_dir"
python3 "$state_dir/magnet_jobs.py" --init

cat > "$unit_dir/lumiplayer-magnet-qbt.service" <<'UNIT'
[Unit]
Description=LumiPlayer downloads qBittorrent instance

[Service]
Environment=XDG_CONFIG_HOME=%h/.local/share/lumiplayer-magnet/qbt-config
Environment=XDG_DATA_HOME=%h/.local/share/lumiplayer-magnet/qbt-data
Environment=XDG_CACHE_HOME=%h/.local/share/lumiplayer-magnet/qbt-cache
ExecStart=/usr/bin/qbittorrent-nox --webui-port=8081
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
UNIT

cat > "$unit_dir/lumiplayer-magnet-rclone.service" <<'UNIT'
[Unit]
Description=LumiPlayer loopback rclone Drive HTTP server

[Service]
# 与 magnet_jobs.py 的 --drive-library 保持一致；默认服务磁力离线根目录。
ExecStart=/usr/bin/rclone serve http gdrive:LumiPlayer-Jobs --addr 127.0.0.1:8788 --read-only --vfs-cache-mode minimal --dir-cache-time 5m
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
UNIT

cat > "$unit_dir/lumiplayer-magnet.service" <<UNIT
[Unit]
Description=LumiPlayer magnet task API and Drive worker
Wants=lumiplayer-magnet-qbt.service lumiplayer-magnet-rclone.service
After=lumiplayer-magnet-qbt.service lumiplayer-magnet-rclone.service

[Service]
ExecStart=/usr/bin/python3 %h/.local/share/lumiplayer-magnet/magnet_jobs.py --download-engine=$engine
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
UNIT

if [[ $(loginctl show-user "$(id -un)" -p Linger --value) != yes ]]; then
    sudo loginctl enable-linger "$(id -un)"
fi
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
for attempt in {1..20}; do
    [[ -S "$XDG_RUNTIME_DIR/bus" ]] && break
    sleep 0.25
done
systemctl --user daemon-reload
systemctl --user enable lumiplayer-magnet-qbt.service lumiplayer-magnet-rclone.service lumiplayer-magnet.service
systemctl --user start lumiplayer-magnet-qbt.service lumiplayer-magnet-rclone.service
systemctl --user restart lumiplayer-magnet.service
