<img src="assets/icon.svg" width="64" height="64" alt="">

# ha-tangled

A Home Assistant app repository for self-hosting a
**[Tangled](https://tangled.org) knot** on Home Assistant OS. A knot is the
git server behind Tangled, the code collaboration platform built on the AT
Protocol (atproto): your repositories live on your own box, and tangled.org
shows them, with issues and pull requests, next to everyone else's. The app
has an optional:

- **Cloudflare Tunnel** to serve the knot on your own domain or subdomain,
  without opening router ports.

## Install

[![Add repository to Home Assistant](https://my.home-assistant.io/badges/supervisor_add_addon_repository.svg)](https://my.home-assistant.io/redirect/supervisor_add_addon_repository/?repository_url=https%3A%2F%2Fgithub.com%2Fgrikomsn%2Fha-tangled)

Or add `https://github.com/grikomsn/ha-tangled` under **Settings → Apps →
Install app → ⋮ → Repositories**, then install **Tangled Knot**.

## Apps

| App | Description |
| --- | --- |
| [Tangled Knot](tangled/) | Tangled knot v1.20.2 (`knot-server`) with built-in cloudflared. [Docs](tangled/DOCS.md) |

## How it fits together

```text
tangled.org, relays, git ─HTTPS─> Cloudflare edge ──tunnel──> cloudflared ──> knot-server :5555 ─┐
git over SSH (home network, or cloudflared access) ──────────────────────────> knot-server :2222 ─┴─> repos and keys in /data
                                                                               (all inside one app container)
```

Tangled publishes its knot image only on atcr.io, which needs a login to pull,
so the app's Dockerfile builds `knot-server` from Tangled's source at a pinned
tag and commit, the same way as Tangled's own
[knot-docker](https://tangled.org/tangled.org/knot-docker) image. It adds the
`cloudflared` and `jq` binaries from their official images, and runs the knot
through [`run.sh`](tangled/rootfs/ha/run.sh), which turns the app's options
into the knot's `KNOT_*` environment variables, keeps the master key that
seals the knot's signing keys, and drops to an unprivileged `knot` user.
Admin tasks such as adding members and making invite codes run through Home
Assistant's `hassio.app_stdin` action ([`commands.sh`](tangled/rootfs/ha/commands.sh)).

There is no Tailscale option, unlike this repository's siblings: a knot has to
be reachable from the public internet anyway, because tangled.org and the
atproto relays connect to it at `https://<hostname>`.

## Releases

Versions follow the knot (`v1.20.1` becomes `1.20.1`), with a fourth number
for packaging-only changes (`1.20.1.1`). Each release publishes Cosign-signed
`amd64`/`aarch64` images to `ghcr.io/grikomsn/ha-tangled` and a
[GitHub release](https://github.com/grikomsn/ha-tangled/releases).
Dependencies, including the knot's source tag, are kept current by the
[Sync Tangled knot](.github/workflows/sync-knot.yaml) workflow and Renovate.
See [RELEASING.md](RELEASING.md).

## License and trademarks

The packaging in this repository (Dockerfile, scripts, configuration and docs)
is [MIT licensed](LICENSE). The image it builds contains the Tangled knot (MIT,
source at <https://tangled.org/tangled.org/core>) and the Debian components
it runs on, plus cloudflared (Apache-2.0) and jq (MIT). The app's icon is its
own and doesn't use Tangled's brand assets.

This is an unofficial community project. It is not affiliated with or endorsed
by Tangled Labs Oy, Cloudflare, Inc. or the Home Assistant project. "Tangled"
is a trademark of Tangled Labs Oy.

Security issues: see [SECURITY.md](SECURITY.md).
