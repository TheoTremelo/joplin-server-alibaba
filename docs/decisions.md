# Architecture decisions

Each decision records the context, the choice, and the trade-off accepted.

## 1. Simple Application Server instead of ECS

- **Context:** personal, single-user service; tight budget.
- **Decision:** Alibaba Cloud Simple Application Server (2 vCPU, 1 GiB) in Bangkok.
- **Trade-off:** ~US$10/year (first-year promo) versus ~US$300/year for a comparable pay-as-you-go
  ECS. In exchange: a managed VPC with no custom networking, and only 1 GiB of RAM, which drives
  most of the tuning below. Bangkok also avoids the ICP filing required in mainland China.

## 2. Docker Compose instead of a native install

- **Decision:** Docker Engine + Compose v2.
- **Why:** the official Joplin Server image is documented with Compose; the whole stack is
  declarative and reproducible from three files.
- **Alternative considered:** Podman (daemonless, rootless, native on AlmaLinux). More secure by
  design, but Compose support and documentation for Joplin are weaker.
- **Trade-off accepted:** Docker publishes ports through its own netfilter rules, bypassing the
  host firewall. Mitigation: only Caddy publishes ports; the SAS firewall remains the outer barrier.
  The admin user is **not** in the `docker` group, since that is equivalent to passwordless root.

## 3. Caddy as reverse proxy

| Option | For | Against |
|---|---|---|
| **Caddy** (chosen) | automatic HTTPS and renewal, 10-line config, ~15-40 MB RAM | less common in enterprises |
| Nginx | the standard, very fast | separate certbot, more configuration to maintain |
| Traefik | Docker-label configuration | heavier, overkill for one service |
| Alibaba ALB/SLB | managed, WAF available | costs several times the server price |

## 4. PostgreSQL instead of SQLite

- **Decision:** PostgreSQL 16 Alpine, tuned for 200 MB (`shared_buffers=64MB`, `max_connections=20`).
- **Why:** recommended by Joplin for production; clean, consistent dumps with `pg_dump`.
- **Trade-off:** ~26-76 MB of RAM versus near zero for SQLite.

## 5. Pinned application image

- **Decision:** `joplin/server:3.7.6` instead of `latest`.
- **Why:** an upgrade may run irreversible database migrations; it must be a deliberate step
  (read release notes, back up, change the tag). PostgreSQL and Caddy track their major branch
  (`16-alpine`, `2-alpine`), which only receive compatible fixes.

## 6. SELinux enforcing on a cloud image that disables it

- **Context:** the Alibaba AlmaLinux 9 image boots with `selinux=0`.
- **Decision:** re-enable SELinux (permissive, full relabel, 72 h observation, then enforcing) and
  enable `selinux-enabled` in Docker so containers run confined as `container_t`.
- **Why:** this is the main containment layer if a container is compromised.
  The Alibaba agents run as `unconfined_service_t` and are unaffected.

## 7. End-to-end encryption

- **Decision:** enable Joplin E2EE on the first client, before the first sync.
- **Why:** the server, its database, its backups and the cloud provider only ever see ciphertext.
- **Trade-off:** the web UI cannot display notes; a lost master password is unrecoverable.

## 8. Backups: OSS with a write-only identity

| Option | Verdict |
|---|---|
| Server pushes to a personal cloud (rclone token) | rejected: the token grants full access to the whole account, so a compromised server could delete every backup |
| PC pulls over SSH | possible, but depends on the PC being on |
| **Server pushes to OSS with a RAM user limited to `oss:PutObject`** (chosen) | a compromised server can add files but not read, list or delete them; versioning preserves anything overwritten |

- Retention: 7 days locally; on OSS, current versions expire after 30 days and previous versions
  are deleted 7 days later (lifecycle rules applied by OSS, not by the server).
- Off-site copy (3-2-1 rule): a dump downloaded monthly from the OSS console to a personal cloud.
- Internal endpoint (`oss-<region>-internal`): free traffic, never leaves Alibaba's network.
