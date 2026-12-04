# Chatwoot upgrade: v4.9.1 → v4.19.1-a360.1

For: the IT team running the Chatwoot server (`A360-Flex`, Linux install in `/home/chatwoot/chatwoot`).

**What this is:** the official Chatwoot v4.19.1 plus one small a360 fix. When an agent
replies with the quoted email, the quote now shows the person who really sent that email
(not the conversation's contact). It also brings the security fixes released since v4.9.1.

**Downtime:** about 15–30 minutes (Chatwoot is stopped while it builds). Incoming email is
not lost — it stays in the mailbox and is fetched after the restart.

## Before you start

- Run it at a quiet time and tell the support team Chatwoot will be down.
- The server needs internet access (GitHub, rubygems.org, npm registry, deb.nodesource.com),
  same as the July upgrade.
- Have about 5 GB of free disk space.

## Upgrade (one command)

```bash
curl -fsSLo /root/a360_upgrade.sh https://raw.githubusercontent.com/a360-RnD/chatwoot/8e585a46c/deployment/a360_upgrade.sh
sudo bash /root/a360_upgrade.sh
```

The script will:

1. Check the current version, local code changes and Redis 7+ (it stops if anything is wrong, before changing anything).
2. Back up the database and `.env` to `/root/chatwoot-backup-<date>/`.
3. Stop Chatwoot.
4. Install Node.js 24 if needed (only used to build the web assets).
5. Check out tag `v4.19.1-a360.1` from `github.com/a360-RnD/chatwoot`.
6. Run `bundle`, `pnpm i`, build assets, run database migrations.
7. Update the systemd service files and start Chatwoot.
8. Print the running version — it must show `"version":"4.19.1"`.

Please send the full output of the script back to the a360 team.

## Check after the upgrade

```bash
curl -s http://localhost:3000/api          # -> "version":"4.19.1"
sudo systemctl status chatwoot-web.1.service chatwoot-worker.1.service
```

Then log in to Chatwoot in the browser and open one email conversation.

## ROLLBACK (only if something goes wrong)

Database migrations only move forward, so a rollback needs both the old code **and** the
database backup. The database must be dropped and recreated before the restore — restoring
on top of the upgraded database leaves the new tables behind and breaks any later upgrade.

The commands below assume the standard install: local PostgreSQL, database
`chatwoot_production` owned by user `chatwoot` (check `POSTGRES_DATABASE` in
`/home/chatwoot/chatwoot/.env`).

```bash
sudo systemctl stop chatwoot.target
BK=$(ls -d /root/chatwoot-backup-* | tail -1)      # the backup made by the script

# 1. old code back
sudo -i -u chatwoot bash -lc 'cd chatwoot && git checkout v4.9.1 && bundle && pnpm i && \
  rake assets:precompile RAILS_ENV=production NODE_OPTIONS="--max-old-space-size=4096 --openssl-legacy-provider"'

# 2. database back
sudo -u postgres dropdb chatwoot_production
sudo -u postgres createdb -O chatwoot chatwoot_production
sudo -u postgres pg_restore -d chatwoot_production "$BK/chatwoot.dump"

sudo systemctl start chatwoot.target
curl -s http://localhost:3000/api          # -> "version":"4.9.1"
```

## Note for later

From v4.19 Chatwoot refuses to send webhooks to private addresses (10.x, 192.168.x,
127.0.0.1, internal hostnames). Our AI agent's webhook uses a public address today, so this
is fine. If the agent is ever moved to an internal address, its webhook will stop working.
