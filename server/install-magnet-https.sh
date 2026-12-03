#!/usr/bin/env bash
set -euo pipefail

mode=$1
address=$2
python3 - "$address" <<'PY'
import ipaddress
import sys
assert ipaddress.IPv4Address(sys.argv[1]).is_global
PY

webroot=/var/lib/lumiplayer-acme
certbot=/opt/lumiplayer-certbot/bin/certbot
certificate=/etc/letsencrypt/live/lumiplayer-ip
https_config=/etc/nginx/sites-available/lumiplayer-magnet-https
https_link=/etc/nginx/sites-enabled/lumiplayer-magnet-https
ssh_pid_file=/run/lumiplayer-test-sshd.pid

prepare() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y nginx python3-venv
    install -d -m 755 "$webroot"
    python3 -m venv /opt/lumiplayer-certbot
    "$certbot" --version || /opt/lumiplayer-certbot/bin/pip install 'certbot>=5.4'
    cat > /etc/nginx/sites-available/lumiplayer-magnet-acme <<EOF
server {
    listen 80;
    server_name $address;
    location ^~ /.well-known/acme-challenge/ {
        root $webroot;
        try_files \$uri =404;
    }
    location / { return 404; }
}
EOF
    ln -sfn /etc/nginx/sites-available/lumiplayer-magnet-acme /etc/nginx/sites-enabled/lumiplayer-magnet-acme
    nginx -t
    systemctl enable --now nginx
    systemctl reload nginx
    ufw allow 80/tcp
    "$certbot" certonly --non-interactive --agree-tos --register-unsafely-without-email \
        --preferred-profile shortlived --webroot --webroot-path "$webroot" \
        --cert-name lumiplayer-ip --ip-address "$address" --keep-until-expiring
    cat > "$https_config" <<EOF
server {
    listen 443 ssl;
    server_name $address;
    ssl_certificate $certificate/fullchain.pem;
    ssl_certificate_key $certificate/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    client_max_body_size 32k;
    add_header X-Content-Type-Options nosniff always;
    location = /healthz {
        proxy_pass http://127.0.0.1:8787;
    }
    location ^~ /magnet/ {
        proxy_pass http://127.0.0.1:8787;
        proxy_buffering off;
        proxy_request_buffering off;
        # 云库 / 磁力串流可能长时间保持连接，放宽读写超时。
        proxy_read_timeout 300s;
        proxy_send_timeout 300s;
        proxy_http_version 1.1;
    }
    location / { return 404; }
}
EOF
    cat > /etc/systemd/system/lumiplayer-cert-renew.service <<EOF
[Unit]
Description=Renew LumiPlayer HTTPS IP certificate

[Service]
Type=oneshot
ExecStart=$certbot renew --cert-name lumiplayer-ip --non-interactive --quiet --deploy-hook "/usr/bin/systemctl reload nginx"
EOF
    cat > /etc/systemd/system/lumiplayer-cert-renew.timer <<'EOF'
[Unit]
Description=Check LumiPlayer certificate renewal twice daily

[Timer]
OnCalendar=*-*-* 00,12:17:00
RandomizedDelaySec=240
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now lumiplayer-cert-renew.timer
    openssl x509 -in "$certificate/fullchain.pem" -noout -issuer -enddate -ext subjectAltName
}

check_https() {
    curl --noproxy '*' --resolve "$address:443:127.0.0.1" --fail --silent \
        --connect-timeout 2 --max-time 4 "https://$address/healthz"
}

cutover() {
    if check_https; then return; fi
    test -s "$certificate/fullchain.pem"
    test -s "$certificate/privkey.pem"
    test -s "$https_config"
    listener=$(cat "$ssh_pid_file")
    [[ "$listener" =~ ^[0-9]+$ ]]
    [[ "$(readlink -f "/proc/$listener/exe")" == /usr/sbin/sshd ]]
    ss -H -ltnp 'sport = :443' | grep -Fq "pid=$listener,"
    ln -s "$https_config" "$https_link"
    if ! nginx -t; then
        unlink "$https_link"
        exit 1
    fi
    kill -TERM "$listener"
    for delay in {1..10}; do
        if ! ss -H -ltn 'sport = :443' | grep -q .; then break; fi
        sleep 1
    done
    if systemctl reload nginx; then
        for attempt in {1..10}; do
            if check_https; then return; fi
            sleep 1
        done
    fi
    unlink "$https_link"
    systemctl reload nginx
    systemd-run --unit=lumiplayer-temporary-admin /usr/sbin/sshd -D -e -4 -p 443 \
        -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
        -o PermitRootLogin=no -o PidFile="$ssh_pid_file"
    exit 1
}

case "$mode" in
    prepare) prepare ;;
    cutover) cutover ;;
    *) exit 2 ;;
esac
