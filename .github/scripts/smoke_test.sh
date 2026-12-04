#!/bin/sh
# Starts the image the way the Supervisor does (the app's data folder at /data,
# with options.json in it) and checks what the packaging relies on: that the
# knot answers with the configured identity, runs as the `knot` user, keeps
# its keys and identity across a restart, refuses a master key that doesn't
# match the one that sealed them, and that bad options stop it with a clear
# message instead of a half-configured knot.
#
# Usage: smoke_test.sh IMAGE
set -eu

image="$1"
name=ha-tangled-smoke
host=knot.example.test
owner=did:plc:abcdefghijklmnopqrstuvwx
admin=did:plc:bcdefghijklmnopqrstuvwxy
http_port="${SMOKE_HTTP_PORT:-15555}"
ssh_port="${SMOKE_SSH_PORT:-12222}"
base="http://127.0.0.1:$http_port"

cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm -f "$name" >/dev/null 2>&1 || true
}
fail() {
  echo "FAIL: $*" >&2
  docker logs "$name" 2>&1 | tail -n 80 >&2 || true
  cleanup
  exit 1
}
# options JSON-OVERRIDES -> write options.json into the data volume: the
# defaults from config.yaml, the required options, then the overrides. The
# test knot's hostname doesn't exist, so it doesn't ask the real atproto relays
# to crawl it or pull from Tangled's foster knot.
options() {
  jq -n --argjson o "$1" --arg host "$host" --arg owner "$owner" --arg admin "$admin" '{
    hostname: $host, owner: $owner, admins: [$admin],
    contact_email: "ops@example.test", admission: "closed",
    git_object_format: "sha1", log_level: "info", cloudflare_tunnel_token: "",
    env_vars: [
      {name: "KNOT_DEFAULT_BRANCH", value: "trunk"},
      {name: "KNOT_CRAWLERS", value: ""},
      {name: "KNOT_SOCIAL_FOSTER_URL", value: ""}
    ]
  } + $o' | docker run --rm -i -v "$name:/data" --entrypoint sh "$image" -c 'cat > /data/options.json'
}
start() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --init --name "$name" -v "$name:/data" \
    -p "127.0.0.1:$http_port:5555" -p "127.0.0.1:$ssh_port:2222" "$image" >/dev/null
}
wait_healthy() {
  i=0
  until curl -sf --max-time 5 -o /dev/null "$base/xrpc/_health"; do
    i=$((i + 1))
    [ "$i" -ge 90 ] && fail "the knot did not answer /xrpc/_health"
    docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null | grep -q true || fail "the container stopped"
    sleep 2
  done
  echo "ok: /xrpc/_health answers after ~$((i * 2))s"
}
# refuses JSON-OVERRIDES PATTERN DESCRIPTION -> the app stops with a log line
# matching PATTERN.
refuses() {
  options "$1"
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --name "$name" -v "$name:/data" "$image" >/dev/null
  i=0
  while [ "$(docker inspect -f '{{.State.Running}}' "$name")" = true ]; do
    i=$((i + 1))
    [ "$i" -ge 30 ] && fail "$3: the app started"
    sleep 1
  done
  docker logs "$name" 2>&1 | grep -q "$2" || fail "$3: the log doesn't say '$2'"
  echo "ok: $3"
}

cleanup

# --- Bad options stop the app with a reason ---------------------------------------
refuses '{"hostname": ""}' "Set the 'hostname' option" "no hostname is refused"
refuses '{"hostname": "knot.example.test:8443"}' "plain DNS name" "a hostname with a port is refused"
refuses '{"owner": "alice.bsky.social"}' "looks like a handle" "a handle as owner is refused"
refuses '{"admins": ["did:plc:NOT-VALID"]}' "admins: 'did:plc:NOT-VALID' is not a valid" "an invalid admin DID is refused"
refuses '{"contact_email": ""}' "Set the 'contact_email' option" "no contact email is refused"
refuses '{"master_key": "c2hvcnQ="}' "at least 32 bytes" "a short master key is refused"
refuses '{"env_vars": [{"name": "KNOT_MASTER_KEY", "value": "x"}]}' "is set by the app" "overriding the master key through env_vars is refused"
# None of those may have left a key behind.
docker run --rm -v "$name:/data" --entrypoint sh "$image" -c 'test ! -e /data/master.key && test ! -e /data/knot/secrets/sealed-keys' \
  || fail "a refused start left keys in the data folder"

# --- First start ---------------------------------------------------------------------
options '{}'
start
wait_healthy

did="$(curl -sf --max-time 5 "$base/.well-known/did.json" | jq -r '.id')"
[ "$did" = "did:web:$host" ] || fail "the DID document is for '$did', expected did:web:$host"
echo "ok: the knot is did:web:$host"

describe="$(curl -sf --max-time 5 "$base/xrpc/org.tangled.knot.describeKnot")" || fail "describeKnot fails"
printf '%s' "$describe" | jq -e --arg did "did:web:$host" '.did == $did and .contact.email == "ops@example.test"' >/dev/null \
  || fail "describeKnot doesn't describe this knot with its contact email: $describe"
printf '%s' "$describe" | jq -e '.capabilities | index("knot-acl")' >/dev/null || fail "describeKnot lists no knot-acl: $describe"
echo "ok: describeKnot names the knot and publishes the contact email"

keys="$(ssh-keyscan -T 10 -p "$ssh_port" 127.0.0.1 2>/dev/null || true)"
[ -n "$keys" ] || fail "no SSH host key from port 2222"
echo "ok: SSH answers on 2222 ($(printf '%s\n' "$keys" | awk '!/^#/ { print $2 }' | tr '\n' ' '))"

# shellcheck disable=SC2016 # expanded by the container's shell
uid="$(docker exec "$name" sh -c 'for p in /proc/[0-9]*; do
  [ "$(tr "\0" " " < "$p/cmdline" 2>/dev/null)" = "/usr/bin/knot-server " ] && stat -c %u "$p"
done' | head -n 1)"
[ "$uid" = 1000 ] || fail "knot-server runs as uid '${uid:-nobody}', expected 1000 (knot)"
echo "ok: knot-server runs as the knot user"

perms="$(docker exec "$name" stat -c '%n %a %U' /data/options.json /data/master.key /data/knot /data/knot/secrets /data/knot/secrets/sealed-keys /data/knot/ssh/host_key)"
expected="/data/options.json 600 root
/data/master.key 600 root
/data/knot 755 knot
/data/knot/secrets 700 knot
/data/knot/secrets/sealed-keys 600 knot
/data/knot/ssh/host_key 600 knot"
[ "$perms" = "$expected" ] || fail "unexpected owners or modes:
$perms
expected:
$expected"
echo "ok: options and master key are root's alone; the knot's state is the knot's"

echo '"help"' | docker exec -i "$name" /ha/commands.sh | grep -q 'member add <did>' || fail "the help command shows no usage"
echo "member add alice.bsky.social" | docker exec -i "$name" /ha/commands.sh | grep -q "isn't a DID" || fail "a handle is passed to the admin command line"
echo '"rm -rf /"' | docker exec -i "$name" /ha/commands.sh | grep -q 'Unknown command: rm' || fail "an unknown command isn't refused"
echo "ok: stdin commands: help, DID check, unknown commands refused"

# --- Restart: same identity, same keys -------------------------------------------------
sealed_before="$(docker exec "$name" sha256sum /data/knot/secrets/sealed-keys /data/knot/ssh/host_key /data/master.key)"
docker restart "$name" >/dev/null
wait_healthy
sealed_after="$(docker exec "$name" sha256sum /data/knot/secrets/sealed-keys /data/knot/ssh/host_key /data/master.key)"
[ "$sealed_before" = "$sealed_after" ] || fail "a restart changed the keys"
docker logs "$name" 2>&1 | grep -q "Master key: saved in the app's data folder" || fail "the restart didn't reuse the saved master key"
echo "ok: a restart keeps the master key, the sealed keys and the SSH host key"

# --- A different master key is refused ------------------------------------------------
other="$(head -c 32 /dev/urandom | base64)"
refuses "{\"master_key\": \"$other\"}" "differs from the master key that sealed" "a master key that doesn't match is refused"

# The saved key given as the option is accepted.
saved="$(docker run --rm -v "$name:/data" --entrypoint cat "$image" /data/master.key)"
options "{\"master_key\": \"$saved\"}"
start
wait_healthy
docker logs "$name" 2>&1 | grep -q "Master key: from the master_key option" || fail "the master_key option wasn't used"
echo "ok: the saved master key is accepted as the master_key option"

cleanup
echo "All checks passed."
