#!/usr/bin/env bash
# Installed by bootstrap as a root-owned, fixed sudo entry point.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 027
[[ $EUID == 0 && $# == 1 && $1 =~ ^[0-9a-f]{40}$ ]] || exit 2
sha=$1
exec 9>/run/lock/week5-deploy.lock
flock -w 300 9
work=$(mktemp -d /var/lib/week5-deploy/upload.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
archive=$work/source.tar
# Limit uploads and reject archives containing symlinks, hard links, devices or path escapes.
python3 -c '
import pathlib,sys,tarfile
target=pathlib.Path(sys.argv[1]); data=sys.stdin.buffer.read(20*1024*1024+1)
if len(data)>20*1024*1024: raise SystemExit("Deployment archive exceeds 20 MiB")
target.write_bytes(data)
with tarfile.open(target) as archive:
    for item in archive:
        path=pathlib.PurePosixPath(item.name)
        if path.is_absolute() or ".." in path.parts or not (item.isfile() or item.isdir()):
            raise SystemExit("Unsafe deployment archive entry")
' "$archive"
chmod 755 "$work"
chmod 644 "$archive"
release=/opt/week5/releases/$sha
if [[ -e $release ]]; then
    echo 'A release with this SHA already exists; refusing to mutate it.' >&2
    exit 1
fi
install -d -o week5-deploy -g week5-deploy -m 750 "$release"
runuser -u week5-deploy -- tar --no-same-owner -xf "$archive" -C "$release"
# An SSH deployment key can update app code, but cannot inject root-level systemd/Nginx directives.
# Configuration changes require the administrator to approve new templates via bootstrap.
cmp "$release/deploy/week5-chat.service" /etc/week5/approved.service
cmp "$release/deploy/week5.conf" /etc/week5/approved.nginx
# Keep the validated copies root-owned before installing any untrusted Python dependencies.
install -m 644 /etc/week5/approved.service "$work/new.service"
install -m 644 /etc/week5/approved.nginx "$work/new.nginx"
runuser -u week5-deploy -- python3 -m venv "$release/.venv"
runuser -u week5-deploy -- "$release/.venv/bin/pip" install --disable-pip-version-check \
    --no-cache-dir -r "$release/requirements.txt"
printf '%s\n' "$sha" > "$release/REVISION"
chown -hR root:week5 "$release"
chmod -R go-w "$release"
chmod 750 "$release"

# Apply only Week 5's schema to its isolated MariaDB, never to the earlier MySQL server.
docker exec -i week5-db sh -c \
    'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb --user=root' < "$release/schema.sql"
previous=$(readlink -f /opt/week5/current || true)
cp /etc/nginx/snippets/week5.conf "$work/old.nginx"
cp /etc/systemd/system/week5-chat.service "$work/old.service"
switched=false
rollback() {
    result=$?
    if [[ $result != 0 && $switched == true ]]; then
        echo 'Verification failed; restoring the previous Week 5 release.' >&2
        cp "$work/old.nginx" /etc/nginx/snippets/week5.conf
        cp "$work/old.service" /etc/systemd/system/week5-chat.service
        if [[ -n $previous && -d $previous ]]; then
            ln -sfn "$previous" /opt/week5/current
        fi
        systemctl daemon-reload
        systemctl restart week5-chat || true
        if nginx -t; then systemctl reload nginx; fi
    fi
    rm -rf -- "$work"
    exit "$result"
}
trap rollback EXIT
install -m 644 "$work/new.nginx" /etc/nginx/snippets/week5.conf
install -m 644 "$work/new.service" /etc/systemd/system/week5-chat.service
switched=true
nginx -t
ln -sfn "$release" /opt/week5/current
systemctl daemon-reload
systemctl restart week5-chat
systemctl reload nginx
healthy=false
for attempt in $(seq 1 20); do
    if curl -fsS --max-time 10 -H 'Host: 95.217.237.75' \
        http://127.0.0.1/viikko5/health > "$work/health.json"; then
        if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("commit")==sys.argv[2] and d.get("status")=="ok" else 1)' \
            "$work/health.json" "$sha"; then
            healthy=true
            break
        fi
    fi
    sleep 3
done
[[ $healthy == true ]]
systemctl is-active --quiet week5-chat
cat "$work/health.json"
echo
echo "Deployed $sha and verified its running revision through Nginx."
