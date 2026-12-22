# Runbook

All `docker compose` commands run from `/opt/joplin` (root-owned, mode 750).

## Deploy

```
sudo mkdir -p /opt/joplin && cd /opt/joplin
# copy compose.yaml and Caddyfile, then create .env from .env.example
sudo sed -i "s|CHANGE_ME|$(openssl rand -hex 24)|" .env && sudo chmod 600 .env
sudo docker compose config --quiet && echo "compose OK"
dig @1.1.1.1 joplin.example.com +short     # must return the server IP BEFORE starting Caddy
sudo docker compose up -d
```

Immediately log in at `https://<domain>/login` with `admin@localhost` / `admin` and change the
password: scanners find new hostnames within seconds through Certificate Transparency logs.

> PostgreSQL reads `POSTGRES_PASSWORD` only when it initializes an empty volume. Changing `.env`
> later does not change the database password (use `ALTER USER` inside the container).

## Daily checks

| Check | Command |
|---|---|
| Containers | `sudo docker compose ps` |
| Last backup | `journalctl -u joplin-backup -n 6 --all --no-pager` |
| Failed units | `systemctl --failed` |
| Memory | `sudo docker stats --no-stream`, `free -m`, `vmstat 5 5` (watch `si`/`so`) |
| SELinux | `sudo ausearch -m avc,user_avc -ts today` |

## Update Joplin Server

1. Read the release notes for migrations or breaking changes.
2. Run a backup: `sudo systemctl start joplin-backup.service`.
3. Change the tag in `compose.yaml`, then `sudo docker compose pull app && sudo docker compose up -d`.
4. Check the logs: `sudo docker compose logs app | tail -20`.

## Backups

Install:

```
sudo install -m 750 scripts/joplin-backup.sh /usr/local/bin/joplin-backup.sh
sudo install -m 644 systemd/joplin-backup.* /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now joplin-backup.timer
```

OSS side: private bucket in the same region, versioning on, lifecycle on prefix `joplin/`
(current versions expire after 30 days, previous versions deleted after 7 days), RAM user with
[`oss/ram-policy-putonly.json`](../oss/ram-policy-putonly.json), `ossutil` 2.x configured in
`/root/.ossutilconfig` (mode 600) with the region's **internal** endpoint.
Note: `/usr/local/bin` is not in sudo's `secure_path`; always call `/usr/local/bin/ossutil`.

Least-privilege check (both must return `403 AccessDenied`):

```
sudo /usr/local/bin/ossutil ls -c /root/.ossutilconfig oss://YOUR-BUCKET/
sudo /usr/local/bin/ossutil rm -c /root/.ossutilconfig oss://YOUR-BUCKET/joplin/test.dump
```

## Restore test (monthly)

```
sudo docker run -d --name pgtest -e POSTGRES_PASSWORD=test postgres:16-alpine
sleep 10
sudo docker exec pgtest createdb -U postgres joplin
sudo sh -c 'docker exec -i pgtest pg_restore -U postgres -d joplin --no-owner < $(ls -t /var/backups/joplin/*.dump | head -1)'
sudo docker exec pgtest psql -U postgres -d joplin -c "SELECT count(*) FROM items;"   # compare with production
sudo docker rm -f pgtest
```

The `sudo sh -c` wrapper matters: the backup directory is root-only, so the glob and the
redirection must be expanded by a root shell, not by the calling user's shell.

## Full restore (disaster recovery)

1. Provision a host, apply [hardening.md](hardening.md), deploy the stack **without** starting `app`:
   `sudo docker compose up -d db`.
2. Download the latest dump from OSS (console) to the host, then restore it into the fresh,
   empty database:
   ```
   sudo docker compose cp joplin_YYYY-MM-DD_HHMM.dump db:/tmp/restore.dump
   sudo docker compose exec db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner /tmp/restore.dump'
   ```
3. `sudo docker compose up -d`, point the DNS record to the new IP, log in from a client with the
   E2EE master password.

> This full procedure has not been rehearsed yet (planned as a disaster-recovery drill).
> The restore test above validates the dump itself.

## Verify end-to-end encryption

```
sudo docker compose exec db psql -U joplin_user -d joplin -c \
  "SELECT count(*) AS total, count(*) FILTER (WHERE convert_from(content,'UTF8') LIKE '%JED01%') AS encrypted FROM items;"
```

Only `info.json`, `.sync/version.txt` and `.sync/readme.txt` should be unencrypted.
