log_init() {
  mkdir -p "$RUNTIME_DIR"
  touch "$LOG_FILE"
  chmod 644 "$LOG_FILE" 2>/dev/null || true
  exec > >(tee -a "$LOG_FILE") 2>&1
}

lsa_console_emit() {
  local level="$1" phase="$2" message="$3" timestamp
  local package="${LSA_DEPLOY_CONSOLE_PACKAGE:-com.phsphorus.lsa.x11}"
  local action="$package.LSA_DEPLOY_EVENT"
  timestamp="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  message="${message//$'\r'/ }"
  message="${message//$'\n'/ }"
  message="${message//$'\t'/ }"
  message="${message:0:900}"

  # The Android activity retains its history for post-crash diagnosis. Keep
  # that user-facing history from becoming another place to retain a future
  # caller's assignment-shaped credential.
  case "$message" in
    *password=*|*password:*|*PASSWORD=*|*PASSWORD:*|*secret=*|*secret:*|*token=*|*token:*)
      message='sensitive runtime detail withheld'
      ;;
  esac

  # This is a one-way status surface only.  It is deliberately best-effort so
  # a missing Android UI can never interfere with a Linux lifecycle.
  /system/bin/pm path "$package" >/dev/null 2>&1 || return 0
  /system/bin/am broadcast --user 0 -a "$action" -p "$package" \
    --es timestamp "$timestamp" --es level "$level" \
    --es phase "$phase" --es message "$message" >/dev/null 2>&1 || true
}

log() {
  local message="$*" level=INFO
  case "$message" in
    *FATAL*|*ERROR*|*" failed"*|*" unavailable"*) level=ERROR ;;
    *WARNING*) level=WARNING ;;
  esac
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$message"
  lsa_console_emit "$level" runtime "$message"
}
