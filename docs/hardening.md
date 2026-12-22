# Host preparation (AlmaLinux 9 on Alibaba Cloud SAS)

What the image ships with differs from a stock AlmaLinux install. Audit it first:
`cat /proc/cmdline`, `sysctl vm.swappiness`, `free -m`, `sestatus`.

## 1. Admin user and SSH

1. Create a non-root admin user in the `wheel` group and add an ed25519 public key
   to `~/.ssh/authorized_keys` (`chmod 700 ~/.ssh`, `chmod 600 authorized_keys`, `restorecon -R ~/.ssh`).
2. Drop in [`host/10-hardening.conf`](../host/10-hardening.conf) under `/etc/ssh/sshd_config.d/`.
3. Verify the **effective** configuration, not the file: `sudo sshd -T | grep -E 'permitrootlogin|passwordauthentication'`.
4. Keep the Workbench account (key managed by Alibaba, protected by the console and MFA) as a
   break-glass access.

Optional: restrict port 22 in the SAS firewall to a fixed home IP (`/32`).

## 2. Hostname

cloud-init resets the hostname at boot. Set it with `hostnamectl set-hostname`, then add
[`host/zz-hostname.cfg`](../host/zz-hostname.cfg): files in `cloud.cfg.d` are read in alphabetical
order and the last one wins.

## 3. Automatic security updates

```
sudo dnf install dnf-automatic
# /etc/dnf/automatic.conf: upgrade_type = security, apply_updates = yes
sudo systemctl enable --now dnf-automatic.timer
```

## 4. Memory on a 1 GiB host

| Change | Why |
|---|---|
| 2 GiB swap file (`fallocate`, `mkswap`, `/etc/fstab`) | safety net against OOM kills |
| `vm.swappiness = 10` | the image forces `0` in `/etc/sysctl.conf`, which is read after `/etc/sysctl.d/`: fix it at the source |
| Disable kdump and remove `crashkernel` (`grubby --update-kernel=ALL --remove-args=crashkernel`, `auto_reset_crashkernel no` in `/etc/kdump.conf`) | frees the 192 MB reserved for crash dumps: visible RAM goes from 697 to 889 MB |

## 5. SELinux

See [findings/selinux-alibaba-el9.md](findings/selinux-alibaba-el9.md). In short:

```
sudo sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config
sudo grubby --update-kernel ALL --remove-args selinux
sudo fixfiles -F onboot && sudo reboot
# observe: sudo ausearch -m avc,user_avc -ts boot   (expect no matches)
sudo setenforce 1 && sudo sed -i 's/^SELINUX=permissive/SELINUX=enforcing/' /etc/selinux/config
```

## 6. Docker Engine

```
sudo dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
sudo dnf install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
# check the GPG fingerprint: 060A 61C5 1B55 8A7F 742B 77AA C52F EB6B 621E 9F35
sudo install -D -m 644 docker/daemon.json /etc/docker/daemon.json
sudo systemctl enable --now docker
sudo docker info | grep -A6 'Security Options'   # expect selinux, cgroupns, seccomp
```

## 7. sudo convenience without dropping the password

[`host/sudoers-timeout`](../host/sudoers-timeout): a 30-minute credential cache instead of
`NOPASSWD`, so that becoming root still requires both the SSH key and the password.
