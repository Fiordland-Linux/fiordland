# Privacy

Fiordland collects as little as it can. The operating system sends no telemetry, the website has no analytics, trackers or ads, and nothing is sold or shared for marketing.

## The operating system

Fiordland has no usage statistics, crash reporting or hardware survey. An installed system only contacts servers for things you can see it doing:

- Package updates from `fiordlandlinux.org`, the Arch Linux and CachyOS mirrors, and Flathub when you use Flatpak apps.
- Kuaka, the update app, reads the Arch Linux news feed and the Fiordland release notes so it can warn you before an update that needs manual steps.
- tawaki updates your Flatpak apps alongside system packages when you run an update.
- Apps you install yourself (browsers, Steam, Discord and so on) follow their own privacy policies.

These requests carry what any download carries: your IP address and the file being fetched. Fiordland's own servers do not log them, apart from ISO downloads (see below).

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
