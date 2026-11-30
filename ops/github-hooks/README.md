# GitHub activity in Discord

`tools/github-hooks.py` receives GitHub webhooks at `https://fiordlandlinux.org/hooks/github` and posts each event to the Discord webhook in `/etc/fiordland/discord.env`. Every delivery is checked against the HMAC secret in `/etc/fiordland/github-hook.secret`, and delivery ids are remembered so redeliveries never post twice. Pushes list only commits that are new to the repository, so merging a pull request doesn't repeat its commits.

Install on the server:

    install -m 0755 tools/github-hooks.py /usr/local/bin/fiordland-github-hooks
    install -m 0644 ops/github-hooks/fiordland-github-hooks.service /etc/systemd/system/
    systemctl daemon-reload && systemctl enable --now fiordland-github-hooks

Add `caddy.snippet` to the `route` block of the fiordlandlinux.org site, before the catch-all `handle`, then `caddy validate` and reload.

Each repository has a webhook pointing at the URL above (content type JSON, the same secret) with these events: push, pull_request, pull_request_review, pull_request_review_comment, issues, issue_comment, commit_comment, create, delete, fork, star, release, public, repository, member, discussion, discussion_comment, workflow_run, gollum.
