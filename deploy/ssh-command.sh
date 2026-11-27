#!/usr/bin/env bash
set -euo pipefail
if [[ ${SSH_ORIGINAL_COMMAND:-} =~ ^deploy\ ([0-9a-f]{40})$ ]]; then
    exec sudo -n /usr/local/sbin/week5-deploy "${BASH_REMATCH[1]}"
fi
echo 'Only a Week 5 deployment with a full Git commit SHA is accepted.' >&2
exit 1
