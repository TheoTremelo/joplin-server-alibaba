# Self-hosted Joplin Server on Alibaba Cloud (1 GiB)

A hardened, end-to-end encrypted note-sync server running on the smallest Alibaba Cloud
Simple Application Server (2 vCPU, 1 GiB RAM, 30 GiB disk, ~US$10/year promo), with automated,
tested, off-site backups.

Every choice below was made, measured and verified on
the real instance.

## Architecture

```mermaid
flowchart LR
    subgraph Clients
        PC[Joplin Desktop]
        Phone[Joplin Mobile]
    end
    subgraph SAS["Alibaba Cloud SAS - AlmaLinux 9, SELinux enforcing"]
        FW[SAS firewall<br/>22 / 80 / 443]
        subgraph Docker["Docker Compose"]
            Caddy[Caddy 2<br/>HTTPS, HSTS]
            App[Joplin Server 3.7.6]
            DB[(PostgreSQL 16)]
        end
        Backup[systemd timer<br/>pg_dump nightly]
    end
    OSS[(OSS bucket, Bangkok<br/>versioning + lifecycle)]
    Offsite[(Personal cloud<br/>manual monthly copy)]

    PC -- "E2EE data over TLS" --> FW
    Phone -- "E2EE data over TLS" --> FW
    FW --> Caddy -- frontend network --> App -- "backend network (internal)" --> DB
    Backup -- "pg_dump" --> DB
    Backup -- "PutObject only, internal endpoint" --> OSS
    OSS -. "console download" .-> Offsite
```

## Security layers (defense in depth)

| Layer | Measure |
|---|---|
| Network | SAS firewall limited to 22/80/443; only Caddy publishes ports; PostgreSQL on an `internal` Docker network |
| Transport | HTTPS via Let's Encrypt (automatic renewal), HSTS, `Server` header removed |
| Host | SSH keys only, no root login, sudo with password, automatic security updates (`dnf-automatic`) |
| MAC | SELinux re-enabled and **enforcing**; containers confined as `container_t` (`selinux-enabled` in Docker) |
| Data | Joplin **end-to-end encryption**: the server only stores ciphertext (zero-knowledge) |
| Backups | Write-only RAM user (no read, list or delete), bucket versioning, lifecycle-managed retention |

## Measured results

| Metric | Value |
|---|---|
| RAM used by the whole stack | ~226 MB (Joplin 185 MB, PostgreSQL 26 MB, Caddy 15 MB) |
| RAM still available on the host | ~287 MB of 889 MB visible (after freeing 192 MB of kdump reservation) |
| Synced items | 889, of which 886 encrypted; the 3 others are sync metadata (`info.json`, `.sync/*`) |
| Database size | 129 MB |
| First full sync | under 1 minute |
| Nightly dump | ~103 MB, ~25 s; upload to OSS over the internal endpoint: < 1 s (~370 MiB/s) |
| Restore test | 889/889 items restored in an isolated PostgreSQL container |
| SELinux | 72 h permissive observation, zero AVC denials, then enforcing; validated after reboot |
| Time to first scan | bots probed `/.env`, `/.git/HEAD`, SSH keys... **less than 1 second** after the certificate was issued (Certificate Transparency logs) |

## Notable finding

Alibaba Cloud's AlmaLinux 9 image disables SELinux with the `selinux=0` kernel parameter, and the
official guide to re-enable it does not mention this, so following it leaves SELinux disabled.
Reported to Alibaba Cloud and confirmed by their engineering team the same day.
Full write-up: [docs/findings/selinux-alibaba-el9.md](docs/findings/selinux-alibaba-el9.md).

## Repository layout

```
compose.yaml              Joplin Server + PostgreSQL + Caddy
Caddyfile                 Reverse proxy and automatic HTTPS
.env.example              Variables to copy into .env (never committed)
docker/daemon.json        Docker daemon: SELinux, log rotation, live-restore
scripts/joplin-backup.sh  Nightly dump + upload to OSS
systemd/                  Backup service and timer
oss/                      RAM policy for the backup user
host/                     Host hardening snippets (SSH, cloud-init, sudo)
docs/decisions.md         Architecture decisions and trade-offs
docs/hardening.md         Host preparation, step by step
docs/runbook.md           Operations: deploy, update, back up, restore
docs/findings/            The SELinux finding
```

## Limitations

- Single instance: no high availability. A host failure means restoring from backup (RPO 24 h).
- Backups and server share one region; the monthly off-site copy covers a regional outage.
- No SMTP configured: no email invitations or password-reset emails (single-user setup).
- The 1 GiB host leaves little headroom; the stack relies on 2 GiB of swap, monitored with `vmstat`.
- Losing the E2EE master password means losing the notes: there is no recovery by design.
