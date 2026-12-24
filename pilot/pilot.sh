#!/usr/bin/env bash
# Pilot site lifecycle. Usage: pilot.sh seed | up | down | wp <args> | destroy --yes
# seed copies the static-lab Woolberry starter volumes (read-only source, never started) into
# yooedge-pilot-wb-{db,html}; up rewrites the lab URL to http://localhost:8460 once.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
compose=(docker compose -p yooedge-pilot -f "$here/compose.yml")
image="mariadb:lts@sha256:b34e1f2b9d369e43e98f3345357ad009bbbe05ccba97c83f1ee616b6f614d021"
site="http://localhost:8460"
lab="http://localhost:8399"
wp() { taskset -c 0-7 "${compose[@]}" run --rm -T --entrypoint php cli -d memory_limit=1G /usr/local/bin/wp "$@"; }

case "${1:?command}" in
  seed)
    for pair in starter-wp-woolberry_db:yooedge-pilot-wb-db starter-wp-woolberry_html:yooedge-pilot-wb-html; do
        src="${pair%%:*}" dst="${pair##*:}"
        docker volume inspect "$dst" >/dev/null 2>&1 && { echo "pilot: $dst exists (destroy --yes first)" >&2; exit 1; }
        docker volume create --label yooedge-pilot=1 "$dst" >/dev/null
        echo "pilot: copying $src -> $dst" >&2
        docker run --rm --network none --pull never --cpuset-cpus 0-7 -v "$src:/from:ro" -v "$dst:/to" \
            --entrypoint sh "$image" -c 'cp -a /from/. /to/'
    done
    ;;
  up)
    [[ -d "$here/../dist/wordpress/yoolab-edge-images-for-yootheme-pro" ]] || "$here/../bin/build.sh" wordpress 0.1.0-dev >/dev/null
    taskset -c 0-7 "${compose[@]}" up -d --wait db app
    if [[ "$(wp option get siteurl)" != "$site" ]]; then
        wp search-replace "$lab" "$site" --all-tables --skip-columns=guid --report-changed-only
        wp search-replace "${lab//\//\\/}" "${site//\//\\/}" --all-tables --skip-columns=guid --report-changed-only
    fi
    echo "pilot: up at $site" >&2
    ;;
  down) "${compose[@]}" down ;;
  wp) shift; wp "$@" ;;
  destroy)
    [[ "${2:-}" == --yes ]] || { echo "pilot: destroy needs --yes" >&2; exit 2; }
    "${compose[@]}" down
    docker volume rm yooedge-pilot-wb-db yooedge-pilot-wb-html
    ;;
  *) echo "pilot: unknown command $1" >&2; exit 2 ;;
esac
