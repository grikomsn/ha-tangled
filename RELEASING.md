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

## Dependency updates (Renovate)

[Renovate](renovate.json) opens PRs on Monday mornings (UTC):

| PR | What it changes | What you do |
| --- | --- | --- |
| **GitHub Actions** | Action versions and commit SHAs | Nothing. It merges itself when CI passes. |
| **Tangled knot** | `KNOT_VERSION` and `KNOT_COMMIT` in the Dockerfile, and `version` in `config.yaml` | Read the knot's changes and [Upgrading knots and spindles](https://tangled.org/docs/upgrading/knots-and-spindles/) for new required settings, add a `## <new version>` CHANGELOG section, then merge. |
| **Rust, Debian, cloudflared and jq** | Dockerfile tags and digests | Bump `version` to the next revision (CI names it), add a CHANGELOG section, then merge. |

The knot is built from Tangled's source at the tag, and the build fails if
the tag no longer points at the pinned commit. Tangled publishes its own image
only on atcr.io, which needs a login to pull, so it can't be the base image.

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
