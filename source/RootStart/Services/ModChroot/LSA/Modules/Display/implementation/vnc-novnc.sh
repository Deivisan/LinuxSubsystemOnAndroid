#!/data/data/com.termux/files/usr/bin/bash
# Managed Linux desktop fallback for Android builds whose shell cannot host
# the Termux:X11 CmdEntryPoint (app_process exits without creating X0).
#
# This backend owns its own display, VNC server, web bridge and session.
# It never touches a display or port it did not create, so a manually started
# Xvnc on another display keeps running.

: "${LSA_VNC_USER:=}"
: "${LSA_VNC_GEOMETRY:=1220x2712}"
: "${LSA_VNC_DEPTH:=24}"
: "${LSA_VNC_DISPLAY_FIRST:=3}"
: "${LSA_VNC_DISPLAY_LAST:=9}"
: "${LSA_VNC_PORT_FIRST:=6080}"
: "${LSA_VNC_PORT_LAST:=6090}"
: "${LSA_VNC_OPEN_BROWSER:=0}"

lsa_vnc_root() { printf '%s' "${LSA_CHROOT_DIR:-/data/local/linux}"; }
lsa_vnc_state() {
    printf '%s' "${LSA_RUNTIME_DIR:-${START_CHROOT_BASE:-/data/local/RootStart/Services/ModChroot}/runtime}/display-vnc-novnc"
}
lsa_vnc_log() {
    local state
    state="$(lsa_vnc_state)"
    mkdir -p "$state" || return 1
    chmod 700 "$state" 2>/dev/null || true
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$state/backend.log"
}

lsa_vnc_user() {
    local configured="${LSA_VNC_USER:-}" policy root
    root="$(lsa_vnc_root)"
    if [ -z "$configured" ]; then
        policy="${LSA_START_BASE:-/data/local/RootStart/Services/ModChroot}/state/desktop-user.conf"
        if [ -r "$policy" ]; then
            configured="$(sed -n "s/^LSA_DESKTOP_USER='\([^']*\)'.*/\1/p" "$policy" | head -n 1)"
        fi
    fi
    [ -n "$configured" ] || configured="$(awk -F: '$3 >= 1000 && $3 < 60000 { print $1; exit }' "$root/etc/passwd" 2>/dev/null)"
    printf '%s' "${configured:-user}"
}

lsa_vnc_port_open() {
    local port="$1"
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null
}

lsa_vnc_display_free() {
    local number="$1" root
    root="$(lsa_vnc_root)"
    [ -e "$root/tmp/.X11-unix/X$number" ] && return 1
    [ -e "$root/tmp/.X${number}-lock" ] && return 1
    return 0
}

lsa_vnc_pick_port() {
    local port
    for port in $(seq "$LSA_VNC_PORT_FIRST" "$LSA_VNC_PORT_LAST"); do
        if ! lsa_vnc_port_open "$port"; then
            printf '%s' "$port"
            return 0
        fi
    done
    return 1
}

lsa_vnc_require() {
    local root
    root="$(lsa_vnc_root)"
    [ -x "$root/bin/sh" ] || { printf 'Linux rootfs is not executable: %s' "$root"; return 3; }
    # Resolve inside the rootfs: Xvnc is an absolute /etc/alternatives symlink,
    # so a host-side test would look at the Android root instead.
    if ! chroot "$root" /bin/sh -c '[ -x /usr/bin/Xvnc ] && [ -x /usr/bin/startlxde ] && [ -x /usr/bin/su ] && [ -x /usr/bin/websockify ] && [ -r /usr/share/novnc/vnc.html ]'; then
        printf 'missing Xvnc, startlxde, su, websockify or noVNC inside %s (install tigervnc-standalone-server, lxde, python3-websockify and novnc)' "$root"
        return 3
    fi
    return 0
}

# The backend normally runs inside ModChroot's private mount namespace, where
# /dev, /sys, /proc and /dev/pts are already mounted.  A standalone start (the
# documented reproducer) may run before that, so mount only what is missing and
# record it, to avoid unmounting a tree owned by the running session.
lsa_vnc_ensure_mounts() {
    local root state
    root="$(lsa_vnc_root)"
    state="$(lsa_vnc_state)"
    mkdir -p "$state" "$root/dev" "$root/sys" "$root/proc" || return 1
    if [ ! -e "$root/dev/null" ]; then
        mount --bind /dev "$root/dev" || return 1
        printf 'dev\n' >>"$state/mounts.owned"
    fi
    if [ ! -e "$root/dev/pts/0" ] && [ ! -e "$root/dev/pts/ptmx" ]; then
        mkdir -p "$root/dev/pts"
        mount --bind /dev/pts "$root/dev/pts" || return 1
        printf 'dev/pts\n' >>"$state/mounts.owned"
    fi
    if [ ! -e "$root/proc/self/status" ]; then
        mount -t proc proc "$root/proc" || return 1
        printf 'proc\n' >>"$state/mounts.owned"
    fi
    if [ ! -e "$root/sys/class" ]; then
        mount --bind /sys "$root/sys" || return 1
        printf 'sys\n' >>"$state/mounts.owned"
    fi
    return 0
}


backend_display_vnc_novnc_probe() {
    lsa_vnc_require || return $?
    printf 'Xvnc, LXDE, websockify and noVNC are installed in %s' "$(lsa_vnc_root)"
}

backend_display_vnc_novnc_start() {
    local root state number port user pid rfb_port i session_pid
    root="$(lsa_vnc_root)"
    state="$(lsa_vnc_state)"
    lsa_vnc_require || return $?
    if [ -r "$state/instance.env" ]; then
        # shellcheck source=/dev/null
        . "$state/instance.env"
        if [ -n "${VNC_PID:-}" ] && kill -0 "$VNC_PID" 2>/dev/null &&
           [ -n "${SESSION_PID:-}" ] && kill -0 "$SESSION_PID" 2>/dev/null &&
           [ -n "${WEBSOCKIFY_PID:-}" ] && kill -0 "$WEBSOCKIFY_PID" 2>/dev/null; then
            printf 'VNC desktop already running on :%s (http://127.0.0.1:%s/vnc.html)' "$VNC_DISPLAY" "$WEBSOCKIFY_PORT"
            return 0
        fi
    fi
    rm -f "$state/instance.env" "$state/mounts.owned"
    mkdir -p "$state" "$root/tmp/.X11-unix" || return 1
    chmod 700 "$state"
    chmod 1777 "$root/tmp" "$root/tmp/.X11-unix" 2>/dev/null || true
    lsa_vnc_ensure_mounts || { printf 'cannot prepare /dev,/sys,/proc,/dev/pts in %s' "$root"; return 1; }

    number=''
    for i in $(seq "$LSA_VNC_DISPLAY_FIRST" "$LSA_VNC_DISPLAY_LAST"); do
        if lsa_vnc_display_free "$i"; then number="$i"; break; fi
    done
    [ -n "$number" ] || { printf 'no free X display between :%s and :%s' "$LSA_VNC_DISPLAY_FIRST" "$LSA_VNC_DISPLAY_LAST"; return 1; }
    port="$(lsa_vnc_pick_port)" || { printf 'no free websockify port between %s and %s' "$LSA_VNC_PORT_FIRST" "$LSA_VNC_PORT_LAST"; return 1; }
    user="$(lsa_vnc_user)"
    rfb_port=$((5900 + number))

    set --
    [ -x /system/bin/setsid ] && set -- /system/bin/setsid
    nohup "$@" chroot "$root" /usr/bin/Xvnc ":$number" \
        -geometry "$LSA_VNC_GEOMETRY" -depth "$LSA_VNC_DEPTH" \
        -rfbport "$rfb_port" -SecurityTypes None -localhost -ac -AlwaysShared \
        >"$state/xvnc.log" 2>&1 &
    pid=$!
    echo "$pid" >"$state/xvnc.pid"
    lsa_vnc_log "start Xvnc display=:$number port=$rfb_port pid=$pid user=$user"

    i=0
    while [ "$i" -lt 100 ]; do
        [ -S "$root/tmp/.X11-unix/X$number" ] && break
        kill -0 "$pid" 2>/dev/null || break
        i=$((i + 1))
        sleep 0.1
    done
    if [ ! -S "$root/tmp/.X11-unix/X$number" ]; then
        lsa_vnc_log "Xvnc failed to create X$number"
        kill "$pid" 2>/dev/null || true
        printf 'Xvnc did not create %s/tmp/.X11-unix/X%s; see %s/xvnc.log' "$root" "$number" "$state"
        return 1
    fi

    nohup "$@" chroot "$root" /usr/bin/su -s /bin/sh "$user" \
        -c "HOME=/home/$user DISPLAY=:$number exec startlxde" \
        >"$state/session.log" 2>&1 &
    session_pid=$!
    echo "$session_pid" >"$state/session.pid"
    lsa_vnc_log "start LXDE session display=:$number user=$user pid=$session_pid"

    nohup "$@" chroot "$root" /usr/bin/websockify "127.0.0.1:$port" \
        --web /usr/share/novnc "127.0.0.1:$rfb_port" \
        >"$state/websockify.log" 2>&1 &
    pid=$!
    echo "$pid" >"$state/websockify.pid"
    lsa_vnc_log "start websockify port=$port pid=$pid"

    i=0
    while [ "$i" -lt 100 ]; do
        lsa_vnc_port_open "$port" && break
        kill -0 "$pid" 2>/dev/null || break
        i=$((i + 1))
        sleep 0.1
    done
    if ! lsa_vnc_port_open "$port"; then
        lsa_vnc_log "websockify failed to listen on $port"
        kill "$(cat "$state/xvnc.pid" 2>/dev/null)" 2>/dev/null || true
        printf 'websockify did not listen on 127.0.0.1:%s; see %s/websockify.log' "$port" "$state"
        return 1
    fi

    {
        printf 'VNC_DISPLAY=%s\n' "$number"
        printf 'VNC_GEOMETRY=%s\n' "$LSA_VNC_GEOMETRY"
        printf 'VNC_USER=%s\n' "$user"
        printf 'RFB_PORT=%s\n' "$rfb_port"
        printf 'WEBSOCKIFY_PORT=%s\n' "$port"
        printf 'VNC_PID=%s\n' "$(cat "$state/xvnc.pid")"
        printf 'SESSION_PID=%s\n' "$(cat "$state/session.pid")"
        printf 'WEBSOCKIFY_PID=%s\n' "$(cat "$state/websockify.pid")"
    } >"$state/instance.env"
    chmod 600 "$state/instance.env"

    if [ "$LSA_VNC_OPEN_BROWSER" = 1 ] && [ -x /system/bin/am ]; then
        /system/bin/am start --user 0 -a android.intent.action.VIEW \
            -d "http://127.0.0.1:$port/vnc.html?autoconnect=1&resize=scale" \
            >/dev/null 2>&1 || lsa_vnc_log "browser open failed"
    fi
    printf 'VNC desktop :%s running as %s: http://127.0.0.1:%s/vnc.html?autoconnect=1&resize=scale' \
        "$number" "$user" "$port"
}

backend_display_vnc_novnc_status() {
    local state
    state="$(lsa_vnc_state)"
    [ -r "$state/instance.env" ] || { printf STOPPED; return 0; }
    # shellcheck source=/dev/null
    . "$state/instance.env"
    local xvnc=0 ws=0 session=0
    [ -n "${VNC_PID:-}" ] && kill -0 "$VNC_PID" 2>/dev/null && xvnc=1
    [ -n "${SESSION_PID:-}" ] && kill -0 "$SESSION_PID" 2>/dev/null && session=1
    [ -n "${WEBSOCKIFY_PID:-}" ] && kill -0 "$WEBSOCKIFY_PID" 2>/dev/null && ws=1
    if [ "$xvnc" = 1 ] && [ "$session" = 1 ] && [ "$ws" = 1 ] && lsa_vnc_port_open "${WEBSOCKIFY_PORT:-0}"; then
        printf RUNNING
    elif [ "$xvnc" = 1 ] || [ "$session" = 1 ] || [ "$ws" = 1 ]; then
        printf DEGRADED
    else
        printf STOPPED
    fi
}

backend_display_vnc_novnc_stop() {
    local state pid i root alive
    state="$(lsa_vnc_state)"
    root="$(lsa_vnc_root)"
    if [ -r "$state/instance.env" ]; then
        # shellcheck source=/dev/null
        . "$state/instance.env"
        for pid in "${SESSION_PID:-}" "${WEBSOCKIFY_PID:-}" "${VNC_PID:-}"; do
            [ -n "$pid" ] || continue
            kill "$pid" 2>/dev/null || true
        done
        i=0
        while [ "$i" -lt 50 ]; do
            alive=0
            for pid in "${SESSION_PID:-}" "${WEBSOCKIFY_PID:-}" "${VNC_PID:-}"; do
                [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=1
            done
            [ "$alive" = 0 ] && break
            i=$((i + 1))
            sleep 0.1
        done
        for pid in "${SESSION_PID:-}" "${WEBSOCKIFY_PID:-}" "${VNC_PID:-}"; do
            [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
        done
        [ -n "${VNC_DISPLAY:-}" ] && rm -f "$root/tmp/.X${VNC_DISPLAY}-lock" "$root/tmp/.X11-unix/X${VNC_DISPLAY}" 2>/dev/null
        lsa_vnc_log "stop display=:${VNC_DISPLAY:-?} websockify=${WEBSOCKIFY_PORT:-?}"
    fi
    if [ -r "$state/mounts.owned" ]; then
        while IFS= read -r m; do
            case "$m" in
                dev/pts) umount "$root/dev/pts" 2>/dev/null || true ;;
                dev) umount "$root/dev" 2>/dev/null || true ;;
                proc) umount "$root/proc" 2>/dev/null || true ;;
                sys) umount "$root/sys" 2>/dev/null || true ;;
            esac
        done <"$state/mounts.owned"
        rm -f "$state/mounts.owned"
    fi
    rm -f "$state/instance.env" "$state/xvnc.pid" "$state/websockify.pid" "$state/session.pid" "$root/root/.lsa-vnc-xstartup"
    printf 'VNC desktop stopped (other displays and ports were not touched)'
}

backend_display_vnc_novnc_health() {
    local state
    state="$(lsa_vnc_state)"
    [ -r "$state/instance.env" ] || { printf 'VNC desktop is not running'; return 1; }
    # shellcheck source=/dev/null
    . "$state/instance.env"
    lsa_vnc_port_open "${WEBSOCKIFY_PORT:-0}" || { printf 'websockify port %s is closed' "${WEBSOCKIFY_PORT:-?}"; return 1; }
    [ -S "$(lsa_vnc_root)/tmp/.X11-unix/X${VNC_DISPLAY:-0}" ] || { printf 'X%s socket is absent' "${VNC_DISPLAY:-?}"; return 1; }
    [ -n "${SESSION_PID:-}" ] && kill -0 "$SESSION_PID" 2>/dev/null || { printf 'LXDE session process is not running'; return 1; }
    printf 'display :%s and http://127.0.0.1:%s/vnc.html are reachable' "${VNC_DISPLAY:-?}" "${WEBSOCKIFY_PORT:-?}"
}
