# Tangled Knot

This app runs a [Tangled](https://tangled.org) **knot**. Tangled is a code
collaboration platform built on the AT Protocol (atproto), the protocol behind
Bluesky. A knot is the git server: it stores your repositories and serves
git over HTTPS and SSH. The web interface, with issues, pull requests and
profiles, is tangled.org, which reads your repositories from your knot. You
sign in there with your existing atproto account (a Bluesky account works).

The knot is a single Rust program, `knot-server`, with no database: git is its
only store, plus a sealed key file. It is light enough to run next to Home
Assistant on a Home Assistant Green. Disk space runs out before memory does, so
keep an eye on it if you host large repositories.

The app can publish the knot over HTTPS without opening router ports, using a
built-in **Cloudflare Tunnel** on a domain or subdomain of your choice
(`knot.example.com`).

> This app is not made or supported by Tangled. Report problems with it here,
> not to Tangled.

## Before you start

- **A hostname you will keep.** The knot's identity is `did:web:<hostname>`,
  and every repository on it is tied to that identity. Changing the hostname
  later means starting a new knot. You need a domain whose DNS is on
  Cloudflare for the built-in tunnel.
- **The knot must be public.** tangled.org and the atproto relays connect to
  `https://<hostname>`. A knot that only your home network can reach doesn't
  work with tangled.org.
- **Your DID.** It identifies your account and starts with `did:plc:`. Look
  your handle up at <https://pds.ls>, or open
  `https://<your handle>/.well-known/atproto-did`. Sign in to tangled.org once
  with that account.
- **An SSH key on your account,** for pushing: add it on tangled.org under
  **Settings → Keys**.

## Install

1. In Home Assistant go to **Settings → Apps → Install app**, open the
   three-dot menu, choose **Repositories** and add
   `https://github.com/grikomsn/ha-tangled`.
2. Install **Tangled Knot**. Home Assistant downloads the prebuilt image
   (`ghcr.io/grikomsn/ha-tangled`, signed with Cosign).
3. Fill in the options below, then start the app and watch the **Log** tab.

## Options

| Option | Required | Description |
| --- | --- | --- |
| `hostname` | yes | Public name of the knot, for example `knot.example.com`. It becomes the knot's identity; see above. |
| `owner` | yes | Your DID (`did:plc:...`). The owner is the knot's first admin. Add the knot on tangled.org signed in as this account. |
| `admins` | | More DIDs that may manage members and moderate repositories. |
| `contact_email` | yes | Operator contact address. Tangled requires it, and the knot publishes it. |
| `master_key` | | The key that seals the knot's signing keys. Leave empty to have one generated; see [The master key](#the-master-key). |
| `admission` | | `closed` (default): only admins and the members you add can create repositories. `open`: any atproto account can. |
| `git_object_format` | | Hash for new repositories: `sha1` (default) or `sha256`. See below. |
| `log_level` | | `info` by default. |
| `cloudflare_tunnel_token` | | Turns on the built-in Cloudflare Tunnel. |
| `env_vars` | | Any other [knot setting](https://tangled.org/docs/reference/knot-config/) as a `KNOT_*` variable, applied last. |

**Homepage.** The knot serves a placeholder page at `https://<hostname>/`. To
turn it off, add `KNOT_HOMEPAGE_ENABLED` = `false` to `env_vars`.

**Git object format.** Tangled's default for new knots is SHA-256, but this app
defaults to SHA-1, as Tangled's own Docker setup does. SHA-256 repositories
can't push to or fetch from SHA-1 ones, which rules out mirroring to or from
GitHub, and some git tools don't support them yet. The setting only applies to
repositories created after you change it.

Network ports, under **Network** on the app page:

| Port | Default | What it is |
| --- | --- | --- |
| `2222/tcp` | `2222` | Git over SSH. See [Git over SSH](#git-over-ssh). Disable it if you only use HTTPS. |
| `5555/tcp` | disabled | Plain HTTP knot. Only needed if another proxy reaches the knot through the host. |

## Step 1: Cloudflare Tunnel

1. In the Cloudflare dashboard open **Zero Trust → Networks → Connectors
   (Tunnels) → Create a tunnel**, choose **Cloudflared**, and name it.
2. Copy the token from the install command (the long string after
   `--token`). Skip the install step; this app runs cloudflared itself.
3. Add a **published application** (public hostname) route:
   - Subdomain and domain: your knot's hostname, e.g. `knot` + `example.com`.
   - Service: `HTTP` and `localhost:5555`.
   Cloudflare creates the DNS record for you.
4. In the app, set `cloudflare_tunnel_token` to the token and `hostname` to
   the hostname from step 3, then (re)start the app. The log should show
   `Registered tunnel connection`.

Check that it works: `https://knot.example.com/xrpc/_health` should show the
knot's version.

Each tunnel token should be used by one running app only. If two apps run
with the same token, Cloudflare splits requests between them.

Cloudflare settings that break a knot on this hostname:

- **Cloudflare Access** in front of the hostname: tangled.org, relays and git
  can't log in to Access. Don't put Access in front of the knot.
- **Bot Fight Mode** or WAF challenges: tangled.org and relays can't solve
  challenges. Skip the knot hostname in those rules.
- **WebSockets** must stay enabled (they are by default). Relays follow the
  knot's event stream over a WebSocket.
- **Upload size:** Cloudflare's Free and Pro plans refuse request bodies over
  100 MB. Large pushes and Git LFS uploads over HTTPS fail; use SSH for those.

### Using the Cloudflared app instead

If you already run the community **Cloudflared** app for Home Assistant, you
can leave `cloudflare_tunnel_token` empty and add an entry to its
`additional_hosts`:

```yaml
- hostname: knot.example.com
  service: http://homeassistant:5555
```

For that, enable this app's `5555/tcp` port under **Network**. This also opens
the knot over plain HTTP on your LAN at that port. The knot then sees the
Cloudflared app's address instead of each client's, so everyone shares one
rate limit, unless you add that address to `KNOT_XRPC_TRUSTED_PROXIES` in
`env_vars` (the app sets it to `127.0.0.1,::1` for the built-in tunnel).

The same works with any other reverse proxy that terminates TLS for the
hostname and forwards to port 5555, with WebSockets allowed.

## Step 2: Add the knot on tangled.org

1. Sign in to <https://tangled.org> with the account whose DID is `owner`.
2. Go to **Settings → Knots**, add your hostname, and wait until it shows
   as verified.
3. Create a repository and pick your knot for it.

## Git over SSH

The knot has its own SSH server on port 2222. It needs no accounts on Home
Assistant: it recognises you by the SSH keys you publish on your atproto
account (tangled.org, **Settings → Keys**). New keys can take up to an hour to
be picked up.

tangled.org shows clone addresses like `git@knot.example.com:alice.example.com/project`,
which assume port 22. Add a block for your knot to `~/.ssh/config`, choosing
one of the ways in below. The addresses from tangled.org then work as shown.

**On your home network,** through the app's port 2222:

```text
Host knot.example.com
  HostName homeassistant.local
  Port 2222
  User git
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

**From anywhere, through Cloudflare Tunnel.** A Cloudflare Tunnel carries
SSH only when the client also runs `cloudflared`:

1. In the same tunnel, add a second published application route with its own
   hostname, e.g. `knot-ssh.example.com`, and service `SSH` and
   `localhost:2222`. (One hostname can only carry one kind of service, so it
   can't be the knot's hostname.)
2. On each computer that pushes, install
   [cloudflared](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/downloads/)
   and use:

   ```text
   Host knot.example.com
     HostName knot-ssh.example.com
     User git
     IdentitiesOnly yes
     IdentityFile ~/.ssh/id_ed25519
     ProxyCommand cloudflared access ssh --hostname %h
   ```

**With a router port forward,** you can also forward a port to Home
Assistant's port 2222. The knot's hostname points at Cloudflare, so you'd use
a separate DNS-only name for your home address as the `HostName` above. This
opens a port on your router, which the tunnel is meant to avoid.

## Git over HTTPS

Anyone can clone and fetch public repositories over HTTPS, with no setup:

```sh
git clone https://knot.example.com/alice.example.com/project
```

The knot also accepts pushes over HTTPS, but only with an atproto service-auth
token from a git credential helper, and Tangled doesn't ship such a helper
yet. Push over SSH for now.

## Admin commands

The app runs knot admin commands sent to it with the **`hassio.app_stdin`**
action, and prints their output in the **Log** tab. Only Home Assistant
administrators may use the action. Try it in **Settings → Developer tools →
Actions**, in YAML mode:

```yaml
action: hassio.app_stdin
data:
  app: abcd1234_tangled  # the app's slug
  input: member add did:plc:abcdefghijklmnopqrstuvwx
```

The slug is the part of the app page's address just before `/info`. On a Home
Assistant release older than the one that renamed add-ons to apps, the
action is `hassio.addon_stdin` and the key is `addon:` instead of `app:`.

| Input | Does |
| --- | --- |
| `invite` | Prints an invite code. Someone opens `https://<hostname>/invite/<code>` to become a member. Codes work once, expire after two days, and are lost when the app restarts. |
| `member add <did>` | Lets an account create repositories while `admission` is `closed`. |
| `member remove <did>` | Takes that back. |
| `ban <did>` | Blocks an account from the knot. |
| `unban <did>` | Unblocks it. |
| `doctor` | Checks that relays and tangled.org can reach the knot. |
| `help` | Lists these. |

The admin commands go to the knot's public address, `https://<hostname>`, so
they only work once the tunnel works. Anything else sent to the app is
refused; nothing is run by a shell.

Repository collaborators are managed on tangled.org, in each repository's
settings.

## The master key

The knot keeps the signing keys of the knot and of every repository in a
sealed file, encrypted with a master key. Without the master key the sealed
file is useless, and the knot loses control of its repositories' identities.

- **If you leave `master_key` empty,** the app generates one at first start
  and keeps it in its data folder, readable by root only. Home Assistant
  backups of this app include it, so set a backup password and keep a backup
  somewhere other than the Home Assistant box.
- **If you prefer to hold the key yourself,** set `master_key` before the
  first start to a key you generate, for example with
  `openssl rand -base64 32`, and store it in your password manager.

Once the knot has sealed its keys, the master key can't change: the app
refuses to start with a `master_key` that differs from the one it saved.

## Backups and updates

- Home Assistant backups include this app's data folder: the repositories
  (git is the knot's only database), LFS objects, the sealed keys, the SSH
  host key and the generated master key. The app is stopped briefly while it
  is backed up (`backup: cold`), so no push is half-copied.
- The data folder holds the keys that sign for your repositories. Treat
  backups that include this app as sensitive, and set a backup password.
- The app version follows the knot release it is built on, with a fourth
  number for packaging-only changes (`1.20.1.1`). Updates download a new
  prebuilt image. Release notes:
  <https://github.com/grikomsn/ha-tangled/releases>.

## Troubleshooting

- **App stops right after start:** the log says which option is missing or
  wrong.
- **tangled.org can't verify the knot:** open
  `https://<hostname>/xrpc/_health` and `https://<hostname>/.well-known/did.json`
  in a browser; both must load without a Cloudflare challenge or login. Check
  that `owner` is the DID of the account you're signed in with. The `doctor`
  admin command checks the rest.
- **A push is refused because of your SSH key:** add the key on tangled.org
  under **Settings → Keys**, then wait up to an hour. If your SSH agent offers
  many keys, keep `IdentitiesOnly yes` in your SSH config.
- **`Permission denied` on push to a new repository:** with `admission`
  `closed`, only admins and members can create repositories. Add the account
  with `member add`, or send it an `invite`.
- **Everyone is rate-limited together:** happens behind a proxy that isn't
  the built-in tunnel; see [Using the Cloudflared app instead](#using-the-cloudflared-app-instead).
- **Logs:** set `log_level` to `debug` for more detail from the knot.
