#!/usr/bin/env bash
# e2e_sshd_service.sh start|stop|restart|log: the Linux runner's sshd, with
# systemd or without it.
#
# A GitHub runner boots with systemd and keeps its `ssh` service. A Namespace
# runner does not ("System has not been booted with systemd as init system"),
# so there sshd is started directly: the same /etc/ssh/sshd_config and drop-ins,
# logging to a file, since no journal or syslog takes its lines.
#
# `stop` stops the listener alone, as the service's stop does: a connection
# already made stays. `log` prints everything sshd has logged.
set -euo pipefail

PORT=22
LOG=/var/log/e2e_sshd.log

booted_with_systemd() { [ -d /run/systemd/system ]; }

# The listeners that would keep ours from 127.0.0.1. A Namespace runner has one
# of its own on its network address, out of this job's reach: it stays.
listeners() {
  sudo ss -H -ltnp "sport = :$PORT" |
    awk -v p=":$PORT" '$4 == "127.0.0.1" p || $4 == "0.0.0.0" p || $4 == "*" p || $4 == "[::]" p'
}

answers() { (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; }

# The start returns before sshd has bound its port.
wait_answers() {
  local _
  for _ in $(seq 20); do
    answers && return 0
    sleep 1
  done
  echo "::error::sshd did not start"
  booted_with_systemd || sudo tail -n 20 "$LOG" || true
  return 1
}

# Every sshd among them, whoever started it: an image's own would keep ours from
# binding, and answer in its place with another config.
stop_direct() {
  local pids _
  pids=$(listeners | grep -o '"sshd",pid=[0-9]*' | grep -o '[0-9]*$' | sort -u || true)
  if [ -n "$pids" ]; then
    echo "stopping the sshd listening on port $PORT: $(echo "$pids" | tr '\n' ' ')"
    # shellcheck disable=SC2086 # one argument a pid
    sudo kill $pids
  fi
  for _ in $(seq 10); do
    [ -z "$(listeners)" ] && return 0
    sleep 1
  done
  echo "::error::port $PORT is still taken: $(listeners)"
  return 1
}

start() {
  if booted_with_systemd; then
    sudo systemctl start ssh
  else
    echo "no systemd here: starting /usr/sbin/sshd directly, logging to $LOG"
    sudo mkdir -p /run/sshd
    sudo ssh-keygen -A # only the host keys that are missing
    sudo /usr/sbin/sshd -E "$LOG"
  fi
  wait_answers
}

stop() {
  if booted_with_systemd; then
    sudo systemctl stop ssh
  else
    stop_direct
  fi
}

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  restart)
    if booted_with_systemd; then
      # Ubuntu 24.04 starts sshd from ssh.socket, which listens on every
      # address whatever ListenAddress says. The service reads the config.
      sudo systemctl disable --now ssh.socket 2>/dev/null || true
      sudo systemctl restart ssh
      wait_answers
    else
      stop_direct
      start
    fi
    ;;
  log)
    if booted_with_systemd; then
      sudo journalctl --no-pager
    else
      sudo cat "$LOG"
    fi
    ;;
  *)
    echo "usage: $0 start|stop|restart|log" >&2
    exit 2
    ;;
esac
