#!/bin/sh
# Runs the knot admin commands sent to the app's stdin and shows what they
# print in the Log tab, so members, invites and bans work without a shell on
# the host.
#
# Home Assistant sends them with the `hassio.app_stdin` action, which only
# administrators may use:
#
#   action: hassio.app_stdin
#   data:
#     app: <this app's slug>
#     input: member add did:plc:abc123
#
# It sends `input` as JSON, one message per line: text arrives as
# "member add did:plc:abc123". Plain text lines work too.
#
#   invite                        a single-use invite code (two days)
#   member add|remove <did>       let an account create repositories, or not
#   ban|unban <did>               block an account from the knot, or not
#   doctor                        check that relays and tangled.org reach it
#   help                          these
#
# The admin commands go to the knot's public address (https://<hostname>),
# so they work once the tunnel or proxy in front of the knot does. Nothing is
# run by a shell.
set -u

# A command that takes longer than this is stopped, so that the next one runs.
LIMIT=120

log() { echo "[command] $*"; }

usage() {
  log "Send one of these with the hassio.app_stdin action:"
  log "  invite                    a single-use invite code, valid for two days"
  log "  member add <did>          let an account create repositories"
  log "  member remove <did>       take that back"
  log "  ban <did> / unban <did>   block an account from the knot, or unblock it"
  log "  doctor                    check that relays and tangled.org can reach the knot"
}

# knot ARG... -> run knot-server with the app's configuration, as the knot user.
knot() {
  log "knot-server $*"
  timeout "$LIMIT" setpriv --reuid=knot --regid=knot --init-groups --no-new-privs \
    /usr/bin/knot-server "$@" </dev/null 2>&1
  status=$?
  case "$status" in
    0) log "done" ;;
    124) log "stopped after ${LIMIT}s" ;;
    *) log "failed (exit $status)" ;;
  esac
}

# did ARG -> ARG when it is one DID, else a message and failure.
did() {
  case "${1:-}" in
    did:plc:* | did:web:*) return 0 ;;
    "") log "This needs a DID, such as did:plc:abc123." ;;
    *) log "'$1' isn't a DID. Look a handle up at https://pds.ls to find its did:plc:..." ;;
  esac
  return 1
}

# run ARG... -> run one command.
run() {
  case "${1:-help}" in
    help | -h | --help) usage ;;
    invite | create-invite-code)
      [ "$#" -eq 1 ] || { usage; return; }
      knot admin create-invite-code
      ;;
    member)
      if [ "$#" -ne 3 ] || { [ "$2" != add ] && [ "$2" != remove ]; }; then
        usage
        return
      fi
      did "$3" || return
      knot admin member "$2" "$3"
      ;;
    ban | unban)
      [ "$#" -eq 2 ] || { usage; return; }
      did "$2" || return
      knot admin user "$1" "$2"
      ;;
    doctor)
      [ "$#" -eq 1 ] || { usage; return; }
      knot doctor
      ;;
    *)
      log "Unknown command: $1"
      usage
      ;;
  esac
}

# handle LINE -> run what one line of stdin asks for.
handle() {
  line="$1"
  # Home Assistant sends JSON; anything that isn't JSON is taken as plain text.
  if kind="$(printf '%s' "$line" | jq -r 'type' 2>/dev/null)"; then
    if [ "$kind" != string ]; then
      log "Send text, such as: member add did:plc:abc123"
      return
    fi
    text="$(printf '%s' "$line" | jq -r '.')"
  else
    text="$line"
  fi
  set -f
  # shellcheck disable=SC2086 # split into words on purpose, without globbing
  set -- $text
  set +f
  run "$@"
}

while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    *[![:space:]]*) handle "$line" ;;
  esac
done
