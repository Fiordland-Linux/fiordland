# Privacy

Fiordland collects as little as it can. The operating system sends no telemetry about you or what you do, the website has no analytics, trackers or ads, and nothing is sold or shared for marketing. The one thing Fiordland counts is how many systems are installed, once a week and without any ID (see [the install count](#the-install-count)).

## The operating system

Fiordland has no crash reporting, hardware survey or statistics about how you use your computer. It also turns off the background contacts that Arch and KDE make by default: the NetworkManager connectivity check, the avahi announcement of your hostname and IP address on the local network, the Discover update notifier, and Firefox telemetry, studies and sponsored content.

What an installed system still contacts on its own, and why:

- Kuaka, the update app, checks for updates 90 seconds after you sign in and then every 6 hours. That check reaches your package mirror, Flathub, and `fiordlandlinux.org` for the release notes and the Arch Linux news, so it can warn you before an update that needs manual steps. You can set the interval anywhere from 1 hour to once a week in Kuaka's settings.
- systemd-timesyncd keeps the clock right using `arch.pool.ntp.org`.
- Once a week: the install count sends one request to `fiordlandlinux.org`, described below.
- Weekly or slower: reflector refreshes the mirror list from `archlinux.org`, pkgfile refreshes its file index from your mirror, and the Arch keyring syncs its keys over WKD.
- Daily: tawaki refreshes the Flathub app catalogue, and fwupd checks the LVFS firmware list.
- Package updates, when you run them, come from `fiordlandlinux.org`, the Arch Linux and CachyOS mirrors, and Flathub.
- Apps you install yourself (browsers, Steam, Discord and so on) follow their own privacy policies.

We checked this list by recording every packet a fresh install sent during its first ten minutes after sign-in. The only names it looked up were the time server, the package mirror, Flathub and `fiordlandlinux.org`.

These requests carry what any download carries: your IP address and the file being fetched. Fiordland's own servers do not log them, apart from ISO downloads (see below).

## The install count

To know roughly how many people use Fiordland, each installed system is counted once a week. A timer sends one request to `https://fiordlandlinux.org/countme?age=N`, where N says only how long ago the system was installed: 1 within a week, 2 within a month, 3 within six months, 4 longer. It sends no ID, hostname, hardware, location or app details, and every system sends the same user agent, so one week's count can't be linked to the next or to you.

- The server stores one number per week and age, and nothing else. The [published totals](https://fiordlandlinux.org/stats.json) are those same numbers.
- So that one address can't inflate the count, the server accepts at most 5 counts per address per week. It holds addresses only in memory, as a keyed hash whose key changes every week, and never writes them anywhere.
- The live ISO is never counted, and neither are test virtual machines started with the `fiordland.countme=off` credential.
- `fiordland countme` shows exactly what will be sent. `sudo fiordland countme off` turns it off, and `sudo fiordland countme on` turns it back on.
- The number on the homepage is how many computers sent the count this week, or last week if that was more, because the count starts over every Monday. It counts computers, not people, and misses any computer that was off or offline all week. The team's test machines are left out.

It is the same idea as Fedora's countme.

## The website

`fiordlandlinux.org` sets no cookies and loads no scripts, fonts or images from other sites.

- Only ISO downloads are logged, to count them. The log keeps the time, the file and the response size. It drops your IP address, port and every request header, and it rotates after a few megabytes.
- The mirrors page asks which country you are in, using the country Cloudflare already attaches to the request, to suggest a nearby mirror. The answer is not stored.
- The site is served through Cloudflare, which handles the connection before it reaches Fiordland's server. Cloudflare's own [privacy policy](https://www.cloudflare.com/privacypolicy/) covers what it processes.

## The wiki

Reading the wiki needs no account. To edit, you create one with a username and password. Email is turned off, so the wiki never asks for or stores an email address.

- Edits, usernames and edit times are public, like on any wiki.
- MediaWiki keeps the technical details of recent edits for up to 90 days to fight spam and vandalism.
- The wiki sets cookies only to keep you signed in.
- To have your account renamed or your personal details removed, ask on the [Help desk](https://fiordlandlinux.org/wiki/Help_desk) or by email.

## Donations, Discord and GitHub

- Donations go through Stripe. Fiordland sees the amount and whatever you choose to enter there, and never sees your card details. See [Stripe's privacy policy](https://stripe.com/privacy).
- The Discord server and the GitHub organization are run on those services, under their privacy policies. Messages and issues you post there are visible to other members.

## Contact

Questions or removal requests: fiordlandlinux@gmail.com.
