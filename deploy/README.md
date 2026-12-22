# QuickQuill home server updates

GitHub Actions saves the Linux x86-64 engine and Spring Boot JAR from pushes to
`main`. A systemd timer on the Docker host checks GitHub every two minutes.
It waits for the entire Build & Test workflow to pass for the current commit.
No inbound SSH or webhook is needed.

## One-time setup

Use a trusted Linux x86-64 Docker host with systemd, Docker Compose v2,
GitHub CLI (`gh`), Python 3, unzip, and util-linux. The current Compose project
must be in `/srv/apps/quickquill` with one running `backend` service, port 8080
inside its network, Java 25, and a working dictionary. The app files must be
in the image at `/app/app.jar` and `/app/libquickquill_engine.so`. Keep the
dictionary in the base image or a persistent mount. Changes made only in a
container's writable layer are lost on recreation. Make sure the Compose files
and environment on disk reproduce the running service before installing.

Create a [fine-grained GitHub token](https://github.com/settings/personal-access-tokens/new)
for this repository with read-only Actions and Contents permissions. Enter it
at the install prompt on the server. It is stored in the root-only file
`/etc/quickquill/update.env`. Replace it there before it expires.

Run from a separate checkout on the server. Leave the live Compose directory
and its secrets in place.

```sh
git clone --depth 1 --branch main https://github.com/nickczak/QuickQuill-Dictionary-SpellChecker.git /tmp/quickquill-setup
sudo bash /tmp/quickquill-setup/deploy/install.sh
sudo journalctl -u quickquill-update.service -n 40 --no-pager
```

The installer starts the first check immediately. During updates the API is
briefly unavailable. Only the backend is recreated. Its Compose configuration
is reused with a local image override in `/var/lib/quickquill-update/image.yml`.
Running plain `docker compose up` can revert that override until the next check.
PostgreSQL and the tunnel stay running. The health check runs inside the
backend network namespace, checks a real word, and rejects VPS resolving to VP.
A failed check restores the previous image. Database migrations are not undone.

## Operations

- Run a check with `sudo systemctl start quickquill-update.service`.
- Pause automatic updates with `sudo systemctl disable --now quickquill-update.timer`.
- If artifacts expire after 14 days, rerun the latest main push workflow.
- To roll back manually, pause updates and run the following from the Compose
  directory, including any additional existing Compose overrides before the
  final file. Adjust the base filename to match the server.

```sh
printf 'services:\n  backend:\n    image: quickquill-local/backend:previous\n' |
  sudo docker compose -f compose.yml -f - up -d --no-deps --no-build --pull never backend
```

The first deployment tags the existing runtime as `quickquill-local/runtime:base`.
The updater replaces only the two binaries. To upgrade Java, change the baked
dictionary, or apply Dockerfile changes, rebuild and validate a new runtime
separately, then tag it as the base before the next main push. Reinstall the
timer scripts when changing the updater itself.
