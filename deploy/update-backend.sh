#!/usr/bin/env bash
# Runs on the Docker host. Only main pushes with successful CI are eligible.
set -euo pipefail
repo=nickczak/QuickQuill-Dictionary-SpellChecker
here=$(cd "$(dirname "$0")" && pwd)
cd /srv/apps/quickquill
state=/var/lib/quickquill-update
install -d -m 0700 "$state"
exec 9>"$state/lock"
flock -n 9 || exit 0
service=backend
latest_main() {
  gh api "repos/$repo/commits/main" --jq .sha
}
sha=$(latest_main)
[[ $sha =~ ^[a-f0-9]{40}$ ]] || exit 1
cid=$(docker compose ps -q "$service")
[[ $cid =~ ^[a-f0-9]{12,64}$ ]] || { echo "Expected one running backend" >&2; exit 1; }
previous=$(docker inspect -f '{{.Image}}' "$cid")
image="quickquill-local/backend:$sha"
if [[ $(docker inspect -f '{{.Config.Image}}' "$cid") == "$image" ]]; then exit 0; fi
run=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=$sha&per_page=1" \
  --jq '.workflow_runs[0] | select(.conclusion == "success") | .id')
if [[ ! $run =~ ^[0-9]+$ ]]; then
  echo "Waiting for successful main CI at $sha"
  exit 0
fi

# Refuse to recreate a container whose dictionary exists only in its writable layer.
docker diff "$cid" > "$state/container-diff"
if grep -E '^[AC] .*\.db$' "$state/container-diff" >/dev/null; then
  echo "Database files changed inside the container. Persist them before deploying." >&2
  exit 1
fi

# Keep a stable base so repeated builds don't stack layers or replace the dictionary.
base=quickquill-local/runtime:base
if ! docker image inspect "$base" >/dev/null 2>&1; then
  docker image tag "$previous" "$base"
fi
docker exec "$cid" sh -ec 'test -s /app/app.jar && test -s /app/libquickquill_engine.so'
docker inspect -f '{{json .Mounts}}' "$cid" | python3 -c '
import json,sys
for mount in json.load(sys.stdin):
    if mount["Destination"].rstrip("/") in ("/app","/app/app.jar","/app/libquickquill_engine.so"):
        sys.exit("A mount masks the application binaries. No changes made.")
'
stage=$(mktemp -d "$state/build.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
for name in engine studio; do
  gh run download "$run" -R "$repo" -n "$name-$sha" -D "$stage/$name"
done
mv "$stage/engine/libquickquill_engine.so" "$stage/libquickquill_engine.so"
mv "$stage"/studio/*.jar "$stage/app.jar"
test -s "$stage/libquickquill_engine.so"
unzip -tq "$stage/app.jar" >/dev/null
chmod 0644 "$stage/app.jar" "$stage/libquickquill_engine.so"
docker build -t "$image" -f - "$stage" <<'DOCKER'
FROM quickquill-local/runtime:base
COPY app.jar libquickquill_engine.so /app/
DOCKER
[[ $(latest_main) == "$sha" ]] || exit 0
[[ $(docker compose ps -q "$service") == "$cid" ]] || exit 1

# Respect the running project's actual file list, including any local overrides.
files=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.config_files"}}' "$cid")
IFS=, read -ra paths <<< "$files"
compose=(docker compose)
for path in "${paths[@]}"; do
  [[ -f $path ]] || { echo "Missing Compose file: $path" >&2; exit 1; }
  [[ $path == "$state/image.yml" ]] && continue
  compose+=(-f "$path")
done
deploy() {
  printf 'services:\n  backend:\n    image: "%s"\n' "$1" > "$state/image.yml.tmp" || return 1
  mv "$state/image.yml.tmp" "$state/image.yml" || return 1
  "${compose[@]}" -f "$state/image.yml" up -d --no-deps --no-build --pull never --force-recreate "$service"
}
check() {
  local id pid
  for _ in {1..30}; do
    id=$(docker compose ps -q "$service") || return 1
    if [[ -n $id ]] && [[ $(docker inspect -f '{{.Config.Image}}' "$id") == "$image" ]]; then
      pid=$(docker inspect -f '{{.State.Pid}}' "$id") || return 1
      if [[ $pid =~ ^[1-9][0-9]*$ ]] && nsenter -t "$pid" -n python3 "$here/check-backend.py" http://127.0.0.1:8080; then
        return 0
      fi
    fi
    sleep 4
  done
  return 1
}

docker image tag "$previous" quickquill-local/backend:previous
rollback() {
  trap - ERR INT TERM
  echo "Restoring previous backend image" >&2
  deploy quickquill-local/backend:previous
  exit 1
}
trap rollback INT TERM
deploy "$image" || rollback
check || rollback
trap - ERR INT TERM
echo "Deployed $sha"
# Only untag older images produced by this updater. Keep the rollback tag.
docker image ls quickquill-local/backend --format '{{.Tag}}' | while read -r tag; do
  if [[ $tag =~ ^[0-9a-f]{40}$ && $tag != "$sha" ]]; then
    docker image rm "quickquill-local/backend:$tag" || true
  fi
done
