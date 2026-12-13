# Headless image (`silberspatz:headless`)

Fedora base-atomic without a desktop: ssh, a rootless podman stack and nothing
else. Built from `headless.Containerfile`, published as `:headless`.

The services run as one podman pod, defined in Kubernetes YAML and started by
systemd through a Quadlet unit **at user scope** (`/etc/containers/systemd/users/`),
so everything runs as the login user, not as root.

## What runs

| container        | image                                  | listens (inside pod) | route |
| ---------------- | -------------------------------------- | -------------------- | ----- |
| traefik          | `docker.io/traefik:v3.6`               | `:80`, `:443`        | entrypoint for everything |
| vaultwarden      | `docker.io/vaultwarden/server:1.37.5`  | `127.0.0.1:8180`     | `pass.nichtsfrei.de` |
| ausgabenzettel   | `ghcr.io/nichtsfrei/ausgabenzettel:main` | `127.0.0.1:3000`   | `ausgaben.nichtsfrei.de` |

All three share one network namespace, so traefik reaches the backends over
loopback and the backends are unreachable from outside the pod.

TLS ends at traefik. `pass.nichtsfrei.de` is plain https, and
`ausgaben.nichtsfrei.de` additionally requires a **client certificate**, which
traefik verifies against the client CA and then hands the common name to the
backend in `X-Forwarded-Tls-Client-Cert-Info` — the backend itself speaks plain
http on loopback.

## Ports

The router in front of the machine owns the public ports and forwards

    public :80  ->  this host :8080  ->  container :80
    public :443 ->  this host :8443  ->  container :443

The host ports stay unprivileged (rootless podman cannot bind < 1024), while the
container binds 80/443. That split is not cosmetic: traefik v3 removed
`redirections.entryPoint.port`, so the port in the `Location:` header of the
https redirect is whatever the entrypoint listens on. With `:8443` inside the
container every redirect would advertise `https://pass.nichtsfrei.de:8443/`,
which only works if 8443 is reachable from outside as well.

## First setup on a machine

```bash
sudo bootc switch ghcr.io/nichtsfrei/silberspatz:headless
sudo stack-setup                 # dirs, owners, SELinux labels; acts on $SUDO_USER
sudo -iu <user>
stack-check                      # does traefik accept the configuration?
systemctl --user start stack.service
loginctl enable-linger           # start at boot (see the note below)
journalctl --user -fu stack-traefik
```

`/var/lib/systemd/linger` cannot ship in the image (`build_files/finalize`
wipes everything under `/var` except `cache`), so linger has to be enabled once
on the machine. Without it no user service starts after a reboot.

### TLS certificates

Traefik serves the wildcard certificate, from two
files in `/var/lib/traefik/tls` (never in git):

```
/var/lib/traefik/tls/fullchain.crt    the leaf first, then intermediate1.cer
/var/lib/traefik/tls/nichtsfrei.key   0600
```

Renewal is by hand: put the new pair in place, `stack-check`, restart. That
file expires on its own, so `stack-check` prints subject, remaining validity
and chain length, and fails on a key/certificate mismatch or an expired pair.

### client certificates for the ausgaben route

Traefik requires a client certificate for `ausgaben.nichtsfrei.de` and verifies
it against the CA in `/var/lib/traefik/tls/ausgabenzettel-ca.cer`; the backend only sees
`http://127.0.0.1:3000` plus the identity header. Connecting to that route
without a certificate fails during the handshake, and a certificate from any
other CA fails too (both verified).

## Storage

| where | what |
| ----- | ---- |
| podman volume `vaultwarden-data` | vaultwarden sqlite + attachments |
Everything the image owns lives in `/usr` and `/etc/traefik`; everything the
machine owns lives in `/var/lib` plus `/etc/ausgabenzettel`, which an upgrade
leaves alone.

| where | what |
| ----- | ---- |
| podman volume `vaultwarden-data` | vaultwarden sqlite + attachments |
| host `/etc/traefik` | traefik config, image-owned, `stack-setup` chowns |
| host `/etc/ausgabenzettel` | client CA (and whatever the backend used to need), never in git |
| host `/var/lib/traefik/tls` | served certificate + private key (0600, never in git) |
| host `/var/lib/ausgabenzettel` | backend data (git-backed uploads) |
| host `/var/lib/vaultwarden` | `admin-token`, 0700 directory (never in git) |

## After every bootc switch

The image brings the units and the config, four things live only on the machine:

```bash
sudo stack-setup                       # /etc/traefik is re-landed -> ownership resets
ls -l /var/lib/traefik/tls             # certificate + key are not in git
ls -l /var/lib/vaultwarden/admin-token # vaultwarden exits 12 without it
loginctl show-user $USER | grep Linger # yes, otherwise nothing starts at boot
systemctl --user list-unit-files 'ausgabenzettel*'
```

`stack-setup` again because the image re-lands its owned copies of
`/etc/traefik`, which resets ownership (and the SELinux labels).

`ausgabenzettel.service` / `ausgabenzettel-update.timer` shipped in older images
and are gone from this one, but `/etc` merging does not reliably delete them and
they may still be enabled. If one of them starts alongside the stack, two
processes write `/var/lib/ausgabenzettel`: disable them for good with
`systemctl --user disable --now ausgabenzettel.service
ausgabenzettel-update.timer`, and check
`~/.config/systemd/user/default.target.wants/` for leftovers.

Then reboot (or `systemctl --user daemon-reload && systemctl --user start
stack.service`; the quadlet unit is regenerated by the generator, see the note
in `stack.kube`) and confirm:

```bash
systemctl --user is-enabled stack.service     # enabled
systemctl --user status stack.service stack-traefik stack-vaultwarden
```

The units in `/etc/containers/systemd/users/` apply to *every* user with a
running user manager. Only one account should linger (`loginctl list-users`),
otherwise each of them starts a pod that wants host 8080/8443.

## Updates

`podman-auto-update.timer` (enabled for users by this image) checks the registries
daily and restarts the pod when an image changed. `AutoUpdate=registry` is set on
the pod, so that applies to all three containers:

- `traefik:v3.6` — patch releases arrive automatically, major jumps are a manual
  decision (v2 -> v3 was not boring).
- `ausgabenzettel:main` — tracks upstream `main`.
- `vaultwarden/server:1.37.5` — pinned deliberately: upgrades can run sqlite
  migrations against the password database, so bump it by hand, after a backup.

## Inspecting

```bash
systemctl --user status stack.service stack-traefik.service
journalctl --user -fu stack-traefik
podman pod ps ; podman ps --filter pod=stack
podman volume ls | grep vaultwarden-data
stack-check                       # config lint, no network, safe any time
```

## Traefik v3 notes (all verified against the v3.6 binary)

These cost enough time to write down:

- **A static config file wins over everything.** Once traefik finds
  `/etc/traefik/traefik.yaml`, environment variables *and* command line flags
  are ignored: `TRAEFIK_...` set in stack.yaml does nothing while that file
  exists, and so does `--entrypoints.web.address`. Everything traefik must know
  is in the file, which is why the private key lives under `/var/lib/traefik`
  rather than anywhere git can see.
- **One unknown key in the dynamic (routing) config kills the whole file**:
  `field not found, node: xyz`, and traefik keeps serving whatever it loaded
  before. Measured with a `optional:` inside `clientAuth`: routing, served
  certificate and client CA all disappeared together while https carried on
  answering from the old configuration. That is why `stack-check` asserts on
  behaviour (both routers loaded, every referenced file readable inside the
  container, certificate pair valid) instead of only grepping for errors.
- **`clientAuth` has no `optional` in v3.6.** The presence of
  `clientAuth.caFiles` is what makes a client certificate required; adding
  `optional: false` is rejected and takes the config file down with it.
- **`passTLSClientCert` is how the backend learns who connected.**
  `info.subject.commonName: true` sends percent-encoded
  `X-Forwarded-Tls-Client-Cert-Info: Subject="CN=hausi"`, and a client that
  sends that header itself has it overwritten. `pem: true` is the option that
  hands the whole client certificate to the backend — not needed here.
- **A certificate/key pair that does not match is not fatal, it is quiet.**
  traefik logs a single line
  (`unable to generate TLS certificate: tls: private key does not match public
  key`) and then serves its own `TRAEFIK DEFAULT CERT` for every host — https
  keeps working, every visitor just gets an untrusted certificate. Measured with
  a mismatched pair. `stack-check` compares the two public keys for this reason.
- `redirections.entryPoint.port` is gone, the redirect port comes from the
  entrypoint address (see the port section above).
