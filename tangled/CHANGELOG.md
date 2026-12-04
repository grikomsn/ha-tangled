# Changelog

## 1.20.1

- First release, based on the Tangled knot v1.20.1 (`knot-server`, the Rust
  knot), built from source on Debian trixie.
- Built-in cloudflared 2026.11.2 (Cloudflare Tunnel, token mode).
- Options for the hostname, owner and admins, contact email, master key,
  admission and git object format.
- Generates and keeps the master key in the app's data folder unless you
  supply one.
- Admin commands (members, invite codes, bans, doctor) through the
  `hassio.app_stdin` action.
- Base images pinned by digest, and the knot source by tag and commit.
