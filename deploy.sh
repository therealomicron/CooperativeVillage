#!/usr/bin/env bash
set -euo pipefail

# VillageCoop Build & SSH Deployment Script
# Configured via .env (see .env.example).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ENV_FILE="${ENV_FILE:-$SCRIPT_DIR/.env}"
DRY_RUN=0
NO_BUILD=0
SKIP_PACKS=0

usage() {
  cat <<'EOF'
VillageCoop Deployment Tool

Usage:
  ./deploy.sh [options] <command> [target]

Commands:
  check                 Verify local tools, .env settings, and SSH connectivity
  build [target]        Export Godot 4.8 binaries (server | pi5 | client | all)
  server                Build (unless --no-build), sync, and restart headless server
  pi5                   Build (unless --no-build) and deploy Raspberry Pi 5 (arm64) client
  client                Build Linux x86_64 client (and sync if CLIENT_SSH_HOST is set)
  packs                 Sync Village Packs to configured SSH targets
  all                   Deploy server, pi5, and optional client targets

Options:
  --env <path>          Path to .env file (default: ./.env)
  --no-build            Skip Godot export step and deploy existing build/ artifacts
  --skip-packs          Skip syncing packs/ directory during deployment
  --dry-run             Print commands and run rsync with --dry-run without modifying targets
  -h, --help            Show this help message
EOF
}

log() {
  printf '[deploy] %s\n' "$*"
}

warn() {
  printf '[deploy][WARN] %s\n' "$*" >&2
}

die() {
  printf '[deploy][ERROR] %s\n' "$*" >&2
  exit 1
}

load_env() {
  if [[ ! -f "$ENV_FILE" ]]; then
    die "Missing $ENV_FILE. Copy .env.example to .env and configure your targets."
  fi
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a

  GODOT_BIN="${GODOT_BIN:-/home/omicron/Desktop/Godot_v4.8-stable_linux.x86_64}"
  BUILD_DIR="${BUILD_DIR:-$SCRIPT_DIR/build}"
  PACKS_DIR="${PACKS_DIR:-$SCRIPT_DIR/packs}"
  ACTIVE_PACK="${ACTIVE_PACK:-starter_village}"

  SERVER_PROJECT_DIR="${SERVER_PROJECT_DIR:-$SCRIPT_DIR/village-server}"
  SERVER_EXPORT_PRESET="${SERVER_EXPORT_PRESET:-Linux_x86_64_Server}"
  SERVER_BINARY_NAME="${SERVER_BINARY_NAME:-village-server.x86_64}"
  SERVER_SSH_PORT="${SERVER_SSH_PORT:-22}"
  SERVER_SYSTEMCTL_MODE="${SERVER_SYSTEMCTL_MODE:-system}"

  CLIENT_PROJECT_DIR="${CLIENT_PROJECT_DIR:-$SCRIPT_DIR/village-client}"
  PI5_EXPORT_PRESET="${PI5_EXPORT_PRESET:-Linux_arm64_Pi5}"
  PI5_BINARY_NAME="${PI5_BINARY_NAME:-village-client.arm64}"
  PI5_SSH_PORT="${PI5_SSH_PORT:-22}"

  CLIENT_EXPORT_PRESET="${CLIENT_EXPORT_PRESET:-Linux_x86_64_Client}"
  CLIENT_BINARY_NAME="${CLIENT_BINARY_NAME:-village-client.x86_64}"
  CLIENT_SSH_PORT="${CLIENT_SSH_PORT:-22}"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

require_var() {
  local name="$1"
  local val="${!name:-}"
  [[ -n "$val" ]] || die "Required .env variable '$name' is empty or unset."
}

build_ssh_opts() {
  local port="$1"
  local key="${2:-}"
  local -n out_arr="$3"

  out_arr=(-p "$port" -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
  if [[ -n "$key" ]]; then
    out_arr+=(-i "$key")
  fi
}

run_ssh() {
  local user="$1"
  local host="$2"
  local port="$3"
  local key="$4"
  local remote_cmd="$5"

  local ssh_opts=()
  build_ssh_opts "$port" "$key" ssh_opts

  if (( DRY_RUN )); then
    log "[dry-run] ssh ${ssh_opts[*]} ${user}@${host} \"$remote_cmd\""
    return 0
  fi
  ssh "${ssh_opts[@]}" "${user}@${host}" "$remote_cmd"
}

run_rsync() {
  local src="$1"
  local user="$2"
  local host="$3"
  local port="$4"
  local key="$5"
  local dest_dir="$6"

  local ssh_cmd="ssh -p ${port} -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new"
  if [[ -n "$key" ]]; then
    ssh_cmd+=" -i $(printf '%q' "$key")"
  fi

  local rsync_flags=(-avz --delete --human-readable)
  if (( DRY_RUN )); then
    rsync_flags+=(--dry-run)
  fi

  run_ssh "$user" "$host" "$port" "$key" "mkdir -p $(printf '%q' "$dest_dir")"
  rsync "${rsync_flags[@]}" -e "$ssh_cmd" "$src" "${user}@${host}:${dest_dir}/"
}

export_godot() {
  local project_dir="$1"
  local preset="$2"
  local out_dir="$3"
  local binary_name="$4"

  [[ -x "$GODOT_BIN" ]] || die "Godot binary not found or not executable: $GODOT_BIN"
  [[ -f "$project_dir/project.godot" ]] || die "Missing $project_dir/project.godot (project not initialized yet)."
  [[ -f "$project_dir/export_presets.cfg" ]] || die "Missing $project_dir/export_presets.cfg (configure preset '$preset' first)."

  local out_path="$out_dir/$binary_name"
  log "Exporting preset '$preset' from $project_dir -> $out_path"

  if (( DRY_RUN )); then
    log "[dry-run] mkdir -p $out_dir"
    log "[dry-run] $GODOT_BIN --headless --path $project_dir --export-release $preset $out_path"
    return 0
  fi

  mkdir -p "$out_dir"
  "$GODOT_BIN" --headless --path "$project_dir" --export-release "$preset" "$out_path"
  chmod +x "$out_path"
}

build_target() {
  local target="$1"
  case "$target" in
    server)
      export_godot "$SERVER_PROJECT_DIR" "$SERVER_EXPORT_PRESET" "$BUILD_DIR/server" "$SERVER_BINARY_NAME"
      ;;
    pi5)
      export_godot "$CLIENT_PROJECT_DIR" "$PI5_EXPORT_PRESET" "$BUILD_DIR/pi5" "$PI5_BINARY_NAME"
      ;;
    client)
      export_godot "$CLIENT_PROJECT_DIR" "$CLIENT_EXPORT_PRESET" "$BUILD_DIR/client" "$CLIENT_BINARY_NAME"
      ;;
    all)
      build_target server
      build_target pi5
      build_target client
      ;;
    *)
      die "Unknown build target: $target (expected: server | pi5 | client | all)"
      ;;
  esac
}

sync_packs_to_target() {
  local user="$1"
  local host="$2"
  local port="$3"
  local key="$4"
  local remote_root="$5"

  if (( SKIP_PACKS )); then
    log "Skipping packs sync (--skip-packs)."
    return 0
  fi

  if [[ ! -d "$PACKS_DIR" ]]; then
    warn "Packs directory not found ($PACKS_DIR); skipping packs sync."
    return 0
  fi

  log "Syncing packs ($PACKS_DIR) -> ${user}@${host}:${remote_root}/packs"
  run_rsync "$PACKS_DIR/" "$user" "$host" "$port" "$key" "${remote_root}/packs"
}

deploy_server() {
  require_var SERVER_SSH_HOST
  require_var SERVER_SSH_USER
  require_var SERVER_REMOTE_DIR

  if (( ! NO_BUILD )); then
    build_target server
  fi

  local stage_dir="$BUILD_DIR/server"
  [[ -d "$stage_dir" ]] || (( DRY_RUN )) || die "Server build directory missing: $stage_dir"

  log "Deploying server -> ${SERVER_SSH_USER}@${SERVER_SSH_HOST}:${SERVER_REMOTE_DIR}"
  run_rsync "$stage_dir/" "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" "$SERVER_REMOTE_DIR"
  run_ssh "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" \
    "chmod +x $(printf '%q' "$SERVER_REMOTE_DIR/$SERVER_BINARY_NAME")"

  sync_packs_to_target "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" "$SERVER_REMOTE_DIR"

  if [[ -n "${SERVER_SERVICE_NAME:-}" && "$SERVER_SYSTEMCTL_MODE" != "none" ]]; then
    case "$SERVER_SYSTEMCTL_MODE" in
      system)
        log "Restarting systemd service '$SERVER_SERVICE_NAME' (system)..."
        run_ssh "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" \
          "sudo systemctl restart $(printf '%q' "$SERVER_SERVICE_NAME") && sudo systemctl is-active --quiet $(printf '%q' "$SERVER_SERVICE_NAME")"
        ;;
      user)
        log "Restarting systemd service '$SERVER_SERVICE_NAME' (user)..."
        run_ssh "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" \
          "systemctl --user restart $(printf '%q' "$SERVER_SERVICE_NAME") && systemctl --user is-active --quiet $(printf '%q' "$SERVER_SERVICE_NAME")"
        ;;
      *)
        die "Invalid SERVER_SYSTEMCTL_MODE: $SERVER_SYSTEMCTL_MODE (expected: system | user | none)"
        ;;
    esac
  fi

  log "Server deployment complete."
}

deploy_pi5() {
  require_var PI5_SSH_HOST
  require_var PI5_SSH_USER
  require_var PI5_REMOTE_DIR

  if (( ! NO_BUILD )); then
    build_target pi5
  fi

  local stage_dir="$BUILD_DIR/pi5"
  [[ -d "$stage_dir" ]] || (( DRY_RUN )) || die "Pi 5 build directory missing: $stage_dir"

  log "Deploying Raspberry Pi 5 (arm64) client -> ${PI5_SSH_USER}@${PI5_SSH_HOST}:${PI5_REMOTE_DIR}"
  run_rsync "$stage_dir/" "$PI5_SSH_USER" "$PI5_SSH_HOST" "$PI5_SSH_PORT" "${PI5_SSH_KEY:-}" "$PI5_REMOTE_DIR"
  run_ssh "$PI5_SSH_USER" "$PI5_SSH_HOST" "$PI5_SSH_PORT" "${PI5_SSH_KEY:-}" \
    "chmod +x $(printf '%q' "$PI5_REMOTE_DIR/$PI5_BINARY_NAME")"

  sync_packs_to_target "$PI5_SSH_USER" "$PI5_SSH_HOST" "$PI5_SSH_PORT" "${PI5_SSH_KEY:-}" "$PI5_REMOTE_DIR"
  log "Raspberry Pi 5 deployment complete."
}

deploy_client() {
  if (( ! NO_BUILD )); then
    build_target client
  fi

  if [[ -z "${CLIENT_SSH_HOST:-}" ]]; then
    log "CLIENT_SSH_HOST is unset; local x86_64 client build available in $BUILD_DIR/client."
    return 0
  fi

  require_var CLIENT_SSH_USER
  require_var CLIENT_REMOTE_DIR

  local stage_dir="$BUILD_DIR/client"
  [[ -d "$stage_dir" ]] || (( DRY_RUN )) || die "Client build directory missing: $stage_dir"

  log "Deploying Linux x86_64 client -> ${CLIENT_SSH_USER}@${CLIENT_SSH_HOST}:${CLIENT_REMOTE_DIR}"
  run_rsync "$stage_dir/" "$CLIENT_SSH_USER" "$CLIENT_SSH_HOST" "$CLIENT_SSH_PORT" "${CLIENT_SSH_KEY:-}" "$CLIENT_REMOTE_DIR"
  run_ssh "$CLIENT_SSH_USER" "$CLIENT_SSH_HOST" "$CLIENT_SSH_PORT" "${CLIENT_SSH_KEY:-}" \
    "chmod +x $(printf '%q' "$CLIENT_REMOTE_DIR/$CLIENT_BINARY_NAME")"

  sync_packs_to_target "$CLIENT_SSH_USER" "$CLIENT_SSH_HOST" "$CLIENT_SSH_PORT" "${CLIENT_SSH_KEY:-}" "$CLIENT_REMOTE_DIR"
  log "Linux x86_64 client deployment complete."
}

deploy_packs() {
  local deployed=0
  if [[ -n "${SERVER_SSH_HOST:-}" ]]; then
    require_var SERVER_SSH_USER
    require_var SERVER_REMOTE_DIR
    sync_packs_to_target "$SERVER_SSH_USER" "$SERVER_SSH_HOST" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}" "$SERVER_REMOTE_DIR"
    deployed=1
  fi
  if [[ -n "${PI5_SSH_HOST:-}" ]]; then
    require_var PI5_SSH_USER
    require_var PI5_REMOTE_DIR
    sync_packs_to_target "$PI5_SSH_USER" "$PI5_SSH_HOST" "$PI5_SSH_PORT" "${PI5_SSH_KEY:-}" "$PI5_REMOTE_DIR"
    deployed=1
  fi
  if [[ -n "${CLIENT_SSH_HOST:-}" ]]; then
    require_var CLIENT_SSH_USER
    require_var CLIENT_REMOTE_DIR
    sync_packs_to_target "$CLIENT_SSH_USER" "$CLIENT_SSH_HOST" "$CLIENT_SSH_PORT" "${CLIENT_SSH_KEY:-}" "$CLIENT_REMOTE_DIR"
    deployed=1
  fi
  if (( ! deployed )); then
    warn "No SSH hosts configured in $ENV_FILE."
  fi
}

check_target_ssh() {
  local label="$1"
  local user="$2"
  local host="$3"
  local port="$4"
  local key="$5"

  if [[ -z "$host" ]]; then
    log "[$label] Not configured (host empty)."
    return 0
  fi

  log "[$label] Testing SSH -> ${user}@${host}:${port}"
  if run_ssh "$user" "$host" "$port" "$key" "uname -a"; then
    log "[$label] SSH OK."
  else
    die "[$label] SSH connection failed."
  fi
}

cmd_check() {
  require_cmd ssh
  require_cmd rsync

  if [[ -x "$GODOT_BIN" ]]; then
    log "Godot binary OK: $GODOT_BIN ($("$GODOT_BIN" --version 2>/dev/null || echo 'version unknown'))"
  else
    warn "Godot binary not found/executable at: $GODOT_BIN"
  fi

  check_target_ssh "server" "${SERVER_SSH_USER:-}" "${SERVER_SSH_HOST:-}" "$SERVER_SSH_PORT" "${SERVER_SSH_KEY:-}"
  check_target_ssh "pi5" "${PI5_SSH_USER:-}" "${PI5_SSH_HOST:-}" "$PI5_SSH_PORT" "${PI5_SSH_KEY:-}"
  check_target_ssh "client" "${CLIENT_SSH_USER:-}" "${CLIENT_SSH_HOST:-}" "$CLIENT_SSH_PORT" "${CLIENT_SSH_KEY:-}"
  log "Environment check complete."
}

main() {
  local positional=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --env)
        [[ $# -ge 2 ]] || die "--env requires a file path"
        ENV_FILE="$2"
        shift 2
        ;;
      --no-build)
        NO_BUILD=1
        shift
        ;;
      --skip-packs)
        SKIP_PACKS=1
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        die "Unknown option: $1"
        ;;
      *)
        positional+=("$1")
        shift
        ;;
    esac
  done

  if [[ ${#positional[@]} -eq 0 ]]; then
    usage
    exit 1
  fi

  local command="${positional[0]}"
  local arg="${positional[1]:-all}"

  load_env
  require_cmd ssh
  require_cmd rsync

  case "$command" in
    check)
      cmd_check
      ;;
    build)
      build_target "$arg"
      ;;
    server)
      deploy_server
      ;;
    pi5)
      deploy_pi5
      ;;
    client)
      deploy_client
      ;;
    packs)
      deploy_packs
      ;;
    all)
      deploy_server
      deploy_pi5
      deploy_client
      ;;
    *)
      die "Unknown command: $command (run ./deploy.sh --help)"
      ;;
  esac
}

main "$@"
