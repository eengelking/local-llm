# local-llm

`strata.sh` runs a [Strata](https://github.com/niko1221/strata) local LLM server in a rootless podman container, so other tools and machines can use a model running on your own GPU.

It was written for and tried on Bazzite with an NVIDIA RTX 4070. Nothing in it requires Bazzite, and it should work on other Linux distributions that meet the requirements below. See [Other distributions](#other-distributions) for what may differ.

## Requirements

- Linux with podman at `/usr/bin/podman` (set `PODMAN` to use another)
- An NVIDIA GPU, driver 580 or newer, and the NVIDIA Container Toolkit set up so podman can use `--device nvidia.com/gpu=all`
- `openssl` to generate the API key
- `curl` and `jq` for `update`
- `ip` (from iproute2) so `env` can find this machine's address
- `firewalld`, only for `expose` and `unexpose`
- Tens of GB of free disk space for the model

macOS, Windows, AMD and Intel GPUs, and Docker aren't supported by the script.

## Other distributions

Only Bazzite has been tried. These are the places another distribution is likely to differ.

**GPU access.** The script passes the GPU to podman as `nvidia.com/gpu=all`, which needs a CDI specification. If `up` says the device can't be resolved, install the NVIDIA Container Toolkit and generate one:

```sh
sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
nvidia-ctk cdi list   # should include nvidia.com/gpu=all
```

You may need to generate it again after a driver update.

**Firewall.** `expose` and `unexpose` only work with firewalld. Elsewhere, open the port with your own tool. With `ufw`, which Ubuntu uses:

```sh
sudo ufw allow 8080/tcp
```

**Locked memory.** `up` asks for unlimited locked memory (`--ulimit memlock=-1:-1`). Rootless podman can't grant more than your account is allowed. On the Bazzite machine it lowered the request to the account's limit, about 2 GB, and Strata ran normally. Check yours with `ulimit -Hl`.

**Podman location.** If podman isn't at `/usr/bin/podman`, set `PODMAN` to its path.

## Quick start

```sh
git clone https://github.com/eengelking/local-llm.git
cd local-llm
./strata.sh up       # create the API key and container, then download the model
./strata.sh logs     # watch progress (Ctrl+C stops watching, not the server)
./strata.sh status   # check that it is ready
```

The first run takes a while because of the download. After later starts, the model needs about a minute to load, and connections are reset until it has.

## Connecting a client

To use the server from other machines, open the port on the server:

```sh
./strata.sh expose   # uses sudo
```

Then print the client settings:

```sh
./strata.sh env
```

Paste the two `export` lines into a shell on the client. They set `ANTHROPIC_BASE_URL` and `ANTHROPIC_AUTH_TOKEN`, which Claude Code and other Anthropic API clients read. OpenAI-compatible clients can use the same address with `/v1` on the end and the key from `./strata.sh key`.

Use the IPv4 address, not `localhost`. `localhost` tries `::1` first and Strata only listens on IPv4.

For Strata's own instructions for a particular tool:

```sh
./strata.sh connect opencode
```

**Security:** the server listens on all network interfaces by default, and traffic is plain HTTP, including the API key. Only open it to a network you trust. To keep it on one machine, create it with `STRATA_BIND=127.0.0.1 ./strata.sh up`.

## Commands

| Command | What it does |
|---|---|
| `up` | Create and start the container |
| `start`, `stop`, `restart` | Control an existing container |
| `status` | Show the container state and what Strata is serving |
| `logs [N]` | Follow the logs, starting from the last N lines (default 100) |
| `plan [MODEL]` | Show what a model would download and need, without changing anything |
| `expose`, `unexpose` | Open or close the port in firewalld (sudo) |
| `key` | Print the API key |
| `env` | Print the client settings |
| `connect [ARGS]` | Run `strata connect` inside the container |
| `shell [CMD]` | Run a command in the container (default `bash`) |
| `pull` | Pull the current image |
| `update [VERSION]` | Upgrade to the newest release, or install a specific version |
| `update --check` | Report whether a newer release exists |
| `delete` | Remove the container and keep the models and data |
| `purge` | Remove the container, data and API key (asks first) |
| `help` | Show the commands and current settings |

Output is colored in a terminal. It is plain when piped or redirected, when `TERM` is `dumb`, or when `NO_COLOR` is set. `env` and `key` are never colored.

## Settings

Set these as environment variables.

| Variable | Default | Meaning |
|---|---|---|
| `STRATA_FAMILY` | `qwen` | Model family |
| `STRATA_MODEL` | `IQ3_XXS` | Model size or quantization |
| `STRATA_CONTEXT` | `256k` | `32k`, `64k`, `128k`, `256k` or a token count |
| `STRATA_PORT` | `8080` | Port on this machine |
| `STRATA_BIND` | `0.0.0.0` | Address to listen on |
| `STRATA_VISION` | unset | `off` skips the picture reader |
| `STRATA_DATA` | `strata-data` | A podman volume name, or an absolute folder path |
| `STRATA_EXTRA_ENV` | unset | More container variables, as `-e NAME=value` flags |
| `STRATA_NAME` | `strata` | Container name |
| `STRATA_VARIANT` | `cuda13` | Image variant |
| `STRATA_IMAGE` | see below | Full image reference to create the container from |
| `STRATA_KEY_FILE` | `.strata-api-key` beside the script | Where the API key is kept |

Settings apply when the container is created. To change one, delete the container and create it again. The downloaded models are kept:

```sh
./strata.sh delete
STRATA_CONTEXT=128k ./strata.sh up
```

The script doesn't save your settings. If you used a non-default value, pass it again on the next `up`, and also to commands that depend on it, such as `env` and `expose` (port), or `purge` (data location).

## Updating

```sh
./strata.sh update --check
./strata.sh update
```

`update` downloads the new image first, then recreates the container with the settings the old one had. Models and the API key are kept. The server is unavailable while it restarts, and a new release may download extra files.

The installed image is recorded in `.strata-image`. Without that file or `STRATA_IMAGE`, the script uses the default version written in it.

To go back, give a version, for example `./strata.sh update 0.2.9`. An older version may not understand settings a newer one saved, and this hasn't been tested.

### Older NVIDIA cards and drivers

Strata also publishes a `cuda12` image for older cards and drivers 575 to 579. Run this before the first `up`, and keep setting the variable whenever you update:

```sh
STRATA_VARIANT=cuda12 ./strata.sh update
./strata.sh up
```

This path hasn't been tested. The script only supports NVIDIA GPUs.

## Files that stay out of git

- `.strata-api-key` is the server's API key. A new clone generates its own on the first `up`.
- `.strata-image` records the installed image version.

## License

[MIT](LICENSE). This covers the scripts in this repo. Strata and the models have their own licenses.
