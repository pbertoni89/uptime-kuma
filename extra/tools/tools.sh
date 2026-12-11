#!/bin/bash

# https://gemini.google.com/app/80015c8c657b658e

projName=uptime-kuma
pathDb="$(podman volume inspect "${projName}" --format '{{.Mountpoint}}')/kuma.db"


function bg_utk_list_all()
{
	sqlite3 "${pathDb}" "SELECT id, name, interval, maxretries, retry_interval FROM monitor;"
}


function bg_utk_align_monitor_tag()
{
    # Usage: bg_utk_align_monitor_tag <tag> [interval=60] [maxretries=2] [retry_interval=20]
    local tag="${1}"
    local interval=${2:-60}
    local maxretries=${3:-2}
    local retry_interval=${4:-20}

    if [[ -z "${tag}" ]]; then
        echo "Usage: ${FUNCNAME[0]} <tag> [interval=60] [maxretries=2] [retry_interval=20]" >&2
        return 1
    fi
    local n
    for n in "${interval}" "${maxretries}" "${retry_interval}"; do
        if [[ ! "${n}" =~ ^[0-9]+$ ]]; then
            echo "Not a non-negative integer: '${n}'" >&2
            return 1
        fi
    done
    # Same lower bound as Uptime Kuma's UI
    if (( interval < 20 || retry_interval < 20 )); then
        echo "interval and retry_interval must be at least 20 seconds" >&2
        return 1
    fi
    # Escape single quotes for the SQL string literal
    local tagSql="${tag//\'/\'\'}"
    if [[ -z "$(sqlite3 "${pathDb}" "SELECT 1 FROM tag WHERE name = '${tagSql}';")" ]]; then
        echo "No such tag: '${tag}'" >&2
        return 1
    fi

    # Uptime Kuma keeps monitors in memory: edit the DB only while it's down.
    # Leave it stopped afterwards if it wasn't running to begin with.
    local wasRunning=0
    bg_utk_is_running && wasRunning=1
    (( wasRunning )) && bg_utk_stop
    sqlite3 "${pathDb}" "
  UPDATE monitor
  SET interval = ${interval},
      maxretries = ${maxretries},
      retry_interval = ${retry_interval}
  WHERE id IN (
    SELECT mt.monitor_id
    FROM monitor_tag mt
    JOIN tag t ON t.id = mt.tag_id
    WHERE t.name = '${tagSql}'
  );
  SELECT 'Updated ' || changes() || ' monitor(s)';
"
    local rc=$?
    (( wasRunning )) && bg_utk_start
    return ${rc}
}


function bg_utk_is_running()
{
    [[ "$(podman container inspect --format '{{.State.Running}}' "${projName}" 2>/dev/null)" == "true" ]]
}


function bg_utk_stop()
{
    # Stop/remove the container. This is safe, since it won't remove the related volume
    if ! bg_utk_is_running; then
        # Drop a leftover exited container, if any, so bg_utk_start can reuse the name
        podman rm -f --ignore "${projName}" >/dev/null
        echo "${projName} is already stopped" >&2
        return 1
    fi
    podman rm -f "${projName}"
}


function bg_utk_start()
{
    if bg_utk_is_running; then
        echo "${projName} is already running" >&2
        return 1
    fi
    # A leftover exited container would block the name
    podman rm -f --ignore "${projName}" >/dev/null
    podman run -d --restart=always \
    -p 3001:3001 \
    -v "${projName}":/app/data \
    -v /etc/hosts:/etc/hosts:ro \
    --dns 8.8.8.8 \
    --name "${projName}" \
    docker.io/louislam/"${projName}":latest
}


function bg_utk_restart()
{
    bg_utk_stop
    bg_utk_start
    echo "Uptime restarted. Have fun"
}
