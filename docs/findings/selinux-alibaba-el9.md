# Why Alibaba Cloud’s SELinux guide doesn’t work on AlmaLinux 9 — and how to fix it

*December 2026*

## TL;DR

Alibaba Cloud ships its AlmaLinux 9 image with SELinux turned off through the `selinux=0` kernel parameter. Its official guide to re-enable SELinux only edits `/etc/selinux/config`, so after following it the file says `enforcing` while SELinux is still `Disabled` at runtime. The fix is one documented command — `grubby --update-kernel ALL --remove-args selinux` — followed by a proper relabel in permissive mode.

> Observed on an AlmaLinux 9 image (Simple Application Server, Bangkok region), December 2026. Alibaba Cloud support confirmed the issue and stated that it applies to EL9 series images in general (AlmaLinux 9, RHEL 9, CentOS Stream 9).

## Context

I am building a self-hosted Joplin sync server on a small Alibaba Cloud Simple Application Server (2 vCPU, 1 GiB RAM) as a portfolio project. Before installing Docker, I audited what the cloud image had changed from a stock AlmaLinux 9 install. Three defaults stood out:

| Setting | Image default | Stock AlmaLinux / RHEL 9 |
| --- | --- | --- |
| `vm.swappiness` | `0` (in `/etc/sysctl.conf`) | `60` |
| kdump memory reservation | 192 MB reserved on a 1 GiB instance | Same mechanism, enabled by default |
| SELinux | Disabled via `selinux=0` on the kernel command line | Enabled, `enforcing` |

This article is about the third one. Alibaba Cloud does document it as a choice: a 2019 community blog post states that SELinux is disabled by default on all ECS Linux public images. What is not documented is how that choice interacts with Enterprise Linux 9.

## Reproduction

### Initial state

```console
$ sestatus
SELinux status:                 disabled
$ grep -o 'selinux=[0-9]' /proc/cmdline
selinux=0
$ grep '^SELINUX=' /etc/selinux/config
SELINUX=disabled
$ rpm -q selinux-policy-targeted policycoreutils
selinux-policy-targeted-38.1.86-1.el9.noarch
policycoreutils-3.6-9.el9.x86_64
```

The policy packages are still installed, so SELinux can be re-enabled. The kernel parameter is the only thing keeping it off. It is set in three places:

```console
$ grep -H selinux /etc/default/grub /etc/kernel/cmdline
/etc/default/grub:GRUB_CMDLINE_LINUX="rhgb quiet selinux=0 net.ifnames=0 ..."
/etc/kernel/cmdline:root=UUID=... ro rhgb quiet selinux=0 net.ifnames=0 ...
```

The third place is every Boot Loader Specification entry under `/boot/loader/entries/`, which is what GRUB actually boots.

### Following Alibaba Cloud’s guide

The official guide, [View the status of SELinux and enable or disable SELinux](https://www.alibabacloud.com/help/en/ecs/user-guide/enable-or-disable-selinux), asks for two changes and a reboot. I applied them exactly as written:

```console
$ sudo sed -i 's/^SELINUX=.*/SELINUX=enforcing/' /etc/selinux/config
$ sudo touch /.autorelabel
$ sudo reboot
```

After the reboot:

```console
$ grep '^SELINUX=' /etc/selinux/config
SELINUX=enforcing
$ getenforce
Disabled
$ ls -la /.autorelabel
-rw-r--r-- 1 root root 0 Dec 19 06:27 /.autorelabel
```

The configuration file says `enforcing`. The kernel says `Disabled`. The relabel never ran, because `/.autorelabel` is only processed when SELinux is loaded.

## Root cause

On Enterprise Linux 9, SELinux has two switches in series. The kernel command line decides whether SELinux exists at all; `/etc/selinux/config` only picks the mode once it does.

*SELinux on EL9: two switches in series. The config file only matters if the kernel loads SELinux.*

```mermaid
flowchart TD
    A["Switch 1: kernel command line<br/>(boot entry, fixed with grubby)"] --> B{"selinux=0 ?"}
    B -- yes --> C["SELinux not loaded<br/>config file ignored<br/>getenforce: Disabled"]
    B -- no --> D["Kernel loads SELinux"]
    D --> E["Switch 2: /etc/selinux/config<br/>(the only thing Alibaba's guide edits)"]
    E -- enforcing --> F[Enforcing]
    E -- permissive --> G[Permissive]
    E -- disabled --> H["EL9: no policy loaded"]
```

Since RHEL 9.0, Red Hat no longer supports disabling SELinux through `SELINUX=disabled` in the config file: the only supported way is the `selinux=0` kernel parameter, which “causes the kernel to not load any part of the SELinux infrastructure”. Red Hat adds: “Do not use the `selinux=0` parameter in a production environment.” Alibaba’s image uses exactly that parameter, and Alibaba’s guide only touches the second switch.

## Why it matters

This is not an exploitable vulnerability. It is a documentation gap that can create a **false sense of security**: anyone who follows the guide and then checks only the configuration file — a reviewer, an auditor, a configuration-management tool reading the file — will conclude SELinux is enforcing when it is not running at all.

The impact has limits, and they are worth stating:

- **It is visible if you check the runtime state.** `getenforce` or `sestatus` immediately shows `Disabled`.
- **Hardening benchmarks catch it.** CIS-style benchmarks for RHEL check that SELinux is not disabled in the bootloader configuration, not only in the config file.
- **Few users re-enable SELinux on Alibaba Cloud**, since an older support FAQ advises against it (see below).

The lesson is a general one: verify the effective state (`getenforce`, `/proc/cmdline`, `sshd -T`), not the declared configuration.

## The fix

This combines Red Hat’s procedure (permissive first, then relabel) with the missing `grubby` step. Take a snapshot first.

1. Set the target mode to **permissive**. Never boot a freshly relabelled system straight into enforcing.

```console
$ sudo sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config
$ sudo rm -f /.autorelabel
```

2. Remove `selinux=0` from every boot entry:

```console
$ sudo grubby --update-kernel ALL --remove-args selinux
$ sudo grubby --info=ALL | grep '^args'
```

3. Check the templates used for future kernels. On my system, `--update-kernel ALL` cleaned them too; a partial fix (`--update-kernel DEFAULT`, or editing a BLS entry by hand) would leave them in place, and the next kernel update would silently bring `selinux=0` back.

```console
$ grep -H selinux /etc/default/grub /etc/kernel/cmdline   # expected: no output
```

4. Schedule a forced relabel and reboot. The system relabels every file, then reboots a second time on its own.

```console
$ sudo fixfiles -F onboot
System will relabel on next boot
$ sudo reboot
```

5. Watch for denials for a day or two (`ausearch -m avc`), then switch to `enforcing` in `/etc/selinux/config`.

Interestingly, the fix is written in the image itself: the comment block in `/etc/selinux/config` (shipped by AlmaLinux, inherited from RHEL) explains that `SELINUX=disabled` no longer fully disables SELinux since RHEL 9, and gives the exact `grubby --remove-args selinux` command to revert.

## Verification

After the relabel:

```console
$ sestatus
SELinux status:                 enabled
Loaded policy name:             targeted
Current mode:                   permissive
Mode from config file:          permissive
$ grep -c selinux=0 /proc/cmdline
0
$ ls -Z ~/.ssh/authorized_keys /etc/passwd
system_u:object_r:passwd_file_t:s0 /etc/passwd
unconfined_u:object_r:ssh_home_t:s0 /home/<user>/.ssh/authorized_keys
```

### Alibaba Cloud agents

The main concern with re-enabling SELinux on Alibaba Cloud is the platform agents (Cloud Assistant, CloudMonitor, Security Center). None of their documentation mentions SELinux. In practice, they run in the unconfined service domain, because no dedicated policy exists for them:

```console
$ ps -eZ | grep -Ei 'aliyun|argus|AliYunDun'
system_u:system_r:unconfined_service_t:s0 ... AliYunDunUpdate
system_u:system_r:unconfined_service_t:s0 ... argusagent
system_u:system_r:unconfined_service_t:s0 ... AliYunDun
system_u:system_r:unconfined_service_t:s0 ... aliyun-service
system_u:system_r:unconfined_service_t:s0 ... AliYunDunMonitor
```

SELinux barely restricts `unconfined_service_t`, so the agents are unlikely to break in enforcing mode. The real gain is on confined services: `sshd` and, later, Docker containers (`container_t`).

### Checking the audit trail before trusting “zero denials”

An empty `ausearch -m avc` result only means something if SELinux events actually reach the audit log. Two checks:

```console
$ sudo journalctl -k -b | grep 'type=1403'
kernel: audit: type=1403 ... lsm=selinux res=1     # policy load at boot, before auditd started
$ sudo load_policy
$ sudo grep 'type=MAC_POLICY_LOAD' /var/log/audit/audit.log | tail -1
type=MAC_POLICY_LOAD ... auid=1001 ... lsm=selinux res=1 AUID="<user>"
```

Reloading the policy generates a fresh event while `auditd` is running, which proves the chain works. Note that the audit trail records the original login user, not root, even through `sudo`.

> Final status (22 December 2026): after a 72-hour observation window in permissive mode with zero AVC or USER\_AVC denials, the system was switched to enforcing and rebooted. After the reboot, SELinux is enforcing (current mode and config file), selinux=0 is absent from the kernel command line, and the Docker stack (Joplin Server, PostgreSQL, Caddy, running as container\_t with Docker’s selinux-enabled option), SSH, the nightly backup job and the Alibaba Cloud agents all work, still with zero denials.

## How other clouds handle it

| Provider and image | SELinux by default | Documents the `selinux=0` step? |
| --- | --- | --- |
| Alibaba Cloud, ECS/SAS Linux public images | Disabled ([blog, 2019](https://www.alibabacloud.com/blog/selinux-usage-in-alibaba-cloud-ecs_594556)) | No ([enable guide](https://www.alibabacloud.com/help/en/ecs/user-guide/enable-or-disable-selinux)) |
| Huawei Cloud, AlmaLinux / Rocky 9 | Disabled (implied by a dedicated guide) | Yes ([guide](https://support.huaweicloud.com/intl/en-us/bestpractice-ecs/ecs_bp_0534.html)) |
| AWS, Amazon Linux 2023 | Enabled, permissive ([docs](https://docs.aws.amazon.com/linux/al2023/ug/default-SELinux-modes-states.html)) | Not needed |
| AWS, RHEL and Rocky (WorkSpaces Applications) | Enabled, enforcing ([docs](https://docs.aws.amazon.com/appstream2/latest/developerguide/selinux.html)) | Not needed |

Huawei’s guide includes `grubby --update-kernel ALL --remove-args selinux`, but goes straight to enforcing without the permissive step Red Hat recommends.

### Alibaba’s documentation contradicts itself

- A support FAQ, [Prohibited operations to guarantee system stability](https://www.alibabacloud.com/help/en/after-sales-support/latest/which-operations-must-be-avoided-while-using-alibaba-cloud-services) (last updated October 2019), says: “Do not enable Selinux service”, warning that Alibaba Cloud services may become unavailable. The same page also forbids enabling NetworkManager, which is the only network stack on Enterprise Linux 9, so it is clearly outdated.
- The current ECS guide (Chinese version updated July 2026) explains how to enable SELinux — but its examples are Alibaba Cloud Linux 3 and CentOS 7.6, both pre-EL9, where editing the config file was enough. It defers to each distribution’s documentation for RHEL 9.
- The image import checker, [sersi](https://www.alibabacloud.com/help/en/ecs/user-guide/check-whether-an-image-meets-the-import-requirements), checks whether SELinux is disabled and lists boot failure as the impact.

My reading, not an official statement: the procedure was written for EL7/EL8, where `SELINUX=disabled` in the config file fully disabled SELinux. RHEL 9 removed that behaviour, so the EL9 images switched to `selinux=0` — a parameter Red Hat explicitly says not to use in production — and the re-enable guide was never updated.

## Takeaways

- **A cloud image is never neutral.** Check `/proc/cmdline`, `sysctl` and `free -m` on any new instance: the provider’s defaults are tuned for its fleet, not your workload.
- **On Alibaba Cloud EL9 images, re-enabling SELinux takes one extra command:** `grubby --update-kernel ALL --remove-args selinux`.
- **Verify the effective state, not the declared one.** A config file is an intention; `getenforce` is a fact.
- **Before trusting “zero denials”, prove the logging chain works.**

## Reported to Alibaba Cloud

- [x] Feedback submitted on the documentation page and support ticket opened — 19 December 2026
- [x] Confirmed by Alibaba Cloud after-sales engineering the same day

The engineer confirmed three points:

- **The omission is real.** In their words, “following the existing documentation will indeed fail to enable SELinux on the AlmaLinux 9 public image”.
- **The scope is EL9 in general**, not just this image: AlmaLinux 9, RHEL 9 and CentOS Stream 9 public images carry the same `selinux=0` parameter.
- **The 2019 “prohibited operations” FAQ is outdated**, written for the CentOS 7 era.

The report was forwarded to the documentation team, and the four-step procedure in *The fix* was validated as a workaround until the guide is updated.

- [ ] Documentation update — to add when published

## Environment

| Item | Value |
| --- | --- |
| Service | Simple Application Server, 2 vCPU / 1 GiB, Bangkok region |
| Image | AlmaLinux 9 (installed as 9.5, updated to 9.x, kernel 5.14.0-741) |
| Packages | selinux-policy-targeted 38.1.86, policycoreutils 3.6 |
| Date | December 2026 |

## Sources

All consulted on 19 December 2026.

- Red Hat, [RHEL 9 – Considerations in adopting RHEL 9, Security](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html/considerations_in_adopting_rhel_9/assembly_security_considerations-in-adopting-rhel-9): removal of `SELINUX=disabled` support
- Red Hat, [RHEL 9 – Using SELinux, Changing SELinux states and modes](https://docs.redhat.com/en/documentation/red_hat_enterprise_linux/9/html/using_selinux/changing-selinux-states-and-modes_using-selinux): `selinux=0`, permissive-first relabel
- Alibaba Cloud, [Enable or disable SELinux](https://www.alibabacloud.com/help/en/ecs/user-guide/enable-or-disable-selinux)
- Alibaba Cloud, [Prohibited operations to guarantee system stability](https://www.alibabacloud.com/help/en/after-sales-support/latest/which-operations-must-be-avoided-while-using-alibaba-cloud-services)
- Alibaba Cloud, [Check and fix images with sersi](https://www.alibabacloud.com/help/en/ecs/user-guide/check-whether-an-image-meets-the-import-requirements)
- Alibaba Cloud Community, [SELinux Usage in Alibaba Cloud ECS](https://www.alibabacloud.com/blog/selinux-usage-in-alibaba-cloud-ecs_594556) (2019)
- Huawei Cloud, [Enabling SELinux for AlmaLinux and Rocky Linux 9.0](https://support.huaweicloud.com/intl/en-us/bestpractice-ecs/ecs_bp_0534.html)
- AWS, [Default SELinux status and modes for AL2023](https://docs.aws.amazon.com/linux/al2023/ug/default-SELinux-modes-states.html)
- AWS, [SELinux on RHEL and Rocky Linux (WorkSpaces Applications)](https://docs.aws.amazon.com/appstream2/latest/developerguide/selinux.html)
