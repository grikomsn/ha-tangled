# Security policy

This repository packages a Tangled knot as a Home Assistant app. The knot
holds the signing keys for every repository on it and is reachable from the
internet, so please report security problems privately.

## What to report here

Problems in this repository's own code: the [Dockerfile](tangled/Dockerfile),
the wrapper scripts in [`tangled/rootfs/ha/`](tangled/rootfs/ha/), and the app
configuration. For example:

- The master key, the tunnel token or the admin secret leaking into logs, or
  readable by the `knot` user other than through its environment.
- Wrong file permissions in the app's data folder.
- A way to make the knot take a client address from `X-Forwarded-For` that
  cloudflared didn't add, or Cloudflare settings that expose more than the
  docs say.
- A way to run something other than the listed admin commands through the
  app's stdin.

Report them through
[GitHub private vulnerability reporting](https://github.com/grikomsn/ha-tangled/security/advisories/new).
Please don't open a public issue.

## What to report upstream

- The knot (`knot-server`) and tangled.org: email security@tangled.org, as
  [Tangled's readme](https://tangled.org/tangled.org/core) asks.
- cloudflared: <https://www.cloudflare.com/disclosure/>

## Supported versions

Only the latest release of the app gets fixes. It tracks the latest knot
release, so security fixes from upstream reach you through normal app updates.
