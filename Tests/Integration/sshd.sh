#!/bin/bash
# Throwaway user-space sshd for integration tests. No root, no Docker, never touches ~/.ssh.
# Usage: sshd.sh start|stop|status|env
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
KEYS="$DIR/.keys"
PORT="${TMACS_TEST_SSH_PORT:-2222}"
PIDFILE="$KEYS/sshd.pid"

setup() {
  mkdir -p "$KEYS" "$KEYS/tmux"; chmod 700 "$KEYS" "$KEYS/tmux"
  [ -f "$KEYS/host_ed25519" ]   || ssh-keygen -q -t ed25519 -N "" -f "$KEYS/host_ed25519" -C tmacs-test-host
  [ -f "$KEYS/client_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -f "$KEYS/client_ed25519" -C tmacs-test-client
  cp "$KEYS/client_ed25519.pub" "$KEYS/authorized_keys"; chmod 600 "$KEYS/authorized_keys"
  cat > "$KEYS/sshd_config" <<CFG
Port $PORT
ListenAddress 127.0.0.1
HostKey $KEYS/host_ed25519
PidFile $PIDFILE
AuthorizedKeysFile $KEYS/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
UsePAM no
StrictModes no
AllowUsers $(id -un)
SetEnv PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin TMUX_TMPDIR=$KEYS/tmux
CFG
  # Client config that points at the test server and ignores the user's own config.
  cat > "$KEYS/ssh_config" <<CFG
Host tmacs-test
  HostName 127.0.0.1
  Port $PORT
  User $(id -un)
  IdentityFile $KEYS/client_ed25519
  IdentitiesOnly yes
  UserKnownHostsFile $KEYS/known_hosts
  StrictHostKeyChecking accept-new
CFG
}

running() { [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; }

case "${1:-}" in
  start)
    command -v tmux >/dev/null || { echo "tmux not found (brew install tmux)" >&2; exit 1; }
    setup
    running || /usr/sbin/sshd -f "$KEYS/sshd_config"
    for _ in $(seq 1 20); do running && break; sleep 0.25; done
    ssh -F "$KEYS/ssh_config" -o BatchMode=yes tmacs-test true
    # Tests use an isolated tmux server (TMUX_TMPDIR); start from a clean slate.
    ssh -F "$KEYS/ssh_config" -o BatchMode=yes tmacs-test 'tmux kill-server 2>/dev/null; true'
    echo "sshd up on 127.0.0.1:$PORT (ssh -F $KEYS/ssh_config tmacs-test)" ;;
  stop)
    running && ssh -F "$KEYS/ssh_config" -o BatchMode=yes tmacs-test 'tmux kill-server 2>/dev/null; true' || true
    running && kill "$(cat "$PIDFILE")" && echo stopped || echo "not running" ;;
  status)
    running && echo running || { echo stopped; exit 1; } ;;
  env)
    echo "TMACS_TEST_SSH_CONFIG=$KEYS/ssh_config"; echo "TMACS_TEST_HOST=tmacs-test" ;;
  *) echo "usage: $0 start|stop|status|env" >&2; exit 2 ;;
esac
