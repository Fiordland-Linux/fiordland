# Fiordland Server

A small, stable base for a home server: SSH, a firewall, Btrfs snapshots and an optional web dashboard. No desktop and nothing else preinstalled, so it suits Discord bots, Jellyfin, Docker, game servers or whatever you build.

## Install without a monitor

1. Download [the Fiordland Server ISO](/iso/fiordland-server-latest.iso) and write it like the desktop one (see [Install Fiordland](/docs/install/)). Plug the server into your router with a cable.
2. Boot the server from the stick, wait a minute, then open this in a browser on the same network:

   ```
   http://fiordland-install.local
   ```

   If that name doesn't work, use the IP address from your router's device list. The installer only answers on your local network.
3. Pick the disk, a name, your user and password, and add your SSH keys (paste them, or import them from your GitHub username). With a key added, password logins over SSH are off unless you turn them on.
4. Log in:

   ```
   ssh you@fiordland.local
   ```

With a monitor and keyboard attached, the same installer runs as a text menu on screen.

## Unattended install

Put a file called `fiordland-install.json` on any USB stick or partition (FAT, exFAT, ext4 or NTFS) and boot the installer with it plugged in. It shows the settings for 20 seconds, then installs. Press Esc to cancel.

```
{
  "disk": "auto",
  "hostname": "homelab",
  "username": "you",
  "password": "change me",
  "github": "your-github-name",
  "kernel": "lts",
  "timezone": "Europe/London"
}
```

`"disk": "auto"` only works when the server has exactly one disk; otherwise use a path like `"/dev/nvme0n1"`. You can also give `ssh_keys` (a list), `ssh_password`, `channel`, `dashboard` and `keymap`. Booting with `fiordland.install=https://example.com/install.json` on the kernel command line fetches the file instead.

## Which kernel

**linux-lts** is the default. It changes the least, which is what you want on a box you set up once and forget. Pick **linux-fiord** for newer hardware support and better performance under load (lots of containers, transcoding, game servers); it updates more often, and linux-lts stays installed as a backup entry in the boot menu.

## What is set up

- SSH with root login off and keys preferred. The firewall rate limits SSH and fail2ban bans repeated failed logins.
- ufw lets nothing else in. Open ports for your services, for example Jellyfin: `sudo ufw allow 8096/tcp`
- The name `hostname.local` works on your network (Avahi).
- The stable update channel, with a snapshot before and after every update.

## Updates

Updates are manual: `sudo tawaki update`, or the button in the dashboard. To update every Sunday at 04:00 instead:

```
fiordland autoupdate on
```

The server is never restarted for you. After a kernel update the dashboard and `fiordland autoupdate status` say a reboot is needed.

## The dashboard

If you left it on, open `https://hostname.local:9090` and log in with your user. It is [Cockpit](https://cockpit-project.org) with a Fiordland page: a terminal, logs, services, storage, updates, snapshots with rollback in one click, and reinstall. It only answers on your local network; your browser warns about the certificate the first time because it signs its own.

## Undo a bad update

```
sudo fiordland-rollback --list
sudo fiordland-rollback N
sudo reboot
```

Or press **Roll back** next to a snapshot in the dashboard. See [Snapshots and rollback](/docs/snapshots/) for the details.

## Reinstall from the browser

In the dashboard, open Fiordland, press **Prepare reinstall**, then **Reboot into the installer**. The server boots the newest installer straight from its own disk, and you finish at `http://fiordland-install.local` like the first time. Nothing is erased until you confirm, and the installer has a button to cancel and boot the old system. From a terminal: `fiordland reinstall prepare`.

This reinstalls Fiordland Server only. To put a different system on the machine you still need a USB stick.
