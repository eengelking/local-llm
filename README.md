# local-llm

Scripts for running a local LLM server on a Bazzite machine with an NVIDIA GPU.

## strata.sh

Manages a [Strata](https://github.com/niko1221/strata) container with rootless podman.

You need:

- podman at `/usr/bin/podman` (set `PODMAN` to use another)
- an NVIDIA driver, 580 or newer for the default `cuda13` image, and the NVIDIA Container Toolkit
- `openssl` to generate the API key
- `curl` and `jq` for `update`

First run:

```sh
./strata.sh up       # generates an API key and downloads the model (tens of GB)
./strata.sh logs     # watch it load
./strata.sh expose   # open the firewall for other machines on your network (uses sudo)
./strata.sh env      # print the settings a client needs
```

Updating:

```sh
./strata.sh update --check   # is there a newer release?
./strata.sh update           # install it and recreate the container
```

`./strata.sh help` lists every command and the `STRATA_*` variables that change the model, context size, port and data location.

The server listens on all network interfaces by default. Use `STRATA_BIND=127.0.0.1` to keep it on this machine. Traffic is plain HTTP, including the API key, so only open it to a network you trust.

## Files that stay out of git

- `.strata-api-key` is the server's API key. A new clone generates its own on the first `up`.
- `.strata-image` records the installed image version. A new clone uses the default in `strata.sh`.
