#!/usr/bin/env bash
# Upgrade a Linux (cwctl-style) Chatwoot install to the a360-RnD fork tag.
# Mirrors the official `cwctl --upgrade` steps (deployment/setup_20.04.sh),
# but checks out our tag instead of an upstream branch, and backs up first.
#
# Usage (as root on the Chatwoot server):
#   sudo bash a360_upgrade.sh
set -Eeuo pipefail

TAG="v4.19.1-a360.1"
FORK="https://github.com/a360-RnD/chatwoot.git"
APP="/home/chatwoot/chatwoot"
NODE_MIN="24.22.1"
BACKUP_DIR="/root/chatwoot-backup-$(date +%Y%m%d-%H%M)"

step() { echo; echo "=== $* ==="; CURRENT_STEP="$*"; }
trap 'echo; echo "!!! FAILED during: ${CURRENT_STEP:-start}"; echo "!!! Chatwoot may be STOPPED. Follow the ROLLBACK section in deployment/A360_UPGRADE.md and contact the a360 team."' ERR
as_cw() { sudo -i -u chatwoot bash -lc "cd $APP && $1"; }

[[ $EUID -eq 0 ]] || { echo "Please run as root: sudo bash $0"; exit 1; }

step "0. Pre-checks"
CURRENT=$(as_cw "git describe --tags")
echo "Current version: $CURRENT"
if [[ "$CURRENT" == "$TAG" ]]; then echo "Already on $TAG. Nothing to do."; exit 0; fi
as_cw "git update-index --refresh >/dev/null 2>&1; git diff-index --quiet HEAD --" \
  || { echo "Local code changes found in $APP. STOP and contact the a360 team."; exit 1; }
REDIS_MAJOR=$(redis-server --version | awk -F 'v=' '{print $2}' | cut -d. -f1)
[[ "${REDIS_MAJOR:-0}" -ge 7 ]] || { echo "Redis 7+ required (found $REDIS_MAJOR). STOP and contact the a360 team."; exit 1; }

step "1. Backup database and .env to $BACKUP_DIR"
mkdir -p "$BACKUP_DIR"
cp "$APP/.env" "$BACKUP_DIR/.env"
echo "$CURRENT" > "$BACKUP_DIR/previous_version"
envval() { grep -E "^$1=" "$APP/.env" | tail -1 | cut -d= -f2- | tr -d '"' || true; }
PGHOST_V=$(envval POSTGRES_HOST); PGUSER_V=$(envval POSTGRES_USERNAME)
PGPASS_V=$(envval POSTGRES_PASSWORD); PGDB_V=$(envval POSTGRES_DATABASE)
PGPASSWORD="$PGPASS_V" pg_dump -Fc -h "${PGHOST_V:-localhost}" -U "${PGUSER_V:-postgres}" \
  "${PGDB_V:-chatwoot_production}" > "$BACKUP_DIR/chatwoot.dump"
echo "Backup size: $(du -h "$BACKUP_DIR/chatwoot.dump" | cut -f1)"

step "2. Stop Chatwoot (mail stays in the mailbox and is fetched after restart)"
systemctl stop chatwoot.target

step "3. Node.js 24 (needed to build the web assets)"
NODE_CUR=$(node --version 2>/dev/null | cut -c2- || echo 0)
if [[ "${NODE_CUR%%.*}" -eq 24 ]] && dpkg --compare-versions "$NODE_CUR" ge "$NODE_MIN"; then
  echo "Node $NODE_CUR already OK"
else
  mkdir -p /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
  apt-get update && apt-get install -y nodejs
fi
command -v pnpm >/dev/null || npm install -g pnpm

step "4. Fetch and check out $TAG"
as_cw "(git remote get-url a360 >/dev/null 2>&1 || git remote add a360 $FORK) && git fetch a360 tag $TAG --no-tags && git checkout $TAG"

step "5. Install dependencies, build assets, migrate database"
as_cw "rvm list strings | grep -q \"\$(cat .ruby-version)\" || rvm install \"ruby-\$(cat .ruby-version)\"; rvm use \"\$(cat .ruby-version)\" --default \
  && bundle \
  && pnpm i \
  && rake assets:precompile RAILS_ENV=production NODE_OPTIONS='--max-old-space-size=4096 --openssl-legacy-provider' \
  && RAILS_ENV=production POSTGRES_STATEMENT_TIMEOUT=600s bundle exec rake db:migrate"

step "6. Update service files and start Chatwoot"
cp "$APP/deployment/chatwoot-web.1.service" /etc/systemd/system/chatwoot-web.1.service
cp "$APP/deployment/chatwoot-worker.1.service" /etc/systemd/system/chatwoot-worker.1.service
cp "$APP/deployment/chatwoot.target" /etc/systemd/system/chatwoot.target
cp "$APP/deployment/chatwoot" /etc/sudoers.d/chatwoot
systemctl daemon-reload
systemctl start chatwoot.target

step "7. Verify"
for _ in $(seq 1 30); do grep -q '"version"' <<<"$(curl -s -m 3 http://localhost:3000/api || true)" && break; sleep 5; done
curl -s http://localhost:3000/api; echo
systemctl --no-pager --lines=0 status chatwoot-web.1.service chatwoot-worker.1.service
echo
echo "DONE. Expected version 4.19.1 above. Backup kept in $BACKUP_DIR"
