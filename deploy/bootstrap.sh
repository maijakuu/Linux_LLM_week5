#!/usr/bin/env bash
# One-time administrator setup on server A. Run from a reviewed checkout.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 027
[[ $EUID == 0 ]] || { echo 'Run this script using sudo.' >&2; exit 1; }
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
site=/etc/nginx/sites-available/project3
token_file=/home/dev/.week5-runner-token
[[ -f $source_dir/deploy-key.pub && -f $site ]] || {
    echo 'Missing deployment public key or existing project3 site.' >&2; exit 1;
}
echo 'Pre-install resource and port inspection:'
free -h
df -h /
ss -ltnp
systemctl list-units --type=service --state=running --no-pager
for port in 8055 11434 3307; do
    if ss -ltn "sport = :$port" | tail -n +2 | grep -q .; then
        echo "Required Week 5 port $port is occupied; stopping without changing services." >&2
        exit 1
    fi
done
command -v docker >/dev/null
apt-get update
apt-get install -y python3-venv curl git openssh-client
for account in week5 week5-ollama week5-runner; do
    if ! id "$account" >/dev/null 2>&1; then
        useradd --system --create-home --home-dir "/var/lib/$account" \
            --shell /usr/sbin/nologin "$account"
    fi
done
if ! id week5-deploy >/dev/null 2>&1; then
    useradd --system --home-dir /var/lib/week5-deploy --shell /bin/bash week5-deploy
fi
install -d -o root -g week5 -m 750 /etc/week5
install -d -o root -g root -m 755 /opt/week5 /opt/week5/releases /var/lib/week5-deploy
install -d -o root -g root -m 755 /var/lib/week5-deploy/.ssh
install -d -o week5-ollama -g week5-ollama -m 750 /var/lib/week5-ollama
install -d -o week5-runner -g week5-runner -m 750 /opt/week5-runner
install -m 755 "$source_dir/deploy/deploy.sh" /usr/local/sbin/week5-deploy
install -m 755 "$source_dir/deploy/ssh-command.sh" /usr/local/sbin/week5-ssh
install -m 755 "$source_dir/deploy/maintenance.sh" /usr/local/sbin/week5-maintenance
install -m 640 "$source_dir/deploy/week5-chat.service" /etc/week5/approved.service
install -m 640 "$source_dir/deploy/week5.conf" /etc/week5/approved.nginx
install -m 644 "$source_dir/deploy/week5-chat.service" /etc/systemd/system/week5-chat.service
install -m 644 "$source_dir/deploy/week5.conf" /etc/nginx/snippets/week5.conf
printf 'restrict,command="/usr/local/sbin/week5-ssh" %s\n' \
    "$(cat "$source_dir/deploy-key.pub")" > /var/lib/week5-deploy/.ssh/authorized_keys
chmod 644 /var/lib/week5-deploy/.ssh/authorized_keys
printf 'week5-deploy ALL=(root) NOPASSWD: /usr/local/sbin/week5-deploy *\n' \
    > /etc/sudoers.d/week5-deploy
chmod 440 /etc/sudoers.d/week5-deploy
visudo -cf /etc/sudoers.d/week5-deploy
printf 'dev ALL=(root) NOPASSWD: /usr/local/sbin/week5-maintenance evidence, /usr/local/sbin/week5-maintenance reboot-test\n' \
    > /etc/sudoers.d/week5-maintenance
chmod 440 /etc/sudoers.d/week5-maintenance
visudo -cf /etc/sudoers.d/week5-maintenance
touch /etc/week5/allow-reboot-test

# Generate secrets locally; passwords never appear in repository, terminal or process arguments.
python3 - "$source_dir/schema.sql" <<'PY'
import grp
import os
import secrets
from pathlib import Path

directory = Path('/etc/week5')
if (directory / 'chat.env').exists():
    raise SystemExit('Existing Week 5 settings found. Review before repeating bootstrap.')
password = secrets.token_hex(32)
root_password = secrets.token_hex(32)
app = directory / 'chat.env'
app.write_text(
    f'SECRET_KEY={secrets.token_hex(32)}\nDB_HOST=127.0.0.1\nDB_PORT=3307\n'
    f'DB_NAME=week5\nDB_USER=week5\nDB_PASSWORD={password}\n'
    'OLLAMA_URL=http://127.0.0.1:11434\nOLLAMA_MODEL=qwen2.5:0.5b\nCOOKIE_SECURE=false\n'
)
os.chown(app, 0, grp.getgrnam('week5').gr_gid)
app.chmod(0o640)
root_env = directory / 'mariadb.env'
root_env.write_text(f'MARIADB_ROOT_PASSWORD={root_password}\nMARIADB_ROOT_HOST=localhost\n')
root_env.chmod(0o600)
sql = directory / 'create-user.sql'
sql.write_text(''.join(
    f"CREATE USER IF NOT EXISTS 'week5'@'{host}' IDENTIFIED BY '{password}';\n"
    f"GRANT SELECT, INSERT ON week5.messages TO 'week5'@'{host}';\n"
    for host in ('localhost', '127.0.0.1')
))
sql.chmod(0o600)
PY
docker pull mariadb:11.4
docker pull ollama/ollama:latest
db_image=$(docker image inspect mariadb:11.4 --format '{{index .RepoDigests 0}}')
model_image=$(docker image inspect ollama/ollama:latest --format '{{index .RepoDigests 0}}')
printf 'MariaDB: %s\nOllama: %s\n' "$db_image" "$model_image" > /etc/week5/container-images.txt
docker run -d --name week5-db --restart unless-stopped --network host \
    --memory 384m --env-file /etc/week5/mariadb.env \
    -v week5-mariadb:/var/lib/mysql "$db_image" \
    --bind-address=127.0.0.1 --port=3307 --skip-name-resolve --innodb-buffer-pool-size=64M
db_ready=false
for attempt in $(seq 1 60); do
    if docker exec week5-db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then
        db_ready=true; break
    fi
    sleep 2
done
[[ $db_ready == true ]] || { echo 'MariaDB did not become ready.' >&2; exit 1; }
docker exec -i week5-db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot' \
    < "$source_dir/schema.sql"
docker exec -i week5-db sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot' \
    < /etc/week5/create-user.sql
rm -- /etc/week5/create-user.sql
docker run -d --name week5-ollama --restart unless-stopped --network host \
    --memory 1600m --cpus 1.5 --user "$(id -u week5-ollama):$(id -g week5-ollama)" \
    --cap-drop ALL --security-opt no-new-privileges --workdir /models \
    -e HOME=/models -e OLLAMA_HOST=127.0.0.1:11434 -e OLLAMA_MODELS=/models/models \
    -e OLLAMA_NUM_PARALLEL=1 -e OLLAMA_MAX_LOADED_MODELS=1 \
    -v /var/lib/week5-ollama:/models "$model_image"
for attempt in $(seq 1 30); do
    if curl -fsS http://127.0.0.1:11434/api/tags >/dev/null; then break; fi
    sleep 2
done
docker exec week5-ollama ollama pull qwen2.5:0.5b

# Insert only one include immediately after the existing site's server_name line.
# Preserve an exact backup and restore it if Nginx validation fails.
cp -a "$site" /etc/week5/project3.before-week5
python3 - "$site" <<'PY'
import re
import sys
from pathlib import Path

site = Path(sys.argv[1])
original = site.read_text()
snippet = '    include snippets/week5.conf;\n'
if snippet.strip() not in original:
    pattern = r'(?m)^(\s*server_name\s+95\.217\.237\.75;[^\n]*\n)'
    result, count = re.subn(pattern, lambda match: match[0] + snippet, original)
    if count != 1:
        raise SystemExit('Could not identify exactly one existing server block')
    site.write_text(result)
PY
if ! nginx -t; then
    cp /etc/week5/project3.before-week5 "$site"
    exit 1
fi
systemctl reload nginx
systemctl daemon-reload
systemctl enable week5-chat

# Register a dedicated runner; public pull requests run on GitHub-hosted runners only.
[[ -f $token_file ]] || { echo "Missing short-lived runner token: $token_file" >&2; exit 1; }
runner_archive=$(mktemp /var/tmp/week5-runner.XXXXXX.tar.gz)
python3 "$source_dir/deploy/download_runner.py" "$runner_archive"
tar xzf "$runner_archive" -C /opt/week5-runner
rm -- "$runner_archive"
chown -hR week5-runner:week5-runner /opt/week5-runner
runner_token=$(cat "$token_file")
cd /opt/week5-runner
runuser -u week5-runner -- ./config.sh --unattended \
    --url https://github.com/maijakuu/Linux_LLM_week5 --token "$runner_token" \
    --name week5-dev-kuu --labels week5-deploy --work _work --replace
unset runner_token
rm -- "$token_file"
install -m 644 "$source_dir/deploy/week5-runner.service" /etc/systemd/system/week5-runner.service
systemctl daemon-reload
systemctl enable --now week5-runner
echo 'Week 5 bootstrap completed. The queued main-branch workflow will deploy the chat.'
