#!/bin/bash

# https://gemini.google.com/app/80015c8c657b658e
#
# http://localhost:3001/
#
# https://betterstack.com/community/guides/monitoring/uptime-kuma-guide/

UTK_NAME="uptime-kuma"

thisDir="$(dirname "${BASH_SOURCE[0]}")"
outDir=/tmp/uptime-rixera

source "${thisDir}"/../../.venv/bin/activate


function bg_utk_clone_db() {
    local dbPath
    dbPath=$(docker inspect -f '{{ range .Mounts }}{{ if eq .Destination "/app/data" }}{{ .Source }}{{ end }}{{ end }}' "${UTK_NAME}")
    dbPath=$(sudo find "${dbPath}" -name kuma.db)
    sudo cp -v "${dbPath}" /tmp/uptime-kuma.db
}


function bg_utk_restart() {
    docker rm -f "${UTK_NAME}"

    if [[ -n ${networkIsolate} ]]; then
        run -d --restart=always \
            -p 3001:3001 \
            -v "${UTK_NAME}":/app/data \
            --add-host=host.docker.internal:host-gateway \
            --name "${UTK_NAME}" \
            louislam/uptime-kuma:1
    else
        # WARNING: Published ports are discarded when using host network mode
        docker run -d --restart=always \
            --network host \
            -v "${UTK_NAME}":/app/data \
            --name "${UTK_NAME}" \
            louislam/uptime-kuma:1
    fi

    python3 -m http.server 8000
}


function bg_utk_plot_rixera() {
    python3 "${thisDir}"/diagnostic.py \
        --tag rixera \
        --single-plot \
        --out-dir "${outDir}"
}


function bg_utk_plot_stn() {
    local stn=${1:-1}
    local weeks=${2:-2}

    # Calculate dates dynamically
    local date_to
    date_to=$(date +"%Y-%m-%d %H:%M")
    local date_from
    date_from=$(date -d "${weeks} weeks ago" +"%Y-%m-%d %H:%M")

    python3 "${thisDir}"/diagnostic.py \
        --monitor stn"${stn}" \
        --out-dir "${outDir}" \
        --date-from "${date_from}" \
        --date-to "${date_to}"
}


function bg_utk_plot_all() {
    # bg_utk_clone_db
    rm -v "${outDir}"/*

    # bg_utk_plot_rixera
    for stnId in 2 4; do
        bg_utk_plot_stn "${stnId}" 1
    done

    gwenview "${outDir}"
}

# - - - - - - - - - -  - - - - - - - - -

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  # bg_utk_restart
  bg_utk_plot_all
else
  echo "Sourced $(basename "${BASH_SOURCE[0]}"). Type bg_utk_ and tabulate to discover new functions."
fi
