#!/usr/bin/env bash
# Manage a Strata (local LLM server) container with rootless podman on Bazzite.
# Usage: ./strata.sh help
set -euo pipefail

# --- Settings (override with environment variables) -------------------------
# Note: Homebrew's podman fails on this machine; use the system one.
PODMAN="${PODMAN:-/usr/bin/podman}"
# Same reason: podman finds pasta (the rootless port forwarder) via PATH, and
# Homebrew's copy comes first in a normal shell. Put the system binaries first.
export PATH="/usr/bin:$PATH"
NAME="${STRATA_NAME:-strata}"
FAMILY="${STRATA_FAMILY:-qwen}"
MODEL="${STRATA_MODEL:-IQ3_XXS}"
CONTEXT="${STRATA_CONTEXT:-256k}"       # 32k, 64k, 128k, 256k or a token count
PORT="${STRATA_PORT:-8080}"
BIND="${STRATA_BIND:-0.0.0.0}"         # 0.0.0.0 = reachable on the LAN; 127.0.0.1 = this machine only
VISION="${STRATA_VISION:-}"            # set to "off" to skip the picture reader
EXTRA_ENV="${STRATA_EXTRA_ENV:-}"      # extra "-e NAME=value" flags, space separated
# Data: a named podman volume by default. Set STRATA_DATA to a folder
# (e.g. /var/home/eengelking/strata-data) to keep models there instead.
DATA="${STRATA_DATA:-strata-data}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEY_FILE="${STRATA_KEY_FILE:-$HERE/.strata-api-key}"
# Image: STRATA_IMAGE, else the version 'update' last installed, else the default.
REPO="ghcr.io/niko1221/strata"
VARIANT="${STRATA_VARIANT:-cuda13}"    # cuda13 needs NVIDIA driver 580 or newer
IMAGE_FILE="$HERE/.strata-image"
IMAGE="${STRATA_IMAGE:-$(cat "$IMAGE_FILE" 2>/dev/null || echo "$REPO:0.2.23-$VARIANT")}"

die() { echo "error: $*" >&2; exit 1; }

command -v "$PODMAN" >/dev/null || die "podman not found at $PODMAN"

exists()  { "$PODMAN" container exists "$NAME"; }
running() { [[ "$("$PODMAN" inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" == "true" ]]; }

ensure_key() {
  if [[ ! -s "$KEY_FILE" ]]; then
    umask 077
    openssl rand -hex 24 > "$KEY_FILE"
    echo "Generated API key in $KEY_FILE"
  fi
}

data_mount() {
  if [[ "$DATA" == /* ]]; then
    mkdir -p "$DATA"
    echo "$DATA:/data:Z"
  else
    echo "$DATA:/data"
  fi
}

cmd_up() {
  exists && die "container '$NAME' already exists. Use: start, restart, or delete first."
  ensure_key
  local env_args=(-e "FAMILY=$FAMILY" -e "MODEL=$MODEL" -e "CONTEXT=$CONTEXT" -e "API_KEY=$(cat "$KEY_FILE")")
  [[ -n "$VISION" ]] && env_args+=(-e "VISION=$VISION")
  # shellcheck disable=SC2206
  [[ -n "$EXTRA_ENV" ]] && env_args+=($EXTRA_ENV)
  echo "Creating '$NAME' ($FAMILY / $MODEL, context $CONTEXT) from $IMAGE"
  "$PODMAN" run -d --name "$NAME" --label "strata.extra-env=$EXTRA_ENV" \
    --device nvidia.com/gpu=all --security-opt label=disable \
    --restart unless-stopped \
    -p "$BIND:$PORT:8080" \
    --ulimit memlock=-1:-1 --shm-size 2g --stop-timeout 120 \
    -v "$(data_mount)" \
    "${env_args[@]}" "$IMAGE"
  echo "Started. The first run downloads the model (tens of GB). Watch: $0 logs"
  if [[ "$BIND" != 127.0.0.1 ]]; then
    echo "Listening on $BIND:$PORT. Open the firewall with: $0 expose   Client setup: $0 env"
  fi
}

lan_ip() {
  # First non-loopback IPv4 address on the default route.
  ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}'
}

cmd_expose() {
  # Allow the port through firewalld (Bazzite default). Runtime + permanent.
  command -v firewall-cmd >/dev/null || die "firewall-cmd not found; open TCP $PORT manually"
  sudo firewall-cmd --add-port="$PORT/tcp"
  sudo firewall-cmd --permanent --add-port="$PORT/tcp"
  echo "Opened TCP $PORT. Reach it at http://$(lan_ip):$PORT"
}

cmd_unexpose() {
  command -v firewall-cmd >/dev/null || die "firewall-cmd not found"
  sudo firewall-cmd --remove-port="$PORT/tcp" || true
  sudo firewall-cmd --permanent --remove-port="$PORT/tcp"
  echo "Closed TCP $PORT."
}

cmd_start()   { exists || die "no container '$NAME'. Run: $0 up"; "$PODMAN" start "$NAME"; }
cmd_stop()    { exists || die "no container '$NAME'"; "$PODMAN" stop -t 120 "$NAME"; }
cmd_restart() { exists || die "no container '$NAME'"; "$PODMAN" restart -t 120 "$NAME"; }

cmd_status() {
  if exists; then
    "$PODMAN" ps -a --filter "name=^${NAME}$" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}\t{{.Image}}'
    running && echo && "$PODMAN" exec "$NAME" strata launch --status 2>&1 || true
  else
    echo "No container '$NAME'."
  fi
}

cmd_logs() { exists || die "no container '$NAME'"; "$PODMAN" logs -f --tail "${1:-100}" "$NAME"; }

cmd_key() {
  [[ -s "$KEY_FILE" ]] || die "no key yet. Run: $0 up"
  cat "$KEY_FILE"
}

cmd_env() {
  [[ -s "$KEY_FILE" ]] || die "no key yet. Run: $0 up"
  local host="127.0.0.1"
  [[ "$BIND" != 127.0.0.1 ]] && host="$(lan_ip)"
  cat <<EOF
# Paste on the client machine (the key is a secret; this network is trusted only for testing):
export ANTHROPIC_BASE_URL=http://$host:$PORT
export ANTHROPIC_AUTH_TOKEN=$(cat "$KEY_FILE")
# Use the IPv4 address, not "localhost": localhost tries ::1 first and Strata
# listens on IPv4 only, so it gets a connection reset.
# Strata also resets connections for about a minute after start while it loads the model.
# Run \`$0 connect\` for Strata's own instructions for your tool.
EOF
}

cmd_connect() { running || die "container is not running"; "$PODMAN" exec -it "$NAME" strata connect "$@"; }

cmd_plan() {
  # Shows what a model choice would download; changes nothing.
  local m="${1:-$MODEL}"
  "$PODMAN" run --rm --device nvidia.com/gpu=all --security-opt label=disable \
    "$IMAGE" strata launch --plan --family "$FAMILY" --model "$m"
}

cmd_shell() { running || die "container is not running"; "$PODMAN" exec -it "$NAME" "${@:-bash}"; }

cmd_pull() { "$PODMAN" pull "$IMAGE"; }

latest_version() {
  # Highest X.Y.Z published for our variant (the registry allows anonymous reads).
  command -v curl >/dev/null && command -v jq >/dev/null || die "update needs curl and jq"
  local token page url="/v2/${REPO#*/}/tags/list?n=100" tags="" hdr
  token="$(curl -fsS "https://ghcr.io/token?scope=repository:${REPO#*/}:pull" | jq -r .token)"
  hdr="$(mktemp)"
  while [[ -n "$url" ]]; do   # the tag list is paginated
    page="$(curl -fsS -D "$hdr" -H "Authorization: Bearer $token" "https://ghcr.io$url")" || { rm -f "$hdr"; return 1; }
    tags+="$(jq -r '.tags[]' <<<"$page")"$'\n'
    url="$(sed -n 's/^[Ll]ink: <\([^>]*\)>.*/\1/p' "$hdr")"
  done
  rm -f "$hdr"
  grep -xE "[0-9]+\.[0-9]+\.[0-9]+-$VARIANT" <<<"$tags" | sort -V | tail -1 | sed "s/-$VARIANT\$//"
}

inspect() { "$PODMAN" inspect -f "$1" "$NAME"; }
container_env() { inspect '{{range .Config.Env}}{{println .}}{{end}}' | sed -n "s/^$1=//p" | head -1; }

adopt_settings() {
  # Recreate with what the existing container uses; STRATA_* overrides still win.
  [[ -n "${STRATA_FAMILY:-}" ]]  || FAMILY="$(container_env FAMILY)"
  [[ -n "${STRATA_MODEL:-}" ]]   || MODEL="$(container_env MODEL)"
  [[ -n "${STRATA_CONTEXT:-}" ]] || CONTEXT="$(container_env CONTEXT)"
  [[ -n "${STRATA_VISION:-}" ]]  || VISION="$(container_env VISION)"
  [[ -n "${STRATA_PORT:-}" ]] || PORT="$(inspect '{{(index (index .HostConfig.PortBindings "8080/tcp") 0).HostPort}}')"
  [[ -n "${STRATA_BIND:-}" ]] || BIND="$(inspect '{{(index (index .HostConfig.PortBindings "8080/tcp") 0).HostIP}}')"
  BIND="${BIND:-0.0.0.0}"
  [[ -n "${STRATA_DATA:-}" ]] || DATA="$(inspect '{{range .Mounts}}{{if eq .Destination "/data"}}{{if eq .Type "volume"}}{{.Name}}{{else}}{{.Source}}{{end}}{{end}}{{end}}')"
  [[ -n "${STRATA_EXTRA_ENV:-}" ]] || EXTRA_ENV="$(inspect '{{index .Config.Labels "strata.extra-env"}}')"
}

cmd_update() {
  # update [--check] [VERSION]
  local check="" want=""
  for a in "$@"; do
    case "$a" in
      --check) check=1 ;;
      -*) die "unknown option: $a" ;;
      *) want="$a" ;;
    esac
  done
  [[ -n "$want" ]] || want="$(latest_version)" || die "could not read tags from $REPO"
  [[ -n "$want" ]] || die "no $VARIANT release found in $REPO"
  local target="$REPO:$want-$VARIANT" current="$IMAGE"
  exists && current="$(inspect '{{.ImageName}}')"
  echo "Installed: $current"
  echo "Target:    $target"
  if [[ "$current" == "$target" ]]; then echo "Already up to date."; return 0; fi
  [[ -z "$check" ]] || { echo "Run '$0 update' to install it."; return 0; }

  "$PODMAN" pull "$target"   # pull first: a failed download leaves the server running
  IMAGE="$target"
  if exists; then
    adopt_settings
    "$PODMAN" rm -f -t 120 "$NAME"
    cmd_up
  else
    echo "No container yet. Create it with: $0 up"
  fi
  echo "$target" > "$IMAGE_FILE"
  echo "Updated. The model takes a minute to load: $0 status"
  echo "To roll back: $0 update ${current##*:}" | sed "s/-$VARIANT\$//"
}

cmd_delete() {
  exists || { echo "No container '$NAME'."; return 0; }
  echo "Removing container '$NAME' (model files in the data volume are kept)."
  "$PODMAN" rm -f -t 120 "$NAME"
}

cmd_purge() {
  echo "This removes container '$NAME' AND the data ($DATA): downloaded models, presets, tuning."
  [[ "$DATA" == /* ]] && echo "Folder: $DATA"
  read -r -p "Type 'purge' to confirm: " ans
  [[ "$ans" == "purge" ]] || die "aborted"
  exists && "$PODMAN" rm -f -t 120 "$NAME"
  if [[ "$DATA" == /* ]]; then
    [[ -d "$DATA" ]] && rm -rf -- "$DATA"
  else
    "$PODMAN" volume exists "$DATA" && "$PODMAN" volume rm "$DATA"
  fi
  rm -f -- "$KEY_FILE" "$IMAGE_FILE"
  echo "Purged."
}

cmd_help() {
  cat <<EOF
Strata container manager  (name=$NAME  image=$IMAGE)
Model: $FAMILY / $MODEL   Context: $CONTEXT   Listen: $BIND:$PORT   Data: $DATA

  up              create and start the container (downloads the model on first run)
  start | stop | restart
  status          container state and what Strata is serving
  logs [N]        follow logs (last N lines, default 100)
  plan [MODEL]    show what a model would download/need; changes nothing
  expose          open the port in firewalld so other machines can connect (sudo)
  unexpose        close it again
  key             print the API key
  env             print ANTHROPIC_* exports (with this machine's LAN IP) for a client
                  (use the IPv4 address, not "localhost"; it resets until the model has loaded)
  connect [ARGS]  run 'strata connect' in the container, e.g. connect opencode --check
  shell [CMD]     exec into the container (default: bash)
  pull            pull the image
  update [VER]    upgrade to the newest release (or VER, e.g. 0.2.9) and recreate
                  the container; settings, models and API key are kept
  update --check  only report whether a newer release exists
  delete          remove the container, KEEP models/data
  purge           remove the container AND all data (asks to confirm)

Override with env vars, e.g.:
  STRATA_MODEL=IQ2_XS $0 up
  STRATA_CONTEXT=128k $0 up
  STRATA_VISION=off STRATA_DATA=/var/home/eengelking/strata-data $0 up
EOF
}

case "${1:-help}" in
  up) cmd_up ;;
  start) cmd_start ;;
  stop) cmd_stop ;;
  restart) cmd_restart ;;
  status) cmd_status ;;
  logs) shift; cmd_logs "$@" ;;
  plan) shift; cmd_plan "$@" ;;
  expose) cmd_expose ;;
  unexpose) cmd_unexpose ;;
  key) cmd_key ;;
  env) cmd_env ;;
  connect) shift; cmd_connect "$@" ;;
  shell) shift; cmd_shell "$@" ;;
  pull) cmd_pull ;;
  update|--update) shift; cmd_update "$@" ;;
  delete|rm) cmd_delete ;;
  purge) cmd_purge ;;
  help|-h|--help) cmd_help ;;
  *) cmd_help; exit 1 ;;
esac
