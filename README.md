# Week 5: CI/CD and a local LLM chat

Chat: http://95.217.237.75/viikko5/

Documentation and server evidence: http://95.217.237.75/viikko5/documentation

Repository: https://github.com/maijakuu/Linux_LLM_week5

The Flask/Gunicorn application runs under `/viikko5/`, calls a local Ollama model,
and saves successful exchanges atomically to MariaDB. Signed session cookies keep
conversations separate. The appearance follows the existing Week 4 page.

## Current verification status

Verified on 27 November 2026: 23 mocked tests, Ruff and Bash syntax checks pass.
The public chat received real local-model replies, saved history across reloads
and a server reboot, and returned an empty conversation to a separate session.
The app, model and MariaDB listen only on loopback; external port probes failed.
The original pages and the Week 4 counter replica still work.

- [First successful automatic deployment](https://github.com/maijakuu/Linux_LLM_week5/actions/runs/46062755438):
  `18a4f7ce577f62ae9f3101c02027443f2b43e25b`.
- [Deliberate failure caught by CI](https://github.com/maijakuu/Linux_LLM_week5/actions/runs/46063399139):
  `e117f93b44b8b267faa018173e3df4db2e989299`; deployment skipped and live SHA unchanged.
- [Second successful automatic deployment](https://github.com/maijakuu/Linux_LLM_week5/actions/runs/46063617468):
  `5ec529b4d1517c57570634897dd517a1ad3bea07`.

The documentation page includes the complete sanitized command output, boot IDs,
model/resource measurements and required test results. Its command-output snapshot
was collected after the second deployment and reboot; later documentation commits
are deployed by the same pipeline.

## Existing server A

Server A is reached administratively as `dev@dev-kuu` over the existing Tailscale
network. Its public address is `95.217.237.75`. Week 4 uses a separate cPouta
server B at `86.50.231.80`; see the earlier assignment repository.

Before installing anything, inspection found 3.7 GiB RAM, 2.5 GiB available,
no swap, 28 GiB free disk, and existing listeners on 8000, 8080, 8081 and 3306.
The earlier application uses **MySQL**, so replacing the host database with
MariaDB would risk breaking earlier work. This project instead creates a separate
MariaDB container. Its data is not included in the existing MySQL replication to B.

## Request path

```mermaid
flowchart LR
    browser[Browser] --> nginx[Nginx :80 /viikko5/]
    nginx --> app[Gunicorn / Flask 127.0.0.1:8055]
    app --> model[Ollama 127.0.0.1:11434]
    app --> db[MariaDB 127.0.0.1:3307]
```

Only Nginx exposes the Week 5 application to the internet. The existing SSH and
earlier services retain their configuration. Containers use host networking with
explicit loopback bind addresses, so `ss -ltnp` shows the real listener addresses.
The model is `qwen2.5:0.5b`, with a 2048-token context and 256-token reply limit.
One inference runs at a time. The bootstrap resolves official image tags to
immutable digests and records them in `/etc/week5/container-images.txt`.
With the model loaded after reboot, `free -h` showed 1.9 GiB used and 1.8 GiB
available. Ollama reported 458 MB for the loaded model (about 856 MiB for its whole
container). The root disk had 19 GiB free after installation. No swap or resize
was necessary.

## Local development and tests

Use Python 3.9 or newer (CI uses 3.12):

```bash
python -m venv .venv
. .venv/bin/activate
pip install -r requirements-dev.txt
ruff check .
pytest
```

On Windows use `.venv\Scripts\python.exe -m pytest` and
`.venv\Scripts\python.exe -m ruff check .`.

Tests replace the database and HTTP model calls with mocks. They cover session
isolation, history reload, model context, validation, CSRF, transaction failure,
model failure, busy-model handling and deployment SHA/dependency health checks.
They do not contact production services.

For a real local chat, configure `SECRET_KEY`, `DB_HOST`, `DB_PORT`, `DB_NAME`,
`DB_USER`, `DB_PASSWORD`, `OLLAMA_URL` and `OLLAMA_MODEL`, apply `schema.sql`, and run
`flask --app 'app:create_app' run`. Open `/viikko5/`. An undeployed checkout returns
503 from `/viikko5/health` because it has no deployment-generated `REVISION` file.

## One-time server setup

Review `deploy/bootstrap.sh` before executing it as root on **server A**. It is
specific to the inspected existing site `/etc/nginx/sites-available/project3`.
Do not run it on B or point it at the earlier MySQL instance.

1. Generate a **new dedicated** Ed25519 deployment key outside the repository.
   Supply only its public key as `deploy-key.pub` alongside the setup checkout.
2. Create a repository Actions runner registration token and place it in
   `/home/dev/.week5-runner-token` with mode 0600. Tokens expire after one hour.
3. Add repository Actions secrets `DEPLOY_SSH_KEY` (dedicated private key) and
   `DEPLOY_KNOWN_HOSTS` (a `127.0.0.1` known_hosts entry containing the server's
   independently verified Ed25519 host public key).
4. Execute `sudo bash /home/dev/week5-setup/deploy/bootstrap.sh` from the reviewed
   checkout. Keep the output for troubleshooting. The script refuses occupied
   Week 5 ports and existing Week 5 environment settings.
5. Watch Actions for the queued main-branch deployment. The bootstrap itself does
   not deploy an untested copy of the application.

The bootstrap installs Python's venv support, Git, curl and the SSH client. It
creates isolated Week 5 users, containers, settings and systemd units. It adds
exactly one include after the existing `server_name` directive, saves a backup
under `/etc/week5`, tests Nginx and reloads it. Existing site locations and services
remain configured as before. No MySQL configuration or replication is changed.

MariaDB and Ollama have Docker restart policies. The app and dedicated Actions
runner are enabled in systemd. Existing Docker containers are not restarted.

## Accounts and secrets

| Account | Purpose and permissions |
| --- | --- |
| `week5` | Non-login system user; runs only the chat service |
| `week5-ollama` | Non-login UID used inside the Ollama container; owns its model directory |
| `week5-deploy` | Separate SSH deploy account; forced command, no forwarding or interactive shell |
| `week5-runner` | Non-login user running the dedicated Actions deployment runner |
| MariaDB `week5@localhost`, `week5@127.0.0.1` | SELECT and INSERT on `week5.messages` only |

Application releases become `root:week5`, without group/other write access.
`/etc/week5` is `root:week5` 0750; `chat.env` is `root:week5` 0640. The MariaDB
root environment is root-only 0600. No real environment files are in Git.
The schema uses parameterized application queries and an index on conversation/id.

The deploy account may sudo only the root-owned `/usr/local/sbin/week5-deploy`
entry point. That script validates its SHA and archive, installs Python packages
as the unprivileged deploy account, and requires the systemd/Nginx files to match
administrator-approved templates before installing them. A deployment key cannot
inject new root systemd commands through an archive. App code necessarily runs
with access to the application's own database credentials.

A root-owned maintenance helper gives `dev` sanitized evidence output and one
reboot-test operation. The reboot permission is consumed after one use. It does
not permit arbitrary commands or reading the environment file.

## Pipeline and SSH network choice

All pushes and pull requests run Ruff, pytest and Bash syntax checks on a
GitHub-hosted runner. Deployment has `needs: test` and runs only on pushes to
`main`; a failed test cannot trigger it.

Public port 22 was unreachable from the development machine; the existing
administrative path is Tailscale. Instead of opening SSH to GitHub's changing
runner IPs, a **dedicated** server-side runner makes the deployment SSH connection
over localhost. The required dedicated SSH key and pinned host key remain GitHub
Actions secrets. CI tests continue on GitHub-hosted machines.

The server-side runner accepts deployment jobs for this repository only, with
the `week5-deploy` label. Public PR code never runs on it. Keep main-branch write
access restricted to trusted maintainers, because trusted main code can run
on this runner. The runner user has no Docker group membership or general sudo.

Each successful deployment:

1. Streams the exact Git commit archive over verified SSH.
2. Installs dependencies in a new immutable release and applies the idempotent
   schema to Week 5's MariaDB only.
3. Writes the workflow's `github.sha` into `REVISION`.
4. Installs the approved repository Nginx snippet and systemd unit; runs `nginx -t`.
5. Switches the release symlink, restarts **only** `week5-chat`, and reloads Nginx.
6. Verifies `/viikko5/health` through Nginx, including DB connectivity, installed
   model and the exact expected SHA. The workflow independently checks again.

If activation fails, the previous release and configuration are restored and the
job fails. A failed release directory is retained for inspection. To retry the
same SHA, an administrator must review and remove that specific failed release,
or push a new commit. Deployments are serialized and running deploys are not cancelled.

To approve changed root-level configuration, review and install the new templates
as `/etc/week5/approved.service` and `/etc/week5/approved.nginx` before the push.
The complete one-time bootstrap is not an idempotent upgrade script.

## Verification evidence

The linked documentation records real results for:

- Public chat reply from the local model; history after reload and an empty new session.
- External probes and `ss` proving Week 5 backend listeners are loopback-only.
- Two successful deployments with different full SHAs and linked workflow runs.
- An intentional failing change, its failed workflow link, and unchanged live SHA.
- Reboot followed by automatic service/model recovery and another real reply.
- Original Week 1–3 URLs and B's Week 4 page still working.

Run `sudo /usr/local/sbin/week5-maintenance evidence` to refresh the sanitized
command output. Load the model with a real chat first, so `free -h` and `ollama ps`
measure the loaded model. `templates/evidence.html` contains the verified snapshot
and workflow links. The helper removes authentication hashes from `SHOW GRANTS`
output. No secrets are included in the documentation.

The reboot test changed the server's boot ID and confirmed automatic recovery,
a real `REBOOTED` model response and the previous conversation's persistence.
Week 1–3 and Week 5 returned HTTP 200 after reboot. The Week 2 counter and Week 4
replica both returned 117 during that test. Nginx briefly returned 502 during
startup and recovered without manual intervention.

Implementation references: [course materials](https://www.villemajava.com/linuxcicd/ollama),
[Ollama Docker documentation](https://docs.ollama.com/docker) and
[MariaDB container settings](https://mariadb.com/docs/server/server-management/automated-mariadb-deployment-and-administration/docker-and-mariadb/mariadb-server-docker-official-image-environment-variables).

The final submission URLs are the public chat URL above and this repository.
