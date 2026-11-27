#!/usr/bin/env bash
# Root-owned helper for sanitized evidence and the assignment's one-time reboot test.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID == 0 && $# == 1 ]] || exit 2
case "$1" in
  evidence)
    systemctl status week5-chat --no-pager || true
    systemctl show week5-chat -p User -p Group
    ls -ld /opt/week5 /opt/week5/current /opt/week5/releases/*
    ls -l /opt/week5/current/ /etc/week5/chat.env
    docker exec week5-db sh -c \
      'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot -NBe "SHOW GRANTS FOR '\''week5'\''@'\''localhost'\''; SHOW GRANTS FOR '\''week5'\''@'\''127.0.0.1'\'';"' \
      | python3 -c 'import re,sys; print(re.sub(r"IDENTIFIED BY PASSWORD .+?(?= WITH|$)", "[authentication secret removed]", sys.stdin.read(), flags=re.M))'
    docker exec week5-ollama ollama list
    docker exec week5-ollama ollama ps
    free -h
    df -h /
    ss -ltnp
    docker stats --no-stream --format '{{.Name}}: {{.MemUsage}}' week5-db week5-ollama
    cat /etc/week5/container-images.txt
    systemctl is-enabled week5-chat week5-runner docker
    uptime -s
    ;;
  reboot-test)
    [[ -f /etc/week5/allow-reboot-test ]] || {
      echo 'The one-time reboot test has already been used.' >&2; exit 1;
    }
    rm -- /etc/week5/allow-reboot-test
    systemctl reboot
    ;;
  *) exit 2 ;;
esac
