#!/bin/bash

# Helpers to run Uptime Kuma under rootless Podman and to plot its history.
# Source it to get the bg_utk_* functions, or run it: see bg_utk_usage.
#
# https://gemini.google.com/app/80015c8c657b658e
# http://localhost:3001/
# https://betterstack.com/community/guides/monitoring/uptime-kuma-guide/

projName=uptime-kuma
pathDb="$(podman volume inspect "${projName}" --format '{{.Mountpoint}}')/kuma.db"

thisDir="$(dirname "${BASH_SOURCE[0]}")"
# The venv's interpreter, so sourcing this file doesn't activate the venv in your shell
python="${thisDir}/../../.venv/bin/python3"
# diagnostic.py reads the live DB read-only: WAL mode lets it read while Uptime
# Kuma writes, and mode=ro stops SQLAlchemy from creating an empty file on a bad path
dbUriRo="sqlite:///file:${pathDb}?mode=ro&uri=true"
# Where bg_utk_clone_db puts a backup copy
pathDbClone=/tmp/uptime-kuma.db
outDir=/tmp/uptime-rixera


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


# - - - - - - - - - - - - - - - - - - - -
# Plots (diagnostic.py)

function bg_utk_clone_db()
{
    # sqlite3's .backup gives a consistent copy even while Uptime Kuma is writing
    sqlite3 "${pathDb}" ".backup '${pathDbClone}'" && echo "Cloned DB to ${pathDbClone}"
}


function bg_utk_plot_tag()
{
    # Usage: bg_utk_plot_tag [tag=rixera]
    local tag=${1:-rixera}
    "${python}" "${thisDir}"/diagnostic.py \
        --db-path "${dbUriRo}" \
        --tag "${tag}" \
        --single-plot \
        --out-dir "${outDir}"

    gwenview "${outDir}"
}


function bg_utk_plot_stn()
{
    # Usage: bg_utk_plot_stn [station=1] [weeks=2]
    local stn=${1:-1}
    local weeks=${2:-2}

    local date_to
    date_to=$(date +"%Y-%m-%d %H:%M")
    local date_from
    date_from=$(date -d "${weeks} weeks ago" +"%Y-%m-%d %H:%M")

    "${python}" "${thisDir}"/diagnostic.py \
        --db-path "${dbUriRo}" \
        --monitor stn"${stn}" \
        --out-dir "${outDir}" \
        --date-from "${date_from}" \
        --date-to "${date_to}"

    gwenview "${outDir}"
}


function bg_utk_plot_all()
{
    # Usage: bg_utk_plot_all [weeks=1]
    # Clean output dir, plot stations 2 and 4, open the viewer
    local weeks=${1:-1}
    mkdir -p "${outDir}"
    rm -fv "${outDir}"/*

    local stnId
    for stnId in 2 4; do
        bg_utk_plot_stn "${stnId}" "${weeks}"
    done

    gwenview "${outDir}"
}


# - - - - - - - - - - - - - - - - - - - -
# Command line

function bg_utk_usage()
{
    cat <<EOF
Usage: $(basename "${BASH_SOURCE[0]}") [OPTIONS] ACTION...
       source $(basename "${BASH_SOURCE[0]}")    # to get the bg_utk_* functions

Actions (run in the order given):
  -l, --list               List monitors with their interval and retry settings
      --start              Start the ${projName} container
      --stop               Stop and remove the container (the volume is kept)
  -r, --restart            Restart the container
  -a, --align TAG          Apply --interval/--maxretries/--retry-interval to
                           every monitor tagged TAG (restarts the container)
  -c, --clone-db           Back up the live DB to ${pathDbClone}
  -t, --plot-tag TAG       Plot all monitors tagged TAG, in one image
  -s, --plot-stn N         Plot monitor stnN over the last --weeks weeks
  -p, --plot-all           Plot stations 2 and 4, open gwenview

Options:
  -i, --interval SEC       Check interval, >= 20       (default: 60)
  -m, --maxretries N       Retries before going down   (default: 2)
  -R, --retry-interval SEC Retry interval, >= 20       (default: 20)
  -w, --weeks N            Weeks of history to plot    (default: 2, --plot-all: 1)
  -h, --help               Show this help

The plot actions read the live DB read-only. Plots go to ${outDir}.

Examples:
  $(basename "${BASH_SOURCE[0]}") -a rixera -i 60 -m 2 -R 20
  $(basename "${BASH_SOURCE[0]}") -s 4 -w 3
EOF
}


function bg_utk_main()
{
    local opts
    opts=$(getopt -n "$(basename "${BASH_SOURCE[0]}")" \
        -o 'hlra:ct:s:pi:m:R:w:' \
        -l 'help,list,start,stop,restart,align:,clone-db,plot-tag:,plot-stn:,plot-all,interval:,maxretries:,retry-interval:,weeks:' \
        -- "$@") || { bg_utk_usage >&2; return 2; }
    eval set -- "${opts}"

    # Options first, actions afterwards, so "-a TAG -i 30" works in any order
    local interval=60 maxretries=2 retry_interval=20 weeks=
    local -a actions=()
    while true; do
        case "$1" in
            -h|--help)           bg_utk_usage; return 0 ;;
            -l|--list)           actions+=(list); shift ;;
            --start)             actions+=(start); shift ;;
            --stop)              actions+=(stop); shift ;;
            -r|--restart)        actions+=(restart); shift ;;
            -a|--align)          actions+=("align:$2"); shift 2 ;;
            -c|--clone-db)       actions+=(clone); shift ;;
            -t|--plot-tag)       actions+=("plot-tag:$2"); shift 2 ;;
            -s|--plot-stn)       actions+=("plot-stn:$2"); shift 2 ;;
            -p|--plot-all)       actions+=(plot-all); shift ;;
            -i|--interval)       interval=$2; shift 2 ;;
            -m|--maxretries)     maxretries=$2; shift 2 ;;
            -R|--retry-interval) retry_interval=$2; shift 2 ;;
            -w|--weeks)          weeks=$2; shift 2 ;;
            --)                  shift; break ;;
        esac
    done
    if (( $# > 0 )); then
        echo "Unexpected argument: $1" >&2
        bg_utk_usage >&2
        return 2
    fi
    if (( ${#actions[@]} == 0 )); then
        bg_utk_usage >&2
        return 2
    fi

    local action
    for action in "${actions[@]}"; do
        case "${action}" in
            list)       bg_utk_list_all ;;
            start)      bg_utk_start ;;
            stop)       bg_utk_stop ;;
            restart)    bg_utk_restart ;;
            align:*)    bg_utk_align_monitor_tag "${action#align:}" "${interval}" "${maxretries}" "${retry_interval}" ;;
            clone)      bg_utk_clone_db ;;
            plot-tag:*) bg_utk_plot_tag "${action#plot-tag:}" ;;
            plot-stn:*) bg_utk_plot_stn "${action#plot-stn:}" "${weeks:-2}" ;;
            plot-all)   bg_utk_plot_all "${weeks:-1}" ;;
        esac || return $?
    done
}


if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    bg_utk_main "$@"
else
    echo "Sourced $(basename "${BASH_SOURCE[0]}"). Type bg_utk_ and tabulate to discover new functions."
fi
