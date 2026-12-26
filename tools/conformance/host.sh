#!/bin/sh
# Runs inside a container: `sh /conf/host.sh shell|agent|db`. An sshd for the
# user demo, with what that host's screens show.
set -eu
role=$1
# grep: BusyBox's takes no --exclude-dir, which the content search passes.
packages="openssh tmux git bash grep"
[ "$role" != db ] || packages="$packages postgresql17"
apk add -q --no-progress $packages
adduser -D -s /bin/bash demo
echo "demo:$(cat /conf/password)" | chpasswd
ssh-keygen -A >/dev/null

# A repository with history, a branch, and a staged, a changed and a new file.
cat >/tmp/repo.sh <<'REPO'
set -e
git config --global user.name Demo
git config --global user.email demo@example.com
git config --global init.defaultBranch main
mkdir -p ~/project/src ~/project/docs && cd ~/project && git init -q
printf '# Demo project\n\nA **small** service.\n\n- [x] serve\n- [ ] log\n' >README.md
printf 'def greet(name):\n    return "hello " + name\n\n\nprint(greet("demo"))\n' >src/app.py
printf 'Notes\n' >docs/notes.txt
git add . && git commit -qm 'Start the demo project'
printf '\nThe greeting is in src/app.py.\n' >>README.md
git commit -qam 'Say where the greeting is'
git branch feature/logging
sed -i 's/hello/Hello/' src/app.py && git add src/app.py
printf 'More notes\n' >>docs/notes.txt
printf 'TODO: logging\n' >todo.txt
REPO
su demo -c 'sh /tmp/repo.sh'

env=HOST_ROLE=$role
case "$role" in
  agent)
    install -m 755 /conf/claude /usr/local/bin/claude
    su demo -c 'mkdir -p -m 700 ~/.local/share/jeansh ~/.fake-claude && install -m 700 /conf/jeansh-agent ~/.local/share/jeansh/'
    # The version file starts absent: writing it is how the reload card is raised.
    env="$env FAKE_CLAUDE_STATE=/home/demo/.fake-claude FAKE_CLAUDE_VERSION_FILE=/home/demo/.fake-claude/version"
    env="$env JEANSH_AGENT_VERSION_CHECK=1s JEANSH_AGENT_CLAUDE_SETTLE=1s JEANSH_AGENT_RESTORE_WAIT=60s" ;;
  db)
    mkdir -p /run/postgresql /var/lib/demo-db
    chown postgres /run/postgresql /var/lib/demo-db
    install -m 600 -o postgres /conf/password /tmp/pw
    su postgres -c 'initdb -D /var/lib/demo-db --auth=scram-sha-256 -U postgres --pwfile=/tmp/pw >/dev/null &&
      pg_ctl -D /var/lib/demo-db -l /tmp/pg.log -w start >/dev/null'
    PGPASSWORD=$(cat /tmp/pw) psql -q -h 127.0.0.1 -U postgres -v ON_ERROR_STOP=1 <<'SQL'
CREATE DATABASE demo;
\c demo
CREATE TABLE people (id serial PRIMARY KEY, name text NOT NULL, city text, joined date);
INSERT INTO people (name, city, joined)
  SELECT 'Person ' || n, (ARRAY['Oslo','Lima','Kyoto'])[1 + n % 3], date '2026-01-01' + n FROM generate_series(1, 120) n;
CREATE TABLE orders (id serial PRIMARY KEY, person_id int REFERENCES people, total numeric(8,2), paid boolean);
INSERT INTO orders (person_id, total, paid) SELECT 1 + n % 120, n * 3.5, n % 4 <> 0 FROM generate_series(1, 300) n;
CREATE VIEW unpaid AS SELECT * FROM orders WHERE NOT paid;
SQL
    rm /tmp/pw ;;
esac

# Alpine's sshd refuses forwarding, which the database tunnel is.
exec /usr/sbin/sshd -D -e -o PasswordAuthentication=yes -o AllowTcpForwarding=yes -o "SetEnv=$env"
