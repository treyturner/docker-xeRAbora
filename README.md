# xeRAbora in Docker

Run the headless xeRAbora client on Linux with Docker. It serves the web UI and
receives RetroAchievements telemetry from a PlayStation 2 running OPL-RA.
Download the matching OPL-RA ELF from the
[upstream releases](https://github.com/hacan359/xerabora/releases).

## Docker Compose

Save this as `compose.yaml`. Linux host networking lets the client receive the
PS2's UDP discovery broadcasts. Run the container on the same LAN as the console.

```yaml
services:
  xerabora:
    image: ${XERABORA_IMAGE:-ghcr.io/treyturner/xerabora:latest}
    network_mode: host
    restart: unless-stopped
    environment:
      XERABORA_BIND: "127.0.0.1"
      XERABORA_UI_PORT: "18280"
      XERABORA_UDP_PORT: "18194"
      XERABORA_OBS_DIR: /obs
    volumes:
      - ./config:/config
      - ./obs:/obs
    healthcheck:
      test: ["CMD", "/usr/local/bin/healthcheck.sh"]
      interval: 30s
      timeout: 5s
      start_period: 10s
      retries: 3
```

Create the bind directories for the image's UID and GID, both `10001`.

```sh
sudo install -d -m 0700 -o 10001 -g 10001 ./config ./obs
docker compose up -d --wait
```

Open [the web UI](http://127.0.0.1:18280/) on the Docker host. Use **Settings**
to sign in and save your RetroAchievements Web API key. For a remote host,
forward the UI port over SSH and open the same address in your local browser.
xeRAbora allows settings changes from IPv4 loopback.

```sh
ssh -N -L 18280:127.0.0.1:18280 user@docker-host
```

On the PS2, run **RA: test PC connection** in OPL-RA. If the console
and server are on separate networks, set **RA client IP** in OPL to the
server's reachable LAN address and allow UDP port `18194` through the firewall.
[xeRAbora usage guide](https://github.com/hacan359/xerabora/blob/v2.3.0/docs/USAGE.md#console-behind-a-router)

## Docker CLI

```sh
sudo install -d -m 0700 -o 10001 -g 10001 ./config ./obs
docker run -d --name xerabora --network host --restart unless-stopped \
  --mount "type=bind,src=$PWD/config,dst=/config" \
  --mount "type=bind,src=$PWD/obs,dst=/obs" \
  --env XERABORA_OBS_DIR=/obs \
  ghcr.io/treyturner/xerabora:latest
```

The image includes the same HTTP healthcheck as the Compose example. To see
upstream CLI options, pass `--help` after the image name. Explicit arguments
run the upstream command directly and replace the service defaults.

## Configuration

| Variable | Default | Purpose |
| --- | --- | --- |
| `XERABORA_BIND` | `127.0.0.1` | IPv4 address for the web UI. Set `0.0.0.0` to make it available to devices on a trusted LAN. |
| `XERABORA_UI_PORT` | `18280` | HTTP port for the UI and healthcheck. |
| `XERABORA_UDP_PORT` | `18194` | UDP port for console discovery and telemetry. Keep the default for a standard OPL-RA setup. |
| `XERABORA_OBS_DIR` | Unset | Directory for OBS text files and `data.json`. Set it to a writable bind mount such as `/obs`. |
| `XERABORA_USER` | Unset | Optional RetroAchievements username for startup login. Omit it to use the saved login token. |
| `XERABORA_PASSWORD` | Unset | Password xeRAbora reads when logging in with `XERABORA_USER`. Signing in through the UI lets subsequent starts use the saved token. |

The service stays up when browsers disconnect and disables notification sounds.
Keep `./config` across upgrades to preserve the settings, login token, API key,
and logs.

## Bridge networking

With Docker's default NAT bridge, bind the UI to `0.0.0.0`, publish TCP
`18280` and UDP `18194`, and set **RA client IP** in OPL to the Docker
host's LAN IPv4 address.

With a routed IPv4 bridge, set **RA client IP** to the container's IPv4
address. In Compose, use `"0.0.0.0::18194/udp"` to publish the console port
on the container IP. Clients that route through a gateway need a route
to the bridge subnet via the Docker host's LAN IP.
[Docker routed mode](https://docs.docker.com/engine/network/port-publishing/#gateway-modes)

### RiptOPL with UDPFS

While UDPFS owns the network adapter, RiptOPL's RA connection test sends
an ARP request for the configured **RA companion IP** before it sends UDP.
An unanswered ARP request stops discovery, even with a valid PS2 subnet
mask and gateway. In a LAN capture, look for repeated ARP requests for
the container IP.
[RiptOPL UDPFS discovery code](https://github.com/NathanNeurotic/RiptOPL/blob/ea30ecdfb0382cf5627b246f02344b06282952fe/modules/network/udpfs_ministack/src/ministack_xchg.c#L92-L107)

If the Docker host shares the PS2's LAN and has IPv4 forwarding enabled,
add a temporary proxy ARP entry for the container's static IP on the
Docker host. The host answers ARP with its LAN MAC and forwards UDP to
the container. This example uses `192.0.2.10` for the PS2 and
`198.51.100.5` for the container.

```sh
ip -4 route get 192.0.2.10
sudo ip neigh add proxy 198.51.100.5 dev LAN_IF
```

On the Docker host, substitute your PS2 and container IPs. Replace `LAN_IF`
with the interface shown after `dev` in the first command. On the PS2,
set **RA companion IP** to the container IP and run **RA: test PC
connection** again. To remove the entry, rerun the second command with
`del` in place of `add`.

## Build locally

```sh
docker build --tag xerabora:local .
# Specify a release explicitly
docker build --build-arg UPSTREAM_REF=v2.3.0 --tag xerabora:local .
XERABORA_IMAGE=xerabora:local docker compose up -d --wait
```

`UPSTREAM_REF` defaults to the release tag in the Dockerfile. Supply
`--build-arg UPSTREAM_COMMIT=<full-commit-sha>` to require that tag to
resolve to the expected commit before fetching submodules and compiling.

Service mode uses the `--bind` flag introduced in xeRAbora v2.3.0. The
two-stage Alpine build compiles the release and its pinned rcheevos submodule. On Linux
amd64, Docker reported a 24 MB runtime image and a 466 MB build stage. The
runtime carries the stripped client, its licenses, libcurl, and the HTTP probe.

## Publishing and updates

- **Pull request** builds and smoke-tests Linux amd64 and arm64. Require the
  **Build and test** check for main. The service runs under UID 10001 with an
  anonymous volume and must write a nonempty log.
- **Check for upstream releases** runs daily. Run it manually with a blank
  version for the same check. A newer stable release opens a pin-only PR.
  The updater records its immutable request before waiting for checks and
  conditionally squash-merges the checked head. Failed checks leave the PR
  open. Keep the original request and pin commit when repairing a failed PR.
  An authorized agent using the owner account can request `@codex review`
  on the final head. A clean OpenAI App summary and matching receipt before
  merge, or an independent write-level approval, qualify that head for the
  same policy after checks and an exact squash. GitHub authenticates the
  App but cannot identify separate Codex tasks. The publisher only reads
  the review and never merges repairs.
- For a missed release, run the same check on main with a stable version such
  as `v2.9.0`. Versions at or below the current pin use the current wrapper
  and tests without altering main. A higher version follows the checked PR
  path even when explicitly selected.
- **Publish dev image** remains the main-push entry point. The shared workflow
  builds once, reads back each platform's upstream commit, verifies the version
  and runs the service tests. A separate job publishes the verified index to
  `ghcr.io/treyturner/xerabora` and `forgejo.treyturner.info/treyturner/xerabora`.
  Ordinary changes publish only the retained candidate and `<version>-dev`.
  An authorized release also receives `<version>` after parity. Only the
  currently designated stable upstream release may advance `latest` after
  every version tag agrees. Existing version tags with different bytes stop
  automatic publication.

Scheduled and manual checks look for unfinished releases in the public
Actions metadata. Only retained release handoffs can be resumed. The
isolated publisher verifies the original run, successful qualification,
request, receipt and shipment again under the same lock. It skips matching
tags and rechecks freshness before moving latest. No rebuild is needed.
Inspect job summaries for per-registry readbacks. A native rerun of only
the original delivery job remains available if discovery fails. Policy
blocks and ambiguous attempts need investigation. Never rebuild to fill a
missing mirror or retag a moving dev alias.
If the original evidence has expired or a version conflicts, investigate
before authorizing a new qualification or reissue.

GHCR uses the job's automatic token. Keep `FORGEJO_REGISTRY_TOKEN` with
package write access and set `FORGEJO_REGISTRY_USERNAME` if different from
the owner. The updater uses `XERABORA_RELEASE_TOKEN` with contents and
pull-request write access for branch creation and merge. Changes to
`update-check.yml`, `pending-delivery.py` or `update-release.sh` require a coordinated review of
their hashes in the pinned shared release policy.
