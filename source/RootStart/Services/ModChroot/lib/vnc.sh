vnc_prepare_password() {
  local password_file handoff_file temporary_file
  password_file="$CHROOT_DIR${VNC_PASSWORD_FILE:-/root/.vnc/passwd}"
  handoff_file="${VNC_PASSWORD_HANDOFF_FILE:-$START_CHROOT_BASE/state/vnc-password.once}"
  temporary_file="$password_file.new"

  [ -s "$password_file" ] && return 0
  [ -s "$handoff_file" ] || return 1

  install -d -m 700 -o 0 -g 0 "$(dirname "$password_file")" || return 1
  umask 077
  if ! cat "$handoff_file" | chroot "$CHROOT_DIR" /usr/bin/env -i \
      PATH="$CHROOT_PATH" HOME=/root USER=root LOGNAME=root \
      /usr/bin/vncpasswd -f >"$temporary_file"; then
    rm -f "$temporary_file"
    return 1
  fi
  chown 0:0 "$temporary_file"
  chmod 600 "$temporary_file"
  mv -f "$temporary_file" "$password_file"
  rm -f "$handoff_file"
  log "vnc: configured protected password from the one-time deployment handoff"
}

vnc_start() {
  local launcher_pid
  [ "${VNC_ENABLE:-0}" = "1" ] || { log "vnc: disabled"; return 0; }

  if ! chroot "$CHROOT_DIR" /usr/bin/env -i PATH="$CHROOT_PATH" /bin/sh -c "command -v vncserver >/dev/null 2>&1"; then
    log "vnc: vncserver not installed; skip"
    return 0
  fi

  if ! vnc_prepare_password; then
    # VNC is a secondary workspace.  A missing password must not trap the
    # physical :0 desktop behind TigerVNC's interactive first-run question.
    log "vnc: no non-interactive password is configured; skipping $VNC_DISPLAY without delaying the :0 desktop"
    return 0
  fi

  log "vnc: clearing stale display $VNC_DISPLAY"
  chroot "$CHROOT_DIR" /usr/bin/env -i PATH="$CHROOT_PATH" HOME=/root USER=root LOGNAME=root /bin/sh -lc "vncserver -kill '$VNC_DISPLAY' >/dev/null 2>&1 || true; rm -f /tmp/.X${VNC_DISPLAY#:}-lock /tmp/.X11-unix/X${VNC_DISPLAY#:} 2>/dev/null || true"

  log "vnc: starting $VNC_DISPLAY geometry=$VNC_GEOMETRY localhost=$VNC_LOCALHOST"
  # TigerVNC's launcher can wait indefinitely for a broken legacy X startup.
  # :1 is an auxiliary workspace; waiting here would prevent the independent
  # Termux:X11 desktop on :0 from ever being launched.  Detach the request and
  # let its own log/status describe the VNC outcome instead of coupling it to
  # the phone-display lifecycle.
  setsid chroot "$CHROOT_DIR" /usr/bin/env -i PATH="$CHROOT_PATH" HOME=/root USER=root LOGNAME=root \
    /bin/sh -lc "vncserver '$VNC_DISPLAY' -geometry '$VNC_GEOMETRY' -localhost '$VNC_LOCALHOST' -rfbauth '$VNC_PASSWORD_FILE'" \
    >>"$RUNTIME_DIR/vnc.log" 2>&1 </dev/null &
  launcher_pid=$!
  printf '%s\n' "$launcher_pid" >"$RUNTIME_DIR/vnc-launch.pid"
  chmod 600 "$RUNTIME_DIR/vnc-launch.pid" 2>/dev/null || true
  log "vnc: launch submitted pid=$launcher_pid; continuing to the :0 desktop"
}

vnc_stop() {
  [ "${VNC_ENABLE:-0}" = "1" ] || return 0
  [ -x "$CHROOT_DIR/bin/sh" ] || return 0

  log "vnc: stopping $VNC_DISPLAY"
  chroot "$CHROOT_DIR" /usr/bin/env -i PATH="$CHROOT_PATH" HOME=/root USER=root LOGNAME=root /bin/sh -lc "vncserver -kill '$VNC_DISPLAY' >/dev/null 2>&1 || true" >/dev/null 2>&1 || true
}
