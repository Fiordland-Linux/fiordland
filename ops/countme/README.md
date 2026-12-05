# Weekly install count

Installed systems run `fiordland-countme.timer` from `fiordland-base`. At most once a week it sends `GET https://fiordlandlinux.org/countme?age=N`, where N is how long ago the system was installed: 1 within a week, 2 within a month, 3 within six months, 4 longer. The request has no ID and a fixed user agent. It is skipped on the live ISO, when `/etc/fiordland/countme` says `off` (`sudo fiordland countme off`), and in virtual machines started with `-smbios type=11,value=io.systemd.credential:fiordland.countme=off`, which `vm.sh` does for every test VM.

`tools/countme-server.py` answers it behind Caddy. On disk it keeps only one number per week and age, in `/var/lib/fiordland-countme/counts.json`. To stop one address from inflating the count it allows at most 5 counts per address per week; addresses are kept in memory as a keyed hash whose key is new each week, and are never written anywhere. `/stats.json` publishes the totals. The site shows the last complete week's installs that are older than a week, so short-lived test installs are left out.

Install on the server:

    install -m 0755 tools/countme-server.py /usr/local/bin/fiordland-countme-server
    install -m 0644 ops/countme/fiordland-countme-server.service /etc/systemd/system/
    systemctl daemon-reload && systemctl enable --now fiordland-countme-server

Add `caddy.snippet` to the `route` block of the fiordlandlinux.org site, before the catch-all `handle`, then `caddy validate` and reload.
