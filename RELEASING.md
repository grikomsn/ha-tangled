# Releasing

Home Assistant decides everything from `version` in
[`tangled/config.yaml`](tangled/config.yaml): the version users see,
the image tag the Supervisor pulls, and whether an update is offered.

## Version scheme

```text
<knot tag without the v>[.<revision>]
1.20.1      knot v1.20.1
1.20.1.1    same knot, first packaging change (scripts, Rust, Debian, cloudflared, jq, options)
1.20.2      next knot release (revision resets)
```

Don't use a suffix like `1.20.1-1`: the Supervisor compares versions with
[AwesomeVersion](https://github.com/ludeeus/awesomeversion), which reads `-1`
as a pre-release, so `1.20.1-1` sorts *below* `1.20.1` and users never see the
update. The four-part form sorts correctly (checked with awesomeversion
25.8.0, the version the Supervisor pins).

## What CI enforces

`Version and changelog` in [CI](.github/workflows/ci.yaml) runs
[`check_version.py`](.github/scripts/check_version.py) on every pull request:

- `version` is `KNOT_VERSION` from the Dockerfile (without the `v`),
  optionally plus `.<revision>`.
- `tangled/CHANGELOG.md` has a `## <version>` section.
- If the Dockerfile instructions, `rootfs/`, or the options in `config.yaml`
  changed, `version` must be higher than on `main`. The error message names
  the version to use. Edits to comments, docs, translations and the `image`
  key don't need a bump.

Both builds (amd64 and aarch64, each on a native runner, since the knot is
compiled from source) then run the [smoke test](.github/scripts/smoke_test.sh),
which starts the image the way the Supervisor does and checks that the knot
answers with the configured identity, runs as the `knot` user, keeps its keys
across a restart, refuses a master key that doesn't match, and that bad
options stop it with a clear message.

## Tangled knot updates (Sync Tangled knot)

The [Sync Tangled knot workflow](.github/workflows/sync-knot.yaml) runs every
two hours (or from the Actions tab) and keeps one pull request, `Tangled knot
<version>`, on the `sync/knot` branch. Its
[script](.github/scripts/sync_knot.py):

1. Takes the newest stable `vX.Y.Z` tag in Tangled's monorepo and resolves the
   commit it points at. The knot is built from source, so there is no image to
   wait for; alpha tags are ignored.
2. Updates `KNOT_VERSION` and `KNOT_COMMIT` in the Dockerfile, `version` in
   `config.yaml`, the version in `README.md`, and adds a CHANGELOG section
   linking each knot tag it covers.
3. Turns on auto-merge, so it merges once CI (both builds and the smoke test)
   passes and the Release workflow publishes it. It labels the PR
   **needs-review** and leaves it for you instead when the bump is a major
   one, or something the packaging leans on changed between the two tags: the
   workspace's `rust-version`, the `knot-server` package, the `KNOT_*`
   settings the knot reads, its admin command line, or Tangled's own knot
   image. The PR says which. Check those against `run.sh`, `commands.sh` and
   the Dockerfile (see below), then merge.

If a newer tag comes out while the PR is open, the next run moves the same PR
forward; the Supervisor only cares that the version goes up.

It needs the `KNOT_SYNC_TOKEN` secret: a fine-grained token for this
repository with Contents and Pull requests set to read and write. A pull
request or merge made with the workflow's own `GITHUB_TOKEN` would start
neither CI nor the Release workflow. When the token expires, the workflow
fails at checkout; create a new one and replace the secret. Auto-merge waits
for the checks that the `main` ruleset requires (`lint`, `Version and
changelog` and the `build` jobs).

The knot is built from Tangled's source at the tag, and the build fails if
the tag no longer points at the pinned commit. Tangled publishes its own image
only on atcr.io, which needs a login to pull, so it can't be the base image.

## Other dependency updates (Renovate)

[Renovate](renovate.json) opens PRs on Monday mornings (UTC):

| PR | What it changes | What you do |
| --- | --- | --- |
| **GitHub Actions** | Action versions and commit SHAs | Nothing. It merges itself when CI passes. |
| **Rust, Debian, cloudflared and jq** | Dockerfile tags and digests | Bump `version` to the next revision (CI names it), add a CHANGELOG section, then merge. |

Renovate no longer updates the knot: the sync workflow does that and writes
the CHANGELOG. The packaging leans on a few things in the knot that a tag
could change. For a **needs-review** sync PR, look for them in its release
notes and in
[Upgrading knots and spindles](https://tangled.org/docs/upgrading/knots-and-spindles/):

- **The build.** The Dockerfile removes `rust-toolchain.toml` so the pinned
  Rust image builds the knot, runs `cargo build --locked --release --package
  knot-server`, and installs `/usr/bin/knot-server`. The workspace's
  `rust-version` must not exceed the image's Rust.
- **The `KNOT_*` settings.** `run.sh` turns the app options into the knot's
  environment variables (hostname, admins, contact email, paths, listen
  addresses, master key, trusted proxy) and passes the rest through
  `env_vars`. A renamed or newly required setting needs a line there.
- **The admin command line.** `commands.sh` runs `knot admin
  create-invite-code`, `knot admin member add|remove`, `knot admin user
  ban|unban` and `knot doctor`, as the knot user. Renamed commands need the
  same change there.
- **Ports and the master key.** The knot listens on 5555 (HTTP, with
  `/xrpc/_health` as the watchdog) and 2222 (SSH), and `KNOT_MASTER_KEY` with
  `KNOT_MASTER_KEY_ENV` seals `secrets/sealed-keys`. The app refuses to start
  if the key doesn't match.

## Publishing

Merging to `main` runs the [Release workflow](.github/workflows/release.yaml)
when `version` has no `v<version>` tag yet. It:

1. Builds `amd64` and `aarch64` images natively with Home Assistant's
   [builder actions](https://github.com/home-assistant/builder) and pushes
   `ghcr.io/grikomsn/{amd64,aarch64}-ha-tangled:<version>`.
2. Publishes the multi-arch image `ghcr.io/grikomsn/ha-tangled:<version>`
   (and `latest`). Every image is signed with Cosign (keyless, GitHub OIDC).
3. Creates the `v<version>` tag and a GitHub release with the CHANGELOG section.

Tags are never overwritten: if a version is already published, the build is
skipped.

The Supervisor downloads images anonymously, so the
`ghcr.io/grikomsn/ha-tangled` package must be public (GitHub → package
settings → Change visibility), and so must this repository for Home Assistant
to add it.

Because `image:` is set in `config.yaml`, there is a window of a few minutes
between the merge and the end of the build where a Supervisor may already
offer the update but can't download it yet. Merge only when CI is green, so
that the release build doesn't fail.

To check a published image's signature (needs Cosign 3 or later; the builder
signs with Cosign 3, and Cosign 2 reports "no signatures found"):

```sh
cosign verify ghcr.io/grikomsn/ha-tangled:<version> \
  --certificate-identity-regexp '^https://github\.com/grikomsn/ha-tangled/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```
