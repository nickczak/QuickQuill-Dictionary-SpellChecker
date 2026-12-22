#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $EUID == 0 ]] || { echo "Run with sudo" >&2; exit 1; }
for cmd in docker gh python3 flock nsenter unzip systemctl; do
  command -v "$cmd" >/dev/null || { echo "Install $cmd first" >&2; exit 1; }
done
docker compose version
cid=$(cd /srv/apps/quickquill && docker compose ps -q backend)
[[ $cid =~ ^[a-f0-9]{12,64}$ ]] || { echo "Expected one running backend service" >&2; exit 1; }
docker exec "$cid" sh -ec 'test -s /app/app.jar && test -s /app/libquickquill_engine.so'
install -d -m 0755 /usr/local/lib/quickquill
install -d -m 0700 /etc/quickquill
if [[ ! -s /etc/quickquill/update.env ]]; then
  read -rsp 'GitHub token (Actions and Contents read only): ' token
  echo
  [[ $token =~ ^[a-zA-Z0-9_]+$ ]] || exit 1
  GH_TOKEN=$token gh api 'repos/nickczak/QuickQuill-Dictionary-SpellChecker/actions/workflows/ci.yml/runs?per_page=1' --silent
  (umask 077; printf 'GH_TOKEN=%s\n' "$token" > /etc/quickquill/update.env)
  unset token
fi
install -m 0755 update-backend.sh check-backend.py /usr/local/lib/quickquill/
install -m 0644 quickquill-update.{timer,service} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now quickquill-update.timer
systemctl start quickquill-update.service
