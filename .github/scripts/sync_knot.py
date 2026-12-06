"""Move the app to the newest Tangled knot release it can safely take.

Run by .github/workflows/sync-knot.yaml (see RELEASING.md). Standard
library only. It:

  1. lists the stable `vX.Y.Z` tags in Tangled's monorepo (the knot is built
     from source, so there is no image to wait for) and resolves each
     annotated tag to its commit;
  2. picks the newest tag above the one pinned in the Dockerfile;
  3. rewrites `KNOT_VERSION` and `KNOT_COMMIT`, `version` in config.yaml, the
     version in README.md and a new CHANGELOG section;
  4. decides whether a person has to look first: a major bump, or a change
     between the two tags in what the packaging leans on (the workspace's
     `rust-version`, the `knot-server` package, the `KNOT_*` settings the
     knot reads, its admin command line, or Tangled's own knot image).

Outputs (to $GITHUB_OUTPUT when set): `version` (empty when already
current), `review` (true/false). The pull request body goes to --body-file.
"""

from __future__ import annotations

import argparse
import atexit
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

UPSTREAM = "https://tangled.org/did:plc:j5hmlfdrwkvtxm7cjmu7j2is"
UPSTREAM_WEB = "https://tangled.org/tangled.org/core"
APP = "tangled"
DOCKERFILE = Path(f"{APP}/Dockerfile")
CONFIG = Path(f"{APP}/config.yaml")
CHANGELOG = Path(f"{APP}/CHANGELOG.md")
README = Path("README.md")

PIN_VERSION_RE = re.compile(r"^ARG KNOT_VERSION=v(?P<version>\d+\.\d+\.\d+)$", re.M)
PIN_COMMIT_RE = re.compile(r"^ARG KNOT_COMMIT=(?P<commit>[0-9a-f]{40})$", re.M)
VERSION_RE = re.compile(r'^version: "[^"]*"$', re.M)
README_RE = re.compile(r"(\| Tangled knot v)\d+\.\d+\.\d+( \()")
REF_RE = re.compile(r"^refs/tags/v(?P<version>\d+\.\d+\.\d+)(?P<peeled>\^\{\})?$")

# What the Dockerfile, run.sh and commands.sh lean on upstream. Both tags are
# shallow-fetched, and only these paths and settings are read from them.
RUST_VERSION_RE = re.compile(r'^rust-version = "(?P<version>[^"]+)"', re.M)
PACKAGE_NAME_RE = re.compile(r'^name = "(?P<name>[^"]+)"', re.M)
CONFIG_ENV_RE = re.compile(r'env = "(?P<name>KNOT_[A-Z0-9_]+)"')
ENUM_RE = re.compile(r"enum\s+\w*Command\w*\s*\{")
IMAGE_LINE_RE = re.compile(r"^(?P<key>ENTRYPOINT|CMD|EXPOSE)\b.*$", re.M)

ROOT_MANIFEST = "Cargo.toml"
KNOT_SERVER_MANIFEST = "knot2/crates/knot-server/Cargo.toml"
KNOT_CONFIG = "knot2/crates/knot-config/src/lib.rs"
KNOT_CLI = (
    "knot2/crates/knot-server/src/main.rs",
    "knot2/crates/knot-server/src/admin.rs",
)
KNOT_IMAGE = "knot2/Containerfile"


class GitError(RuntimeError):
    pass


def key(version: str) -> tuple[int, ...]:
    return tuple(int(p) for p in version.split("."))


def git(*args: str, cwd: Path | None = None) -> str:
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "true"}
    result = subprocess.run(
        ["git", *args], cwd=cwd, capture_output=True, text=True, env=env, check=False
    )
    if result.returncode != 0:
        raise GitError(result.stderr.strip() or f"git {args[0]} failed")
    return result.stdout


def tags() -> dict[str, str]:
    """Stable `vX.Y.Z` tags and the commit each one points at."""
    found: dict[str, str] = {}
    peeled: dict[str, str] = {}
    for line in git("ls-remote", "--tags", UPSTREAM).splitlines():
        sha, ref = line.split("\t", 1)
        match = REF_RE.match(ref)
        if match is None:
            continue
        if match.group("peeled"):
            peeled[match.group("version")] = sha
        else:
            found[match.group("version")] = sha
    return {version: peeled.get(version, sha) for version, sha in found.items()}


def release_page(version: str) -> str:
    return f"{UPSTREAM_WEB}/tags/v{version}"


class Source:
    """A shallow fetch of two tags, enough to read and diff their trees."""

    def __init__(self, versions: list[str]) -> None:
        self.directory = Path(tempfile.mkdtemp(prefix="knot-sync-"))
        atexit.register(shutil.rmtree, self.directory, True)
        git("init", "--quiet", str(self.directory))
        git("remote", "add", "origin", UPSTREAM, cwd=self.directory)
        git(
            "fetch", "--quiet", "--depth", "1", "origin",
            *[arg for version in versions for arg in ("tag", f"v{version}")],
            cwd=self.directory,
        )

    def read(self, version: str, path: str) -> str | None:
        try:
            return git("show", f"v{version}:{path}", cwd=self.directory)
        except GitError:
            return None

    def image_config(self, version: str) -> dict[str, str] | None:
        body = self.read(version, KNOT_IMAGE)
        if body is None:
            return None
        return {
            match.group("key"): match.group(0).split(None, 1)[1].strip()
            for match in IMAGE_LINE_RE.finditer(body)
        }

    def config_envs(self, version: str) -> set[str] | None:
        body = self.read(version, KNOT_CONFIG)
        if body is None:
            return None
        return set(CONFIG_ENV_RE.findall(body))

    def cli_words(self, version: str) -> set[str] | None:
        words: set[str] = set()
        for path in KNOT_CLI:
            body = self.read(version, path)
            if body is None:
                return None
            for match in ENUM_RE.finditer(body):
                depth, index = 1, match.end()
                while index < len(body) and depth:
                    if body[index] == "{":
                        depth += 1
                    elif body[index] == "}":
                        depth -= 1
                    index += 1
                for line in body[match.end():index - 1].splitlines():
                    variant = re.match(r"\s+([A-Z][A-Za-z0-9]*)\b", line)
                    if variant:
                        name = re.sub(r"(?<!^)(?=[A-Z])", "-", variant.group(1)).lower()
                        words.add(name)
        return words


def review_reasons(source: Source, old: str, target: str) -> list[str]:
    reasons = []
    if key(target)[0] != key(old)[0]:
        reasons.append(
            f"v{old} → v{target} is a major release: read the release notes for "
            "breaking changes."
        )

    old_manifest, new_manifest = source.read(old, ROOT_MANIFEST), source.read(target, ROOT_MANIFEST)
    if old_manifest is None or new_manifest is None:
        reasons.append(f"`{ROOT_MANIFEST}` could not be read at both tags.")
    else:
        old_rust = RUST_VERSION_RE.search(old_manifest)
        new_rust = RUST_VERSION_RE.search(new_manifest)
        if old_rust is None or new_rust is None:
            reasons.append(f"`{ROOT_MANIFEST}` no longer names a `rust-version`.")
        elif old_rust.group("version") != new_rust.group("version"):
            reasons.append(
                f"The workspace's `rust-version` went from {old_rust.group('version')} to "
                f"{new_rust.group('version')}: check that the pinned Rust image still "
                "meets it."
            )

    old_package = source.read(old, KNOT_SERVER_MANIFEST)
    new_package = source.read(target, KNOT_SERVER_MANIFEST)
    if old_package is None or new_package is None:
        reasons.append(
            f"`{KNOT_SERVER_MANIFEST}` is missing: the Dockerfile builds "
            "`--package knot-server` and installs `/usr/bin/knot-server`."
        )
    else:
        old_name = PACKAGE_NAME_RE.search(old_package)
        new_name = PACKAGE_NAME_RE.search(new_package)
        if old_name is None or new_name is None or old_name.group("name") != new_name.group("name"):
            reasons.append(
                "The `knot-server` package changed its name: the Dockerfile builds "
                "`--package knot-server` and installs `/usr/bin/knot-server`."
            )

    old_envs, new_envs = source.config_envs(old), source.config_envs(target)
    if old_envs is None or new_envs is None:
        reasons.append(f"`{KNOT_CONFIG}` could not be read at both tags.")
    else:
        added, removed = sorted(new_envs - old_envs), sorted(old_envs - new_envs)
        if added or removed:
            changes = []
            if added:
                changes.append("added " + ", ".join(f"`{name}`" for name in added[:5]))
            if removed:
                changes.append("removed " + ", ".join(f"`{name}`" for name in removed[:5]))
            reasons.append(
                "The `KNOT_*` settings the knot reads changed ("
                + "; ".join(changes)
                + "): check whether run.sh has to set or stop setting them."
            )

    old_cli, new_cli = source.cli_words(old), source.cli_words(target)
    if old_cli is None or new_cli is None:
        reasons.append("The knot's command line could not be read at both tags.")
    else:
        added, removed = sorted(new_cli - old_cli), sorted(old_cli - new_cli)
        if added or removed:
            changes = []
            if added:
                changes.append("added " + ", ".join(f"`{name}`" for name in added[:5]))
            if removed:
                changes.append("removed " + ", ".join(f"`{name}`" for name in removed[:5]))
            reasons.append(
                "The knot's command line changed ("
                + "; ".join(changes)
                + "): commands.sh runs `knot admin ...` and `knot doctor`, and "
                "run.sh starts the knot with no arguments."
            )

    old_image, new_image = source.image_config(old), source.image_config(target)
    if old_image is None or new_image is None:
        reasons.append(f"`{KNOT_IMAGE}` could not be read at both tags.")
    else:
        for name in ("ENTRYPOINT", "CMD", "EXPOSE"):
            if old_image.get(name) != new_image.get(name):
                reasons.append(
                    f"Tangled's own knot image changed its `{name}`: "
                    f"`{old_image.get(name)}` → `{new_image.get(name)}`. The app runs "
                    "`/usr/bin/knot-server` with no arguments and exposes 5555 and 2222: "
                    "check it still starts and listens the same way."
                )
    return reasons


def write_output(**values: str) -> None:
    for name, value in values.items():
        print(f"{name}={value}")
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as out:
            for name, value in values.items():
                out.write(f"{name}={value}\n")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--body-file", default="sync-body.md")
    args = parser.parse_args()

    dockerfile = DOCKERFILE.read_text()
    pinned = PIN_VERSION_RE.search(dockerfile)
    commit = PIN_COMMIT_RE.search(dockerfile)
    if pinned is None or commit is None:
        print(
            f"::error file={DOCKERFILE}::No `ARG KNOT_VERSION=v<x.y.z>` and "
            "`ARG KNOT_COMMIT=<sha>` pair."
        )
        return 1
    tag = pinned.group("version")

    releases = tags()
    if tag not in releases:
        print(f"::warning::Tangled has no stable tag v{tag} any more.")
    elif releases[tag] != commit.group("commit"):
        print(
            f"::warning::v{tag} now points at {releases[tag]}, not the pinned "
            f"{commit.group('commit')}; the build will fail until the pin is fixed."
        )

    newer = sorted((v for v in releases if key(v) > key(tag)), key=key)
    if not newer:
        print(f"Tangled knot v{tag} is the newest stable tag.")
        write_output(version="", review="false")
        return 0

    target = newer[-1]
    target_commit = releases[target]
    print(f"v{tag} → v{target} ({target_commit}).")

    reasons = []
    try:
        source = Source([tag, target])
    except GitError as err:
        print(f"::warning::Could not fetch both tags to compare: {err}")
        reasons.append(
            f"The two tags could not be compared (`{err}`), so check what changed "
            "between them by hand."
        )
    else:
        reasons = review_reasons(source, tag, target)

    # Rewrite the files.
    dockerfile = PIN_VERSION_RE.sub(f"ARG KNOT_VERSION=v{target}", dockerfile, count=1)
    DOCKERFILE.write_text(
        PIN_COMMIT_RE.sub(f"ARG KNOT_COMMIT={target_commit}", dockerfile, count=1)
    )
    CONFIG.write_text(VERSION_RE.sub(f'version: "{target}"', CONFIG.read_text(), count=1))
    README.write_text(README_RE.sub(rf"\g<1>{target}\g<2>", README.read_text(), count=1))

    shipped = [v for v in newer if key(v) <= key(target)]
    links = ", ".join(f"[v{v}]({release_page(v)})" for v in shipped)
    section = (
        f"## {target}\n\n"
        f"- Tangled knot v{target} (`knot-server`), built from source on Debian "
        f"trixie. Release notes: {links}.\n"
    )
    changelog = CHANGELOG.read_text()
    if not re.search(rf"^## {re.escape(target)}\s*$", changelog, re.M):
        head, sep, rest = changelog.partition("\n## ")
        changelog = (
            f"{head.rstrip()}\n\n{section}\n{sep.lstrip()}{rest}"
            if sep
            else f"{changelog.rstrip()}\n\n{section}"
        )
        CHANGELOG.write_text(changelog)

    body = [
        f"Tangled knot v{tag} → **v{target}** (`KNOT_COMMIT` `{target_commit}`).",
        "",
        "Release notes: " + links,
        "",
    ]
    if reasons:
        body += ["### Needs a look before merging", ""] + [f"- {reason}" for reason in reasons]
        body += [
            "",
            "See RELEASING.md for what the packaging depends on. Merge by hand once checked.",
        ]
    else:
        body += [
            "The workspace's `rust-version`, the `knot-server` package, the `KNOT_*` "
            "settings the knot reads, its admin command line and Tangled's own knot "
            "image are unchanged, so this merges itself once CI (both builds and the "
            "smoke test) passes.",
        ]
    run = os.environ.get("GITHUB_RUN_ID")
    if run:
        repo = f"{os.environ['GITHUB_SERVER_URL']}/{os.environ['GITHUB_REPOSITORY']}"
        body += ["", f"_Opened by the [Sync Tangled knot]({repo}/actions/runs/{run}) workflow._"]
    Path(args.body_file).write_text("\n".join(body) + "\n")

    write_output(version=target, review="true" if reasons else "false")
    return 0


if __name__ == "__main__":
    sys.exit(main())
