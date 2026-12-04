#!/bin/sh
# Home Assistant wrapper for a Tangled knot (knot-server).
#
# Reads the app options written by the Supervisor, exports the KNOT_*
# environment variables documented in Tangled's knot configuration reference,
# sets up the data folder and the master key, starts the optional cloudflared
# helper and the stdin command reader in the background, then execs
# knot-server as the unprivileged `knot` user.
set -eu

OPTIONS=/data/options.json
KNOT_DATA=/data/knot
MASTER_KEY_FILE=/data/master.key
RUN_DIR=/tmp/ha

log() { echo "[ha-tangled] $*"; }
die() { echo "[ha-tangled] ERROR: $*" >&2; exit 1; }

# opt NAME -> value as text; empty when unset or null. Booleans print true/false.
opt() {
  jq -r --arg k "$1" 'if has($k) and .[$k] != null then .[$k] | tostring else "" end' "$OPTIONS"
}

# forever NAME COMMAND... -> run COMMAND in the background, restarting it
# whenever it exits. The delay doubles (10s up to 5 min) while it keeps failing
# quickly, e.g. with a bad token or no network yet. The knot itself runs in
# the foreground, so the app stops (and the watchdog restarts it) only when
# the knot does.
forever() {
  name="$1"
  shift
  (
    delay=10
    while :; do
      started="$(date +%s)"
      "$@" || true
      [ "$(($(date +%s) - started))" -ge 60 ] && delay=10
      log "$name exited; restarting in ${delay}s"
      sleep "$delay"
      delay=$((delay * 2))
      [ "$delay" -gt 300 ] && delay=300
    done
  ) &
}

# did_ok VALUE -> whether VALUE looks like an atproto DID the knot accepts.
did_ok() {
  case "$1" in
    did:plc:*[!a-z2-7]* | did:plc:) return 1 ;;
    did:plc:*) return 0 ;;
    did:web:*[!A-Za-z0-9.:%-]* | did:web:) return 1 ;;
    did:web:*) return 0 ;;
    *) return 1 ;;
  esac
}

# did_hint VALUE -> why VALUE isn't a DID, and where to find the right one.
did_hint() {
  case "$1" in
    did:*) echo "'$1' is not a valid did:plc or did:web DID." ;;
    *.*) echo "'$1' looks like a handle. Use the account's DID instead (it starts with did:plc:); look the handle up at https://pds.ls or open https://${1#@}/.well-known/atproto-did." ;;
    *) echo "'$1' is not a DID. It starts with did:plc: (look your handle up at https://pds.ls)." ;;
  esac
}

[ -f "$OPTIONS" ] || die "$OPTIONS not found. Is this running as a Home Assistant app?"
# The options include the master key and the tunnel token: root's alone.
chmod 0600 "$OPTIONS"

# --- Hostname: the knot's permanent identity -----------------------------------
hostname="$(opt hostname | tr '[:upper:]' '[:lower:]')"
hostname="${hostname#http://}"
hostname="${hostname#https://}"
hostname="${hostname%%/*}"
[ -n "$hostname" ] || die "Set the 'hostname' option to the public name of this knot, e.g. knot.example.com. It becomes the knot's identity (did:web:<hostname>), so pick one you will keep."
case "$hostname" in
  *[!a-z0-9.-]* | .* | *. | *..* | [!a-z0-9]* | *[!a-z0-9])
    die "'hostname' must be a plain DNS name such as knot.example.com, without a port or path (got '$hostname')."
    ;;
  *.*) ;;
  *) die "'hostname' must be a public DNS name with a dot in it, such as knot.example.com (got '$hostname')." ;;
esac
export KNOT_HOSTNAME="$hostname"

# --- Owner, admins, contact -------------------------------------------------------
owner="$(opt owner)"
[ -n "$owner" ] || die "Set the 'owner' option to your atproto DID (did:plc:...). It owns the knot and is checked when you add the knot on tangled.org."
did_ok "$owner" || die "owner: $(did_hint "$owner")"
admins="$owner"
count="$(jq '(.admins // []) | length' "$OPTIONS")"
i=0
while [ "$i" -lt "$count" ]; do
  admin="$(jq -r ".admins[$i]" "$OPTIONS")"
  did_ok "$admin" || die "admins: $(did_hint "$admin")"
  case ",$admins," in
    *",$admin,"*) ;;
    *) admins="$admins,$admin" ;;
  esac
  i=$((i + 1))
done
# The first admin is the knot's owner.
export KNOT_ADMINS="$admins"

contact_email="$(opt contact_email)"
case "$contact_email" in
  "") die "Set the 'contact_email' option. Tangled requires an operator contact address, which the knot publishes in its description." ;;
  *@*.*) ;;
  *) die "'contact_email' must be an email address (got '$contact_email')." ;;
esac
export KNOT_CONTACT_EMAIL="$contact_email"

# --- Fixed choices for running inside Home Assistant -------------------------------
# Everything lives in the app's data folder, owned by the knot user. LFS must
# be outside the repositories folder.
export KNOT_SCAN_PATH="$KNOT_DATA/repos"
export KNOT_LFS_STORE_PATH="$KNOT_DATA/lfs"
export KNOT_SEALED_KEY_FILE="$KNOT_DATA/secrets/sealed-keys"
export KNOT_SSH_HOST_KEY_FILE="$KNOT_DATA/ssh/host_key"
export KNOT_PLC_DIRECTORY=https://plc.directory
export KNOT_LISTEN_ADDR="[::]:5555"
export KNOT_SSH_LISTEN_ADDR="[::]:2222"
# Cloudflare Tunnel terminates TLS; cloudflared connects from localhost and
# sets X-Forwarded-For. Only it is trusted to set that header, so a LAN client
# using the optional host port can't fake its address for rate limits.
export KNOT_XRPC_TRUSTED_PROXY_HEADER=x-forwarded-for
export KNOT_XRPC_TRUSTED_PROXIES="127.0.0.1,::1"

admission="$(opt admission)"
export KNOT_ADMISSION="${admission:-closed}"
object_format="$(opt git_object_format)"
export KNOT_GIT_OBJECT_FORMAT="${object_format:-sha1}"
log_level="$(opt log_level)"
export RUST_LOG="${log_level:-info}"

# --- Extra environment variables (after the fixed choices, so they override) -----
count="$(jq '(.env_vars // []) | length' "$OPTIONS")"
i=0
while [ "$i" -lt "$count" ]; do
  name="$(jq -r ".env_vars[$i].name" "$OPTIONS")"
  value="$(jq -r ".env_vars[$i].value" "$OPTIONS")"
  case "$name" in
    "" | [0-9]* | *[!A-Za-z0-9_]*) die "env_vars: invalid variable name '$name'" ;;
    KNOT_MASTER_KEY | KNOT_MASTER_KEY_ENV | KNOT_HA_ADMIN_SECRET | KNOT_LEGACY_ADMIN_SECRET_ENV)
      die "env_vars: $name is set by the app; use the master_key option for the master key."
      ;;
  esac
  export "$name=$value"
  log "env_vars: set $name"
  i=$((i + 1))
done

# --- Data folder -----------------------------------------------------------------
mkdir -p "$KNOT_DATA/repos" "$KNOT_DATA/lfs" "$KNOT_DATA/secrets" "$KNOT_DATA/ssh"
# Only walk the whole tree when something in it isn't the knot's yet (a first
# start, or files restored or copied in by hand).
if [ -n "$(find "$KNOT_DATA" ! -user knot -print -quit)" ]; then
  chown -R knot:knot "$KNOT_DATA"
fi
chmod 0700 "$KNOT_DATA/secrets"

# --- Master key ----------------------------------------------------------------------
# The master key seals the knot's signing keys (secrets/sealed-keys). It is
# made once and kept in the data folder, root's alone, unless you supply your
# own with the master_key option.
master_key="$(opt master_key)"
if [ -n "$master_key" ]; then
  bytes="$(printf '%s' "$master_key" | base64 -d 2>/dev/null | wc -c)" || bytes=0
  [ "$bytes" -ge 32 ] || die "'master_key' must be base64 of at least 32 bytes, e.g. the output of: openssl rand -base64 32"
  if [ -s "$MASTER_KEY_FILE" ] && [ "$(cat "$MASTER_KEY_FILE")" != "$master_key" ]; then
    die "'master_key' differs from the master key that sealed this knot's keys, which is saved in the app's data folder. Clear the master_key option to keep using the saved key. A different key can't unseal them."
  fi
  log "Master key: from the master_key option"
elif [ -s "$MASTER_KEY_FILE" ]; then
  master_key="$(cat "$MASTER_KEY_FILE")"
  log "Master key: saved in the app's data folder"
elif [ -e "$KNOT_SEALED_KEY_FILE" ]; then
  die "This knot's keys are sealed, but its master key is missing. Set the 'master_key' option to the key you backed up."
else
  master_key="$(head -c 32 /dev/urandom | base64)"
  (umask 077 && printf '%s' "$master_key" > "$MASTER_KEY_FILE")
  log "Master key: generated and saved in the app's data folder. Home Assistant backups of this app include it; keep them encrypted."
fi
export KNOT_MASTER_KEY="$master_key"
export KNOT_MASTER_KEY_ENV=KNOT_MASTER_KEY
unset master_key

# The admin commands (member add, invites, bans; see commands.sh) post to the
# knot's own public address with this secret. It is made fresh at every start
# and only ever kept in memory.
KNOT_HA_ADMIN_SECRET="$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
export KNOT_HA_ADMIN_SECRET
export KNOT_LEGACY_ADMIN_SECRET_ENV=KNOT_HA_ADMIN_SECRET

log "Knot: did:web:$KNOT_HOSTNAME, owner $owner, admission $KNOT_ADMISSION, new repositories use $KNOT_GIT_OBJECT_FORMAT"

# --- Optional Cloudflare Tunnel -------------------------------------------------------
mkdir -p "$RUN_DIR"
chmod 0700 "$RUN_DIR"
rm -f "$RUN_DIR"/cloudflared.token

tunnel_token="$(opt cloudflare_tunnel_token)"
if [ -n "$tunnel_token" ]; then
  (umask 077 && printf '%s' "$tunnel_token" > "$RUN_DIR/cloudflared.token")
  forever cloudflared /usr/local/bin/cloudflared tunnel --no-autoupdate run --token-file "$RUN_DIR/cloudflared.token"
  log "Cloudflare Tunnel: enabled (route https://$KNOT_HOSTNAME to http://localhost:5555)"
else
  log "Cloudflare Tunnel: disabled. The knot must still be reachable at https://$KNOT_HOSTNAME for tangled.org and relays."
fi
unset tunnel_token

# --- Commands sent with the hassio.app_stdin action ----------------------------------
# A command run in the background gets /dev/null for stdin, so the reader gets
# the app's stdin on another descriptor. The knot itself reads none.
exec 3<&0
/ha/commands.sh <&3 3<&- &
exec 3<&-

log "Starting the knot: HTTP on 5555, SSH on 2222"
cd "$KNOT_DATA"
exec setpriv --reuid=knot --regid=knot --init-groups --no-new-privs \
  /usr/bin/knot-server </dev/null
