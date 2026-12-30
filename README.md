# Almonium Infrastructure

Infrastructure repository for a personal Oracle Cloud server hosting several
independent projects and a small media stack. It is intentionally a single
server orchestrator, not a reusable platform or a Kubernetes-style control
plane.

The server runs Docker services, while Ansible applies configuration and
GitHub Actions triggers the relevant deployment playbooks.

## Release during an Actions runner outage

From a clean, current infra checkout on the operator machine, run one of these
commands for an explicitly authorized production release. Check server capacity
and the Studio queue first. Keep other releases and pushes paused until it finishes.

```sh
scripts/release studio develop --verify-only
scripts/release mobile develop --verify-only
scripts/release studio develop
scripts/release mobile develop
scripts/release backend develop
scripts/release frontend develop
scripts/release web develop
scripts/release all develop
```

**Scope change.** `all` releases Studio, backend, frontend and the internal phone
update in that order. Use `web` for the previous backend and frontend pair.
`--verify-only` runs the builds and tests, and for mobile reads EAS fingerprints
and exports both bundles locally. It skips workflow cancellation, image transfer,
deployment, paid native builds and publication.

The command fetches the pushed develop tips from the adjacent application
checkouts. Git and the GitHub API must work. No Actions runner, registry token
or GHCR push is needed. Use Python 3, Git, authenticated gh with Actions write
and repository push access, curl, Ansible with community.docker and working
SSH aliases altair and oci. The backend reads the SHARED, STAGE and PROD
vault passwords from the ignored infra .env on the controller.

Only release trusted code. Altair builds git archives in disposable directories.
The backend runs Maven verification with Docker access for Testcontainers and
checks the image with Trivy. The frontend runs lint, unit tests, the production
dependency audit and staging Playwright smoke tests. It bakes separate bundles
for staging and production. Images are streamed over SSH to the application host.
Ansible verifies the Docker image ID, architecture and revision before starting
the candidate. These images stay local to the hosts and have no GHCR attestations.

Studio has one live environment. It runs Ruff, pytest, the Django migration and
system checks, and the Studio Dockerfile on Altair. Allow space for the worker
image and time for its transfer. The controller needs PyYAML, the `and` SSH
alias, SSH access as almonium on all three hosts using ~/.ssh/oracle, and SHARED
and PROD vault passwords. The playbook verifies all copies before migrating
on the live host and switching the web slot. It then rotates the reserve workers.
The normal worker drain and reserve failure handling apply. Check the recap for
rescued tasks and the worker dashboard if any reserve failed.

Mobile uses Node 22 on Altair for `npm run check`. On the controller install
Node and npm and sign in to the Almonium Expo account with
`npx --yes eas-cli@28.5.0 login` or export EXPO_TOKEN. The command uses a
disposable clone under ~/.cache/almonium-release, excluding uncommitted edits
and local .env files. For each platform whose fingerprint differs from its last
finished preview build, it requests a new EAS preview binary and waits for it.
This can consume build credits. It publishes the staging variant to the Expo
develop channel, prints Expo links and leaves mobile main alone. A changed
native runtime needs the new preview binary. Store submission is separate.

Before deploying each component, the command cancels queued develop push deployments through
the selected commit. It stops on a concurrent manual or running release or a
changed branch. It checks the public revision after each slot switch, deploys
the backend before the frontend and fast-forwards each main pointer only after
production answers. A failure can leave staging ahead or one app already live.
Check both public revisions before retrying. The usual Ansible route rollback
still applies. For a later rollback through Actions, choose a known good registry
image or rebuild the desired commit. A local image ID is not a registry digest.

## What runs here

| Area | Services |
| --- | --- |
| Edge | Traefik, HTTPS certificates via Porkbun DNS-01 |
| Shared application services | PostgreSQL with PgBouncer, RabbitMQ |
| Applications | Almonium (prod and staging), the Almonium dictionary service (one for both), Almonium Studio, FamSub, Secundor sync |
| Frontends and static sites | Almonium FE, FamSub FE, TG Voices, Cosmos |
| Personal services | Emby and Syncthing |

The Almonium workspace also includes `almonium-mobile`, an Expo/React Native
iOS and Android client. It uses the shared Almonium API with Firebase bearer
authentication and is distributed through Expo/EAS and native app stores; it is
not currently a server-hosted service in this repository.

Almonium Studio is where content is made: it produces the books and their
levels, answers the dictionary writers' AI calls and holds the dashboard that
runs them. There is one, `studio.almonium.com`, from the repository
`almonium-studio`; staging's backend reads it too. Until 4 December 2026 it was
"Almonium Books" (`almonium-book-processor`, `books.almonium.com`), and the
role, the playbook, the containers, the database, the RabbitMQ vhost, the media
folder and the vault keys had `books` where they now have `studio`. Staging had
a studio of its own until that day: its database `almonium_books_staging`, its
roles and vhost and `/home/almonium/books/staging` are left on the server,
unmanaged, for the owner to drop.

Shared services are deliberately shared by projects, with separate PostgreSQL
databases/users and RabbitMQ vhosts/users per application environment.

There are two hosts since 24 December 2026. Everything in the table runs on the first,
`almonium` (`ssh oci`), except Almonium Studio, which has the second, `andromeda`
(`ssh almonium@130.61.85.26`), to itself: its PostgreSQL, PgBouncer, RabbitMQ and Traefik,
its containers, the plan sign-ins and the dictionary writers' workspace. The studio's
workers kept the first host at a load of 30 on four cores; the two talk over the public
names and HTTPS ("More than one host", "Moving the studio to another host"). A third,
`altair` (`ssh almonium@130.61.33.194`, prepared 25 December 2026), runs nothing of its own:
it is there to lend its processors to the studio ("The reserve: workers on another host").

## Layout

```text
ansible/
  playbook-*.yaml       Deployment and synchronization entry points
  roles/                Reusable app-slot, database, and RabbitMQ roles
  vars/                 App/stack configuration and encrypted vaults
services/               Compose definitions for application-adjacent stacks
traefik/                Edge proxy Compose definition; `dynamic/` holds routes no single service owns (the `www` redirect)
nginx-configs/          Shared frontend Nginx configuration
firebase/               Security rules of the Firebase Storage bucket, published by hand (below)
.github/workflows/      Push/manual deployment entry points
```

### Firebase Storage rules

`firebase/storage.rules` is what the bucket `almonium.firebasestorage.app` runs since
26 December 2026. The product does not use the bucket; the rules refuse every client
request except fetching a picture under `avatars/channels/` by name. A push does not
publish them: after a change, paste the file into the Firebase console (Storage, Rules)
or publish it through the Firebase Rules API. A link that carries a download token
opens its file whatever the rules say.

## Deployment model

`main` is the desired state. The server checkout lives at
`/home/almonium/infra`.

- **Sync Infra** updates that checkout after every push to `main`. Keep it: it
  makes the checkout useful for manual operations and for application CI that
  deploys from it.
- **Traefik** updates its checkout itself, copies `traefik/dynamic/` into place, then runs Docker Compose.
  One Compose file pins the release for every host. A host on Docker 29 needs Traefik 3.6.1 or
  later (the pin's comment says why); on 26 December 2026 both hosts went from 3.4.1 to 3.8.3
  by the workflow with the host named, andromeda first. The first host was on Docker 28, which
  3.4.1 could still talk to; an upgrade of Docker there would have taken every label route,
  the site's among them. Recreating the container refused connections for 3 seconds on
  andromeda and about 12 on the first host.
- **PostgreSQL** and **RabbitMQ** are applied by Ansible from the GitHub runner.
  Their roles manage shared networks, persistent state, tenants/vhosts, and
  credentials.
- **Media Stack** and **TG Voices** first update the server checkout, then run
  Docker Compose. They do not rely on the separate sync workflow winning a race.
- **Secundor** (`secundor.almonium.com`) is one container serving the public site,
  the optional sync API and the desktop downloads. Clients encrypt before upload,
  so its database holds only ciphertext. The Secundor repository's CI builds the
  ARM64 image and runs `ansible/playbook-deploy-secundor.yaml` (blue/green on local
  ports 8891/8892). The project was called EonKeep before. `eonkeep.almonium.com`
  still serves `/api` and `/downloads` for builds installed under that name, and
  its other pages redirect.
- **Cosmos** (`cosmos.almonium.com`) is a private reader for a personal
  transcript collection, behind an access code; it also transcribes new
  YouTube episodes through Groq. The cosmos repository's `deploy.sh` copies its
  source to `/home/almonium/cosmos/src`, writes `/home/almonium/cosmos/.env`
  (`SECRET_CODE`, `GROQ_API_KEY`), builds the image on the host and recreates
  the container. Its data lives in `/home/almonium/cosmos/data` and is not
  backed up by the DB backup job. The **Deploy Cosmos** workflow applies
  `services/cosmos` itself.
- **Almonium** and **FamSub** backend/frontend playbooks are intended to be
  invoked by their application CI pipelines with an image tag and registry
  credentials. Backend deployments use blue/green slots and a health check. If
  Docker on the host is managed by Snap, start it locally first with
  `sudo snap start docker`.
- The Almonium frontend alternates between `almonium_fe_<environment>_blue`
  and `almonium_fe_<environment>_green` on `proxy-net`. Its active slot and
  commit live in `~/traefik_dynamic/almonium-fe-<environment>.yaml`. The first
  deployment leaves the original Docker label route running under the new
  file route until the switch succeeds.
  The playbook checks the homepage, main script and stylesheet directly,
  then copies the previous build outside the new web root. Only requests for
  missing hashed bundles or media can reach that copy. It replaces the route
  atomically and checks the public HTTPS slot, revision and homepage bytes
  before retiring the old container. A failed check restores the saved route
  and verifies it before removing the candidate. If that verification also
  fails, both containers stay available for investigation.
  To roll back a completed deployment, run the frontend workflow for that
  environment with a known good `<commit>-staging` or `<commit>-prod` image tag.
  Run `bash ansible/tests/frontend-slot.sh` on Linux with Docker, Ansible and
  `community.docker` to rehearse the migration, failures and switch locally.
- The Almonium backend's pipeline starts **production's new slot while staging
  is being deployed** (since 25 December 2026) and switches production's
  traffic once staging is up. "Up" is read from outside: a deployment may pass
  `deploy_id`, and the route then answers it in `X-Almonium-Deploy-Id`, so the
  pipeline sees the moment staging's traffic is on the new slot. It passes `deploy_go_ahead_command` to
  `playbook-deploy-almonium-be.yaml`: with the new slot healthy, the playbook
  runs that command on the machine it runs from and switches only when it
  exits 0; otherwise it removes the slot it started and fails, and traffic
  stays where it was. For up to two minutes production therefore runs two
  copies of the application, and its database migrations run before staging
  has proved them. `playbook-tidy-almonium-be-slots.yaml` removes whichever
  slot traffic is not routed to; the pipeline runs it when such a deployment
  was cancelled or failed.

The GitHub workflows in this repository cover the shared stacks and personal
services. The application deployment playbooks are kept here so application
repositories can invoke the same server-side conventions.

## Browser performance

The [web performance dashboard](https://almonium.grafana.net/d/almonium-web-performance/almonium-web-performance)
reads the frontend containers' existing Loki streams. Select production or
staging and filter by the initial page group and viewport. The top row covers
the selected time range. Trends use rolling 15-minute windows.

Purple markers on the time series identify frontend releases. After each
verified switch the deploy role writes one `frontend_release` line to the
new container's stdout. Alloy supplies the environment and slot labels.
Hover a marker for the commit URL or expand the release list for the full
revision. This includes redeployments and manual rollbacks by tag. Rejected
candidates produce no marker. The log is best effort and shares Loki's
14-day retention. A logging failure does not roll back a working release.

The inline startup monitor sends at most one result per document. `BOOT_OK`
means Angular started. `BOOT_SCRIPT` and `BOOT_ERROR` indicate a required
script failed to load or code failed during startup. `BOOT_TIMEOUT` means
15 seconds elapsed with the page visible and startup still pending.
`BOOT_EXIT` records an early page departure. The last two are inconclusive.
The production homepage probe also covers outages before HTML delivery
from the probe's location. It cannot measure individual browser failures.

Grafana checks production every minute over the last 15 minutes. The
`alm-web-startup-failures` warning emails tech@almonium.com when at least
three starts failed and at least 5% of confirmed starts failed. Failures
are `BOOT_SCRIPT` and `BOOT_ERROR`. The denominator includes both failures
and `BOOT_OK`. Timeouts and exits stay visible on the dashboard.

The separate `alm-web-slow-starts` warning uses the same window and email
route. It counts `BOOT_OK` and `BOOT_TIMEOUT` samples taking at least
5,000 ms. It fires when at least three are slow and they make up at least
20% of all successes and timeouts. Errors and early departures are excluded.
The elapsed time starts at navigation and can include time in a background
tab. A timeout followed by a late success is counted once. Compare the
Slow starts panel with the release markers and the Loading panel, where
`BOOT_OK` shows the 75th percentile for successful starts.

Run `GRAFANA_TOKEN=$(cat ~/.config/grafana-mcp/token) python3 grafana/tests/startup-failures.py`
to exercise both conditions with synthetic counts through Grafana's query
API. The test writes no logs and sends no notifications.

Nginx accepts empty POSTs at `/_rum` on Almonium hosts. It validates the entire
query against a fixed schema, rate limits valid reports, and writes only
the approved fields to the dedicated log format. The environment comes from
the container. Do not use the combined access log for these requests.
Reports from the crawlers in `$almonium_scraper` get a 204 and are not logged,
so a page that breaks only for a crawler does not show up here.
Run `bash ansible/tests/frontend-rum.sh` to check the schema and log output.
The web client owns the matching sender and a copy of the Nginx configuration.

## Secrets and access

- Encrypted `vault*.yaml` files are committed. Their matching `*.schema.yaml`
  files document the shape only and must never contain real values.
- GitHub Actions receives SSH and vault passwords through GitHub Secrets.
- Ansible workflows require `CLOUD_KNOWN_HOSTS`, containing the reviewed
  OpenSSH `known_hosts` entry for each inventory host. The Traefik SSH workflow
  requires `CLOUD_HOST_FINGERPRINT`, containing the reviewed SHA-256 host-key
  fingerprint. Update these values through a separate trusted channel when a
  host key is deliberately rotated; do not generate them with `ssh-keyscan`
  inside a workflow.
- If a schema file contains a credential-shaped value, treat it as exposed:
  revoke or rotate it at the provider, replace it in the encrypted vault, and
  remove it from Git history with the repository owners' agreed history-rewrite
  procedure.
- RabbitMQ is internal to Docker's `broker-net`. Its AMQP and management ports
  bind only to localhost for troubleshooting through SSH, for example:

  ```bash
  ssh -L 15672:127.0.0.1:15672 oci
  ```

- Persistent data is outside disposable containers: PostgreSQL backups live in
  `/opt/db/backups`; Almonium Studio uploads live under
  `/home/almonium/studio/<environment>/media`; Emby and media data live on
  host-mounted paths.

Almonium Studio uses the existing PostgreSQL and RabbitMQ containers, with a
separate logical database/user and vhost/user for each environment. Production's
database is backed up daily (see PostgreSQL backups below); staging's is not.
Neither environment's media directory (`/home/almonium/studio/<environment>/media`,
the uploaded source EPUBs) is backed up: a purged book's text can be restored
from the database dump, its source file only from another environment's copy.

Reviewed editions reach staging and production by promotion from another Books
environment, never by reprocessing. Each environment accepts the promotion
secret under `books.promotion_secrets.<environment>` in the shared Almonium
vault; `promotion_targets` in `ansible/vars/apps/studio/vars.yaml` says where an
environment may push or pull (staging and production each name the other). A
laptop that promotes carries the targets' secrets in its local `.env`.

The published library is kept in step between the laptop, staging and
production by the processor's sync (`almonium-studio` `docs/SYNC.md`): each
deployed slot runs a `sync` service that every 15 minutes pulls from the
environments in its `sync_peers`, and a removal reaches the other copies a day
after it was made. The laptop pushes to both, since neither can reach it.

Single questions from outside the processor (a dictionary writer's word) have
their own container, `asks`: one process when idle, more as questions queue,
6 GB at most (`memory_limits.asks`). They do not wait behind a book job.

The `worker` (general jobs, publishing among them) and the `plans` container
below grow the same way, and so does the `aligner`.

**How many at once is decided by the server's load, not by hand** (since 25 December
2026; `PLACES_BY_LOAD` in the Compose file, the studio's `jobs/places.py`). Each of these
workers reads its server's processor and memory every fifteen seconds. It opens a place
when all its places are taken, the processor is under 75% busy and 4 GB are free; above 85%
or under 3 GB it takes nothing new until enough jobs have ended, down to two places. A job
is never stopped for it. The rule is the same on every server, and whatever else runs there
(the database, a release's second set of workers) counts by itself. `shared.*_places` and
`shared.reserve.*_places` in `ansible/vars/apps/studio/vars.yaml` are only the most a worker
may open. To see it: `docker logs <worker> 2>&1 | grep Places`.
These containers and the dictionary's services have a smaller share of the
cores than the product's (`cpu_shares`, `CPUWeight`): `Nice` alone only ranks a
process within its own service, so on 24 December 2026 a script that counts
entries took a whole core from the site at `Nice=15`.

A question somebody is waiting on at a screen has a container of its own,
`asks_live`, whose places do not depend on the load (queue `asks-live`, one process when idle and up to
`shared.live_ask_places` as readers' words come together, three today, 3 GB at
most): the entry of a word a reader just looked up, which the studio's
`lexicon/answer_wanted.py` marks `live`. That one number in
`ansible/vars/apps/studio/vars.yaml` is also how many words the studio's
`lexicon/host/answer-wanted` takes at once: it reads `LIVE_ASK_PLACES` from the
running container. The places of `asks` can be full of the list writers' words
and a reader's word is still asked at once.

Production's books stack also runs a `plans` worker and a `planner` loop
(`deployments.prod.plans` in `ansible/vars/apps/studio/vars.yaml`): the jobs
that call the owner's Codex and Claude plans, on the sign-ins kept on the host
under `~/.local/share/almonium-factory-pilot`, up to four jobs at a time. Studio's
Codex accounts are `codex-home` and `codex-family`, and its Claude accounts
are `claude-almo` and `claude-family`. The worker defaults to `codex-home`
and `claude-almo`, which links to the original
`claude-home` sign-in on the current host. A deploy
does not cut such a job off. The `plans` worker is not one of the slot's
containers: every release starts its own, `almonium_studio_plans_prod_r<UTC
time of the release>`, in a Compose project of that name, once the new slot
answers. The workers of earlier releases are told to stop: each takes nothing
new, finishes the jobs it has, for up to six hours, and is removed when it
exits, however many releases come meanwhile. One with no job exits at once.
Up to `plans_finishing_max` (eight) finish side by side; with eight still at
work, the worker of the release just replaced is stopped at once and its jobs
go back to the queue. So several `almonium_studio_plans_prod_r...` containers
are expected, not leftovers; the newest is the one taking jobs, and none is to
be removed by hand. Until 24 December 2026 the worker carried its slot's name
and the second release after it removed it with its job half done.

A book in production is moved by a short job, a tick, that looks at where its
long jobs are and starts the next. The ticks are sent by the slot's `clock`
container (`manage.py production_clock`, studio `productions/clock.py`): every
thirty seconds it reads from the database which books are in production and
sends each one tick. Until 25 December 2026 a tick asked for the next one
itself, as a delayed message a `plans` worker held, and a worker of an earlier
release, told to finish its jobs, kept those messages until it exited: after
the release of that morning sixteen productions stood still for an hour and
forty minutes, until their ticks were sent by hand. If the `clock` container is
down, the `planner` loop logs an error every 15 minutes and sends the ticks
itself, so the books go on at that pace; `python manage.py production_clock
--once` in the web container sends one round by hand.

The dictionary's workspace on the host is `/home/almonium/lexicon`, set up by
`ansible/playbook-setup-lexicon-workspace.yaml` (workflow "Set Up Lexicon
Workspace", run by hand after the studio's writer scripts or word lists
changed): the studio repository's `lexicon/` scripts, their Python, the Wiktionary index
(built there from kaikki.org when a language has none) and `data/out`, the
written entries. The same playbook installs the writers' systemd units and a
two-minute timer (`ansible/files/lexicon/`): writers are switched on the
Entries section of production's studio dashboard, the timer makes the host
match it, and each writer hands its words to the AI container through the
processor's API.

New entries go into the dictionary service (`lexicon.almonium.com`, which
production and staging both ask) from this host by themselves:
`almonium-lexicon-publish.timer` runs the studio's `lexicon/host/publish-entries`
every five minutes, which ingests, sends the service what it has not taken
yet, loads the index of spellings when the Wiktionary index on the host
changed, and reports each pass to production's studio dashboard (as the target "Dictionary"). The ids of word senses
live in the clean entries, `/home/almonium/lexicon/data/out/lexicon-s4`, which
are in the entries' repository since 3 December 2026.

A broken entry is mended by the machine that wrote it. On this host
`almonium-lexicon-repair.timer` runs the studio's `lexicon/host/repair-entries`
every ten minutes: the studio's `lexicon/repair_v4.py`, at most 20 paid calls a run
and 100 a day, asked through production's `asks` container like the writers'
calls. The sync shares no entry that still waits for a mend.

`almonium-lexicon-wanted.service` runs all the time (the studio's
`lexicon/host/answer-wanted`, which starts `lexicon/answer_wanted.py`): it asks the
dictionary service every few seconds for a word a reader looked up and found no
entry for, has the dictionary's writer write it through the same `asks` container,
and publishes that one entry at once. The service hands out at most
`WANTED_DAILY_ALLOWANCE` words a day (300 unless set on its container). Its log
is `/home/almonium/lexicon/data/out/logs/wanted.log`.

`almonium-lexicon-books.timer` runs the studio's `lexicon/host/list-book-words` every
night at 01:30 UTC: it counts the spellings of the published books in production's
studio container and writes the words without an entry to `lexicon/headwords/books-<lang>.json`
in the host's checkout. No model is called. A writer takes them once one is set on the
list `books` on the Entries page. `journalctl -u almonium-lexicon-books` has one line a language.

Production's Entries page reads its totals from this host too:
`almonium-lexicon-status.timer` runs the studio's `lexicon/lexicon_status.py` every
quarter of an hour (no model is called), which writes
`/home/almonium/lexicon/data/out/status/status.json`. Production's books web
container has that folder mounted read-only and reads the file
(`LEXICON_STATUS_FILE`).

The written entries reach the host and leave it through the private
`almonium-lexicon-data` repository, synced every five minutes
(`almonium-lexicon-data-sync.timer`). The host uses its own key,
`~/.ssh/lexicon_data_key`; the playbook makes it when missing, and its public
half is registered once by hand as a deploy key with write access on that
repository ("OCI host lexicon workspace", added 3 December 2026):

```bash
ssh oci 'cat ~/.ssh/lexicon_data_key.pub' > /tmp/k.pub
gh api -X POST repos/almonium-platform/almonium-lexicon-data/keys \
  -f title="OCI host lexicon workspace" -F key=@/tmp/k.pub -F read_only=false
```

Audio clips for the dictionary live in one Cloudflare R2 bucket,
`almonium-audio`, shared by production and staging: clips are immutable and
keyed by content, so the two environments never disagree about an object. The
backend reaches it through the S3 API with the `almonium-audio-backend` token,
whose key pair sits under `audio.s3` in the shared Almonium vault; the endpoint
and bucket name are plain values in `ansible/vars/apps/almonium/vars.yaml`.

The studio also asks the dictionary to resolve lexeme and sense ids. Since
24 December 2026 it asks the dictionary service over HTTPS (`LEXICON_URL`, with
`lexicon.asker_secret` of the shared Almonium vault as `LEXICON_SECRET`: the key that
cannot publish), so the studio and the dictionary need not share a host. Before
that it read the dictionary's database through a read-only PostgreSQL role
(`almonium_studio_lexicon_prod`, `postgres_reader_grants` in
`ansible/vars/stacks/db/vars.yaml`). The grant and the role were removed on
26 December 2026; its DB-vault password and `studio.lexicon_db.password` of the prod
vault are still there, unused.

## The dictionary service

The dictionary (entries, pronunciation clips, the index of spellings) is a
service of its own: the `almonium-lexicon` repository, one instance at
`lexicon.almonium.com`, with its own database `almonium_lexicon`. Production's
and staging's backends both ask it, so an entry exists once and neither
environment reads the other's data. The host's writers publish into it.

| What | Where |
| --- | --- |
| Settings (host name, heap, database) | `ansible/vars/apps/lexicon/vars.yaml` |
| Deploy | `ansible/playbook-deploy-almonium-lexicon.yaml`, run by the service repository's pipeline with an image digest; two slots, local health ports 9948/9949, route file `almonium-lexicon.yaml` |
| Database and login | tenant `almonium_lexicon:prod` in `ansible/vars/stacks/db/vars.yaml` |
| Database password | `postgres_tenant_passwords["almonium_lexicon:prod"]` in the DB vault and, the same value, `lexicon.db.password` in the shared Almonium vault |
| Signature | `books.publisher_secret` of the shared Almonium vault: the backends sign their questions with it and the writers their publications |
| Asking only | `lexicon.asker_secret` of the shared Almonium vault (`LEXICON_ASKER_SECRET`): asks and requests missing entries, publishes nothing. The owner's laptop signs with it (`LEXICON_SECRET` in the backend's and the studio's `.env`) and keeps no dictionary of its own |
| Clips | the R2 bucket `almonium-audio`, with the token in the shared Almonium vault |
| Where the backends find it | `shared.lexicon_url` in `ansible/vars/apps/almonium/vars.yaml` (`LEXICON_URL`) |

It has no staging of its own. A release of the service reaches both
environments at once, so its repository only adds to what the backends ask
(a new question, a new field) and never changes what they already read.

Moving the dictionary out of production's backend database was a one-time
step, `ansible/playbook-move-lexicon-data.yaml` (workflow "Move the dictionary
into its own database", run by hand). It was done on 3 December 2026, in
this order:

1. Push this repository: the **Deploy Postgres DB** workflow creates the
   database and its login.
2. Release the service (its repository's pipeline): its migration makes the
   tables, and `https://lexicon.almonium.com/v1/actuator/health` answers.
3. Stop the host's publish timer, run the move workflow, and check its counts.
4. Point the studio's reader at the new database (the reader grant in
   the DB stack and `lexicon_db.name` in the Books vars), run **Deploy Postgres
   DB**, and redeploy Books.
5. Release the backends that ask the service (production first is not required:
   neither holds a dictionary of its own after its release).
6. Point the host's publishing at `https://lexicon.almonium.com/v1` and start
   the timer again.

The backends' old `lexicon` schemas stay where they are until a later backend
release drops them; nothing reads them after step 5.

### One published library

Studio publishes to production alone. Staging reads book text from Studio
with `books_read_only` enabled, and cover images from the public production
API. The production API ranks title matches against its trigram index.
Staging records its own demand, applies country restrictions and joins
accounts, progress, purchases and requests in its own database.

The laptop has no database link. It reads published metadata through
the production API using `LIBRARY_READER_SECRET` (the production Almonium
vault's `library_reader_secret`). This key authorizes only the library
reader route. A rotation also needs the new value in the local backend's
ignored `.env`. Keep the Studio publisher secret off developer machines.

Before starting a staging slot, the backend playbook runs
`ansible/files/shared-library/install.sql` inside the shared PostgreSQL
container. It sets up `postgres_fdw` and a read-only login with explicit
column grants. The password is generated inside PostgreSQL and stored in
the server owner's mapping. Treat staging dumps as secrets. Neither
application receives a second set of credentials. Run
`bash ansible/files/shared-library/test.sh` to check access in a throwaway
cluster.

The production tables must exist before provisioning staging. Backend
Liquibase owns the foreign table definitions in `almonium_staging`.
For new columns, release production schema additions first, then add the
grants here and the staging foreign columns in a later release. A restore
must include the login and mapping together. If the login is lost, an
administrator can drop the PUBLIC mapping on `published_library` in the
restored staging database and rerun the backend deployment to recreate it.

The studio resolves lexeme and sense ids by asking the dictionary service over
HTTPS (`LEXICON_URL`, under "Secrets and access"); it has no login to the dictionary's database.

## Monitoring

One Grafana Alloy container (`/opt/monitoring`, role `deploy_monitoring`)
ships everything to the Grafana Cloud stack at <https://almonium.grafana.net>:

- host metrics (CPU, memory, disk, network, pressure) and per-container CPU,
  memory, network and OOM events, trimmed to fit the free tier's 10k series;
- the Almonium backend's Micrometer metrics, scraped over `proxy-net` from
  `/v1/actuator/prometheus` on whichever slots are running. Traefik refuses
  that path from outside the host (`*-metrics` router in the backend route);
- RabbitMQ's built-in Prometheus plugin at `rabbitmq:15692`;
- logs from Almonium's containers, the services it depends on (Traefik,
  PostgreSQL, PgBouncer, RabbitMQ) and Alloy itself, labelled `container`,
  `app`, `env`, `slot` and `level` (container `almonium_studio_worker_prod_blue`
  becomes `app=almonium_studio_worker, env=prod, slot=blue`). Grafana Cloud
  keeps them for 14 days, longer than the host's Docker log rotation. The
  other tenants report resource metrics only; to ship one's logs, add its
  `app` to the `discovery.relabel "logs"` filter in the Alloy config.

The AI plans are watched too (since 5 December 2026). The host job
`almonium-ai-plans-metrics` (role `deploy_monitoring`, every minute) reads the
studio's last meter reading of each plan account and the dictionary's list of
words readers wait for, and writes `/var/lib/node-exporter-textfile/almonium_ai.prom`.
Four warnings come of it: a plan whose meter has not been read for 45 minutes
(signed out, or the planner down), a plan at 95% of its week that is not paused,
a reader's word waiting over 5 minutes, and the job itself gone quiet. A meter
reading is not a model call: it shows the sign-in works and how much is left,
not that the provider answers.

Grafana itself is configured from `grafana/` in this repository, applied with
`GRAFANA_TOKEN=<Editor service-account token> grafana/apply.sh` (every call is
an upsert, and resources stay editable in the UI; export UI edits back here):

- `dashboards/almonium-overview.json`: HTTP traffic, latency and failing
  endpoints, backend and Books error logs, JVM and connection pool, host,
  PostgreSQL (connections, sizes, transactions, oldest open transaction, cache
  hits, deadlocks), host, per-container memory/CPU/restarts, RabbitMQ queues
  and dead letters, and outside-in uptime with TLS expiry;
- `alerting/`: 33 rules in folder Almonium (critical: prod backend down,
  dictionary service down, public endpoint failing, telemetry silent, 5xx rate, disk, memory under 8%,
  PostgreSQL down; warning: memory under 20%, memory pressure, database or laptop backup overdue,
  frontend startup failures and slow starts, error logs, OOM kills, crash loops, heap per application and slot, DB pool
  waits, dead letters, backlog, missing consumers, RabbitMQ alarms, TLS expiry,
  staging down, PostgreSQL connections, long transactions, deadlocks), sent
  by email to tech@almonium.com (critical repeats every 2 h, warnings 12 h). A rule
  whose query fails keeps its last state (`execErrState: KeepLast`): Grafana
  Cloud's own query path sometimes times out, and alerting on that mailed a
  DatasourceError for every flap. The "Host telemetry stopped" rule still
  catches data that genuinely stops arriving.

Synthetic Monitoring probes the public URLs from Frankfurt (and London for the
production API): `api`, `almonium.com`, `books`, the staging API, the famsub
API (`api.famsub.almonium.com`, added 2026-12-02) and the dictionary service
(`lexicon.almonium.com`, added 2026-12-03), about 83k of the free tier's 100k
monthly executions. Checks labelled `env=prod` feed the critical
"Public endpoint failing" alert. The HTTP checks live in Grafana (Testing &
synthetics > Synthetics), outside this repository; the Editor service-account
token can also manage them through the data-source proxy
(`/api/datasources/proxy/uid/dg1nb0xt1d1xcc/sm/check/list`, `.../check/add`).

The separate `Web browser prod` check runs in Frankfurt every five minutes
with a 55-second timeout. A fresh Chromium browser must reach Angular's live
homepage, click Pricing and render the new heading without a full reload.
The check sets Global Privacy Control and intercepts analytics and RUM
requests. Its production label puts it under the existing critical
`Public endpoint failing` rule. The web performance dashboard shows success,
journey duration and paint times independently of visitor traffic.
One location uses 8,928 scheduled browser executions in a 31-day month.

Run the journey locally with `k6 run grafana/synthetic/frontend.js` using k6
v2 and Chrome. Run `python3 grafana/tests/frontend-browser.py` to test
provisioning. After editing the script or schedule, run
`GRAFANA_TOKEN=$(cat ~/.config/grafana-mcp/token) python3 grafana/synthetic/apply.py`.
It updates the named browser check independently of `grafana/apply.sh`.
The latter applies dashboard and alert changes.

PostgreSQL statistics come from Alloy's built-in collector, logged in as the
role `monitoring` (`postgres_monitoring_role` in the DB vars). It holds
`pg_monitor`, which reads server statistics and database sizes but no table
data, and connects only to the maintenance database `postgres`. The **Deploy
Postgres DB** workflow creates the role; its password is in both the DB vault
(`postgres_monitoring_password`) and the monitoring vault
(`monitoring_postgres_password`), with the same value. To rotate it, change
both, then run both deploy workflows.

Each host runs its own Alloy and sends under its own `host` label
(`monitoring_host_labels` in `ansible/vars/stacks/monitoring/vars.yaml`: `almonium-oci`,
`andromeda-oci`, `altair-oci`; the second since 24 December 2026, some 1,500 series more of
the free tier's 10k, the third since 25 December 2026, when the three together stood at
4,711 of the 10,000: 2,934, 1,513 and altair's 264). A host no application lives on (`app_hosts`; altair, which only
lends its processors to the studio) sends its machine, its containers and their logs and
nothing else: Alloy there is not told of a RabbitMQ or a PostgreSQL, which it would report
as down, and the AI plans job is not installed. On the two newer hosts (andromeda and
altair, Docker 29 with its containerd image store) Alloy's container exporter reports the
machine as a whole and no container by name, so the container panels and the two container
alerts see only the first host; found on 25 December 2026, not yet mended. The rules about a host, its PostgreSQL, its RabbitMQ, its backup and its
metrics job are evaluated for each host and name it in the mail; "Host telemetry stopped"
lists the hosts by name, so a new host is added to that rule's query. The dashboard has a
Host picker for the machine, container, PostgreSQL and RabbitMQ panels. The AI plan metrics
are read on the studio's live host, the readers' words where the dictionary service is.

The write token (`monitoring_grafana_cloud_token`, scopes `metrics:write` and
`logs:write` only) lives in `ansible/vars/stacks/monitoring/vault.yaml` under
the `monitoring` vault id; GitHub Actions has its password as
`ANSIBLE_VAULT_PASSWORD_MONITORING`. The **Deploy Monitoring** workflow applies
the stack on the first host on a push, and on the host named when run by hand. Alloy's own UI binds to localhost: `ssh -L 12345:127.0.0.1:12345 oci`.

## Reading Studio summary runs

For production diagnostics, use the dedicated `studio_reader` login via the
existing PostgreSQL container socket on the host. No database secret leaves
the host. There is no password, PgBouncer mapping or new network listener.

```sh
ssh oci 'docker exec -i postgres psql -Xw -v ON_ERROR_STOP=1 -U studio_reader -d almonium_studio' <<'SQL'
SELECT edition, started_at, status, error, summary
FROM summary_runs ORDER BY created_at DESC LIMIT 5;
SQL
```

`summary_calls` exposes the saved answers, token counts and estimated costs
for those runs. Filter by `run_id` to inspect one verdict. Both views show
only book summary jobs on published, public, ownerless originals with no
pending withdrawal. The reader has no grants on the underlying tables.
The server defaults its sessions to read-only with a 15-second statement
timeout. Keep unpublished drafts and private diagnostics out of public logs.

The **Install Studio diagnostics reader** workflow applies
`ansible/playbook-studio-reader.yaml` after a change to these grants. Run
it manually after provisioning a fresh Studio database and migrating its
tables. Coordinate changes to columns used by these views before dropping
or changing their types. Test visibility and permissions with
`bash ansible/files/studio-reader/test.sh` on disposable PostgreSQL 16.

## PostgreSQL settings and restarts

Both hosts run the image named in `services/postgres/docker-compose.yaml` (`postgres:16.16`
since 26 December 2026; before, the tag was `16` and the hosts ran 16.10 and 16.13). A new
minor release is a change of that line. A new major release is not: its data files are
another format, and it needs a conversion that was rehearsed on a restored copy first.

The settings are on the container's command line, so `ALTER SYSTEM` does not outlast them.
Since 26 December 2026: `work_mem=64MB` (at 32MB sorts and hashes went to disk, 18 GB of
temporary files in two days in the studio's database), `shared_preload_libraries=pg_stat_statements`,
`track_io_timing=on`, and `log_min_duration_statement=2000` with `log_parameter_max_length=0`:
a statement that takes over two seconds is in the container's log (in Grafana, the logs of
the container `postgres`) without the values sent beside it. Which statements cost the most:

```bash
ssh oci 'docker exec -i postgres psql -U postgres -d postgres' <<'SQL'
SELECT d.datname, s.calls, round(s.total_exec_time) AS ms, s.rows, left(s.query, 120)
FROM pg_stat_statements s JOIN pg_database d ON d.oid = s.dbid
ORDER BY s.total_exec_time DESC LIMIT 20;
SQL
```

**A restart holds the queries; it does not fail them.** When the playbook finds that the
postgres container would be made anew, it runs
`roles/deploy_db_stack/files/postgres-held-restart.sh` on the host: it fetches the image,
writes what is in memory to disk (`CHECKPOINT`), tells PgBouncer to `PAUSE` (the open
transactions finish, every new query waits), makes the container anew, waits for Postgres and
tells PgBouncer to `RESUME`. An application sees a wait of a few seconds. `PAUSE` waits for
the longest open transaction and holds everybody else meanwhile, so it is given up after
`db_pause.wait` (8) seconds and tried again `db_pause.between` (20) seconds later,
`db_pause.tries` (15) times (`vars/stacks/db/vars.yaml`); then the deploy fails and nothing
was restarted. To restart without the hold, run the workflow with `unheld`
(`-e postgres_restart_unheld=true`): what is open then fails. Only what goes through PgBouncer
is held; Alloy's collector connects to Postgres itself and loses its connection.

The playbook sets a role's password only where the one it has is another: it tries the
password as an application would (`tasks/role_password.yaml`). The same password set again is
stored under a new salt, and PgBouncer then refuses every kept connection after the next
restart for 15 seconds (its `server_login_retry`).

Measured on 26 December 2026 on a laptop, with this stack's images and twelve clients writing
through PgBouncer during the restart; no committed row was lost in any run:

| Restart | Errors | Longest wait |
|---|---|---|
| as the playbook did it until that day | 614, over 15 s | 15 s |
| held, and every password set again after it | 799, over 15 s | 17 s |
| held, passwords left alone (the playbook now) | 0 | 1.7 s |
| the same with a transaction of 20 s open | 0 | 8.1 s, at the second try |

On the hosts, the same day: the first host's queries waited 5.0 seconds and andromeda's 6.3,
each at the first try. A request a second to the public API was answered throughout, the
slowest in 8 seconds, and no application logged a database error.

After 16.16 the three GIN indexes of the first host were made anew (`REINDEX INDEX
CONCURRENTLY`; its release notes name faults that could leave such an index wrong):
`ix_catalog_title_trgm` in `almonium` and `almonium_staging`, `lexicon.ix_entry_version_document`
in `almonium_lexicon`, under two minutes each. Andromeda has none.

A change of the `pgbouncer` service itself still drops every connection: nothing holds
queries for PgBouncer.

## PostgreSQL backups

The database role creates fresh custom-format dumps for every tenant marked
`backup: true`, then stores an encrypted restic snapshot in Backblaze B2. The
dumps are uncompressed (`-Z0`) and restic compresses them: a compressed dump
looks entirely new to restic's deduplication, so until December 2026 every night
uploaded about 650 MB of unchanged data. The
B2 key ID, key, and restic repository password are in the encrypted DB vault;
the bucket, schedule, and retention policy are in
`ansible/vars/stacks/db/vars.yaml` under `db_backup_defaults`. Initialize new
repositories separately before the first run. A failed repository read stops
the job and records restic's error in the service journal.

The `db-backup.timer` runs daily at 03:15 server time with up to ten minutes of
random delay. It keeps the newest local dump per database (the history is in
restic, and seven uncompressed dumps of each would fill the disk) and retains seven daily,
four weekly, and three monthly remote snapshots. Three months is a promise, not
a default: the public account-deletion page and the Privacy Policy tell users a
deleted account leaves the backups within 90 days. With three monthly
snapshots it is gone from all of them within about 62 days. Raising `keep_monthly` means changing those pages first.
Each snapshot includes the dumps finished during that run and the folders listed under
`db_backup_defaults.folders` (since 23 December 2026: the studio's original book files,
`/home/almonium/studio/prod/media`). Retention groups
the `postgres-dumps` snapshots by host so older directory snapshots age out
under the same policy as the new snapshots.

Each successful run writes `db_backup_last_success_timestamp_seconds` to
`/var/lib/node-exporter-textfile/db_backup.prom`; Alloy's textfile collector
ships it, and "Database backup overdue" fires when it is over 26 hours old or
missing.

To inspect or force a backup on the DB host:

```bash
ssh oci 'sudo systemctl list-timers db-backup.timer --no-pager'
ssh oci 'sudo systemctl start db-backup.service'
ssh oci 'sudo journalctl -u db-backup.service -n 50 --no-pager'
```

To restore, read a dump out of the newest snapshot and load it. The first command runs on
the DB host, so the B2 keys stay there; `restic snapshots` in its place lists what there is:

```bash
ssh oci 'sudo systemd-run --quiet --pipe --wait -p EnvironmentFile=/etc/db-backup.env \
  -p Environment=HOME=/root restic dump --no-lock latest /opt/db/backups/<name>_<time>.dump \
  | zstd -1' | zstd -d > <name>.dump
createdb <name> && pg_restore -d <name> -j 2 <name>.dump   # PostgreSQL 16; create the roles first
```

Restore drill, 23 December 2026: all six databases were read back from B2 onto the laptop
and loaded into an empty PostgreSQL 16 without an error. The files matched the originals byte
for byte, and every table's row count matched the live database apart from what had been written
since. The two large ones took about seven minutes to download and four to load; the studio's
book files were restored too and were identical.

The same bucket holds the laptop's separate restic repository,
`almonium-books-laptop`. The Studio's `laptop-backup` job now stores unfinished
or unconfirmed book editions and their restore dependencies, including source
files and paid answers. It keeps seven daily, four weekly and twelve monthly
snapshots. Studio's `docs/SYNC.md`, “Backups”, describes the selection and
restore drill. Server retention operates on `almonium-postgres` alone.

The server's `laptop-backup-check.timer` lists the laptop repository's snapshot
metadata in B2 hourly and publishes the latest upload time through Alloy.
Grafana's **Laptop backup overdue** warns if the latest snapshot is over
36 hours old or the metric is missing. The check runs while the laptop is offline
and uses B2 list requests. For failures, check the laptop's
`journalctl --user -u almonium-backup.service` and the server's
`journalctl -u laptop-backup-check.service`.

The restic password is required to restore data. Keep it in a password manager
as well as the encrypted vault; it cannot be recovered from Backblaze.

## Operating it

For routine changes, modify the relevant Compose definition, Ansible playbook,
or vars file; commit and push to `main`. The path-filtered workflow applies the
affected shared/personal stack. Run a workflow manually from GitHub Actions
when a redeploy is needed without a source change.

Before changing encrypted values, use the corresponding vault ID and retain the
existing vault label. Install Ansible dependencies with:

```bash
ansible-galaxy collection install -r ansible/requirements.yaml
```

### Editing Vault values

Ansible Vault encrypts the complete YAML file. For example, FamSub production
uses the `fam_sub_prod` Vault ID:

```bash
# Generic form
EDITOR=nano ansible-vault edit --vault-id <vault-id>@prompt <encrypted-vault-file>

# Almonium production (most commonly used)
EDITOR=nano ansible-vault edit --vault-id almonium_prod@prompt \
  ansible/vars/apps/almonium/vault.prod.yaml

# Almonium staging
EDITOR=nano ansible-vault edit --vault-id almonium_staging@prompt \
  ansible/vars/apps/almonium/vault.staging.yaml

# Almonium shared
EDITOR=nano ansible-vault edit --vault-id almonium_shared@prompt \
  ansible/vars/apps/almonium/vault.shared.yaml

# FamSub production
ansible-vault view --vault-id fam_sub_prod@prompt \
  ansible/vars/apps/fam_sub/vault.prod.yaml
EDITOR=nano ansible-vault edit --vault-id fam_sub_prod@prompt \
  ansible/vars/apps/fam_sub/vault.prod.yaml
```

Vault IDs and their encrypted files are:

| Vault ID | Encrypted file |
| --- | --- |
| `almonium_prod` | `ansible/vars/apps/almonium/vault.prod.yaml` |
| `almonium_staging` | `ansible/vars/apps/almonium/vault.staging.yaml` |
| `almonium_shared` | `ansible/vars/apps/almonium/vault.shared.yaml` |
| `fam_sub_prod` | `ansible/vars/apps/fam_sub/vault.prod.yaml` |
| `secundor_prod` | `ansible/vars/apps/secundor/vault.prod.yaml` |
| `db` | `ansible/vars/stacks/db/vault.yaml` |
| `rabbitmq` | `ansible/vars/stacks/rabbitmq/vault.yaml` |

The Vault ID is the final field in the encrypted file's first line, which
starts with `$ANSIBLE_VAULT;`. Test canaries under `ansible/vault_canaries/`
also use the IDs `all`, `prod`, and `staging`; they are not application
configuration files.

For example, to edit another operational vault:

```bash
EDITOR=nano ansible-vault edit --vault-id db@prompt ansible/vars/stacks/db/vault.yaml
EDITOR=nano ansible-vault edit --vault-id rabbitmq@prompt \
  ansible/vars/stacks/rabbitmq/vault.yaml
```

If the password is stored in a local, permission-protected file, replace
`@prompt` with `@~/.ansible/vault-fam-sub-prod` (and use the same file when
running the relevant playbook). The other Vault IDs are the labels in the
first line of each encrypted file, such as `db`, `rabbitmq`,
`almonium_prod`, and `almonium_staging`.

To add a value, first add its key to the matching `*.schema.yaml` with an empty
string, then run `ansible-vault edit` and add the real value to the encrypted
`vault*.yaml`. Never put the real value in the schema, a command-line argument,
or shell history. After editing, verify that the encrypted file still opens:

```bash
ansible-vault view --vault-id fam_sub_prod@prompt \
  ansible/vars/apps/fam_sub/vault.prod.yaml >/dev/null
```

## Bootstrapping a new host

Before the first deployment, use the bootstrap playbook once from the machine
that can SSH to the fresh host with a sudo-capable provisioning account:

```bash
cd ansible
ansible-galaxy collection install -r requirements.yaml
ansible-playbook -i inventory/hosts.ini playbook-bootstrap-host.yaml \
  -e target_host=<inventory group> -e ansible_user=<provisioning-user> --become
```

`target_host` is the inventory group of the host (`almonium` when left out). The
inventory names the `almonium` user for every host, because every later playbook logs
in as it; the bootstrap is the one run that logs in as somebody else.

It installs Docker (including Compose) and Git, creates the `almonium` user,
adds it to the `docker` group, lets it take root without a password (the
pipelines have none to give), copies the provisioning user's authorized SSH
keys by default, creates the required state directories, creates
`proxy-net`, `db-net`, and `broker-net`, opens ports 80 and 443 in the host's
own firewall where the image rejects them (Oracle's Ubuntu does), and sets up
the swap file, the journal limit and the daily image clean-up. A second run
changes nothing. It was run against an empty host for the first time on
24 December 2026 (andromeda). Set
`-e bootstrap_copy_authorized_keys=false` when the `almonium` user's SSH keys
are managed separately.

The database and RabbitMQ roles also ensure Docker is installed and running,
so existing hosts remain deployable without first running the bootstrap.

## More than one host

The inventory has a group for each host (`almonium`, `andromeda`, `altair`). Which host an application
lives on is written once, in `ansible/group_vars/all/vars.yaml` (`app_hosts`): the database
and RabbitMQ playbooks create on a host only the databases, read-only roles and broker logins
of the applications listed for it, and back up only those. What else differs on a host is
beside the stack's own settings (`db_backup_by_host` in `vars/stacks/db/vars.yaml`: its own
restic repository, no check of the laptop's backup).

Every host playbook (bootstrap, DB, RabbitMQ, infra checkout, monitoring, the dictionary's
workspace, the studio) runs against `almonium` unless another group is named with
`-e target_host=<group>`. A push still deploys to the first host only; the workflows "Deploy
Traefik", "Deploy Monitoring", "Deploy Postgres DB" and "Set Up Lexicon Workspace", and the
studio's "Prod Pipeline", take the host as an input when run by hand. A change to the
database stack (`services/postgres/**`) is therefore deployed twice: the push does the first
host, and "Deploy Postgres DB" with `host=andromeda` does the studio's. Both restart Postgres
when its container's settings changed, while PgBouncer holds the queries ("PostgreSQL
settings and restarts"). The RabbitMQ playbook has no such input yet, so a
second host gets it from a machine that holds the vault passwords, as it can the database:

```bash
cd ansible
ansible-playbook -i inventory/hosts.ini playbook-deploy-db.yaml -e target_host=andromeda \
  --vault-id db@<file>
ansible-playbook -i inventory/hosts.ini playbook-deploy-rabbitmq.yaml -e target_host=andromeda \
  --vault-id rabbitmq@<file> --vault-id almonium_prod@<file> --vault-id almonium_staging@<file>
```

The DB playbook creates the host's restic repository when the bucket has none under its
prefix. Andromeda was set up this way on 24 December 2026, for the studio.

The studio's playbook takes the host the same way, and a second switch for a host that is
not serving yet:

```bash
ansible-playbook -i inventory/hosts.ini playbook-deploy-almonium-studio.yaml \
  -e target_host=andromeda -e studio_standby=true \
  -e deploy_environment=prod -e deploy_image_digest=sha256:<digest> \
  -e deploy_gh_actor=<user> -e deploy_gh_token=<token that can read packages> \
  --vault-id almonium_shared@<file> --vault-id almonium_prod@<file>
```

One host's studio does the work, and `group_vars/all/vars.yaml` names it
(`studio_live_host`). On any other host the studio's playbook starts the web container
alone, whatever it is passed: no worker takes a job, no planner starts a book, nothing is
published. The workspace playbook installs everything there and leaves every timer and
service of the dictionary stopped, and the AI plan metrics are read only on the live host.
Two hosts working at once would pay for, write and publish the same things twice, so this
is decided in one line of the repository and not by remembering a switch.
`studio_standby=true` asks for the web container alone on the live host too. The deploy checks the new slot on the host itself,
through the host's Traefik and under the public name with the certificate checked, so it
passes while DNS still points at the other host. The account the plan containers run as is
looked up on the host (`deployments.prod.plans.owner`), not written as a number.

A release is live when the route is switched: from then the public name answers with
`X-Almonium-Revision`, the commit the routed image was built from (its
`org.opencontainers.image.revision` label), and the studio's `wait-for-release` reports on
that header and does not wait for the rest. The rest is tidying, and it runs side by side
since 25 December 2026: the previous slot's containers are told to stop all at once, each
with its own allowance, while the reserve is brought to the release, and the play waits for
them at the end. One at a time they took a minute or more of every release.

## The reserve: workers on another host

The studio's host has four cores, and its single questions (a dictionary writer's word, which
meaning a book sentence shows) and its book jobs are limited by them, not by the plans. A host named in
`studio_reserve_hosts` (`ansible/group_vars/all/vars.yaml`; `almonium` since 24 December
2026, at the owner's word: "this is a reserved capacity") lends its processors:

- **One source of truth.** The reserve keeps no studio. Its workers take from the live
  studio's queues and write each answer to the live studio's database. Nothing is carried
  back by a timer. `almonium_studio_asks_reserve_prod` takes single questions (`asks`), and
  since 25 December 2026 `almonium_studio_plans_reserve_prod_r<time>` takes book jobs
  (`plans`), at the owner's word ("book jobs on old server too"), and
  `almonium_studio_aligner_reserve_prod` sentence alignment (`alignment`). Since 26 December
  2026 `almonium_studio_text_reserve_prod` takes what follows a change of an edition's text
  (`text`: its sentences, its word counts, the checks of its text), which the live host's
  `worker` also takes beside its ordinary queue. Those jobs are processor work on the
  database alone, and had filled the live host while the reserve stood nearly idle.
- **Book jobs across a release.** As on the live host, each release starts a book-job worker
  of its own on the reserve and tells the earlier one to take nothing new and finish; at most
  `plans_finishing_max` finish at a time. The newest is the one at work; do not remove an
  older one. The reserve has no Studio disk. Only the main host's batch worker
  consumes `plans-local` (`LOCAL_PLAN_QUEUE`) for scheduled metadata detection and
  retries. A reader's first import sends that step to `asks-live` alongside Almo,
  Daily Read and interactive lookups. The live worker takes no batch queues.
  The book-job worker keeps the live studio's switches (the summary job does nothing where
  `BOOK_SUMMARIES_AUTO` is off); the question worker has them off.
- **The reserve first.** Both workers set `QUEUE_CONSUMER_PRIORITY`
  (`studio.shared.reserve.consumer_priority`): the queue gives a job to the reserve while it
  has a free place, and to the live host's own workers when the reserve is full. Without it
  the queue shares by free places and the live host, with more of them, kept three jobs in
  five while the reserve stood nearly idle (24 December 2026). Tried on a scratch queue
  first: twelve jobs sent one after another all went to the worker with the number; a burst
  larger than its places spilled over to the other. 0 goes back to even sharing.
- **What a broken tunnel costs.** The jobs in hand on the reserve fail when the tunnel drops
  (their database connection goes with it): their calls are marked cut off and asked again,
  and a production that has started too many times is held until `requeue_held`. A question
  is seconds; a book job can be an hour of a plan. The owner took that risk for the
  processors. The tunnel is restarted by systemd and the workers reconnect by themselves.
- **The tunnel.** `almonium-studio-reserve-tunnel.service` on the reserve host keeps an SSH
  connection to the live host that puts its RabbitMQ and PgBouncer on the reserve's own
  loopback (`studio.shared.reserve.broker_port`, `.db_port`). Its key
  (`~/.ssh/studio_reserve_key`, made on the reserve host and never copied) is accepted by the
  live host for those two forwarded ports and nothing else: no shell, no command, and only
  from the reserve host's address.
- **Its own sign-ins.** The plans are signed in on the reserve host by the owner, in the same
  folders as on the live host (`~/.local/share/almonium-factory-pilot`):
  `CODEX_HOME=<folder>/codex-home <folder>/bin/codex login --device-auth`, the same for
  `codex-family`, and `CLAUDE_CONFIG_DIR=<folder>/claude-almo ~/.local/bin/claude auth login`,
  the same for `claude-family`. Never copy a sign-in from the live host and use it: a copy is
  the same session, and the first of the two hosts to renew it signs the other out. And where
  a folder already holds a copy, move its `auth.json` (Codex) out before signing in: `codex
  login` revokes the session it finds in the folder, and on 24 December 2026 that signed the
  live host's Codex out for eleven minutes (21:11 to 21:22 UTC; 187 questions refused, 17
  productions held and started again, nothing charged). The Claude sign-ins made the same
  way did not harm the live host's. Google's
  (`agy`) is the exception and may be copied. The accounts are the same as the live host's, so
  the reserve adds processors, not allowance.
- **How many.** The server's load decides (above, "How many at once"). `ask_places`,
  `plan_places`, `align_places` and `text_places` under `studio.shared.reserve` in
  `ansible/vars/apps/studio/vars.yaml` are the most of each; 0 removes that worker, a book
  job in hand first being finished, and leaves the tunnel. The containers have a quarter of
  the processor share of everything else on that host, so the site, the backend and the
  dictionary go first.
- **Another server.** It needs no database, no queue, no studio disk and none of the
  dictionary's data: the Wiktionary index and the word lists stay in the workspace on the
  live host, where a writer chooses the word and builds the question, and a lending host
  only runs the model call. It finds its own number of places; there is nothing to divide.
  As done for `altair` on 25 December 2026, in this order:
  1. A group for it in `ansible/inventory/hosts.ini`, and the bootstrap playbook
     ("Bootstrapping a new host": Docker, the `almonium` account, swap).
  2. The model programs, copied from a host that has them, with the folders the sign-ins go
     in made empty: `~/.local/share/almonium-factory-pilot` (`bin/` copied; `codex-home`,
     `codex-family`, `claude-home`, `claude-family`, `home`, `work` empty, modes as on the
     other hosts; `claude-almo` a link to `claude-home`),
     `~/.local/share/claude/versions/<version>` with `~/.local/bin/claude` linking to it, and
     `~/.local/bin/agy`. Google's sign-in (`home/.local/share/almonium-agy`) is copied with
     them; no other sign-in is.
  3. The owner signs the plans in there (above, "Its own sign-ins").
  4. The host's public keys in the studio's `.github/workflows/reusable-deploy.yaml`
     (`known_hosts`), read over a connection whose key is already trusted.
  5. Only then its group in `studio_reserve_hosts`. From that line on every release of the
     studio starts workers there, and the queue gives them work first: a host named there
     before its plans are signed in fails every job it is given ("Not logged in"). The first
     run makes the tunnel's key on the host and has the live host accept it.
  6. The studio's "Prod Pipeline" with `reserve_only`, then the checks below at the first
     real release: `docker inspect <container> --format '{{.Config.User}}'` is that host's
     own account number, and the new workers' logs hold no "Not logged in".
- **How it is released.** `ansible/tasks/studio-reserve.yaml`, included by the studio's
  playbook: every release of the studio brings the reserve to the same image afterwards, and
  a reserve that cannot be reached does not fail the release. To change the number of places
  or start it without releasing the studio, run the studio's "Prod Pipeline" by hand with
  `reserve_only` and the digest production runs
  (`docker inspect <web container> --format '{{.Config.Image}}'` on the live host).
- **To stop it at once:** `docker stop almonium_studio_asks_reserve_prod` on the reserve host
  (it finishes the questions in hand, five minutes at most); the questions stay with the live
  host's own workers. Set `ask_places` to 0 to keep it off. For book jobs,
  `docker stop --time 21600 <newest almonium_studio_plans_reserve_prod_r…>` lets the jobs in
  hand finish; `plan_places` 0 keeps it off.

## Moving to a new server

Every timer, script and service on the host is installed from a repository; nothing
is set up by typing on the server. Keep it so: a new timer or script goes into a
role or playbook here first. (Checked against the live host on 23 December 2026.)

### What sets up what

| On the host | Comes from |
| --- | --- |
| Docker, the `almonium` user, networks, swap, journal limit, daily image clean-up (`docker-cleanup.timer`) | `playbook-bootstrap-host.yaml` |
| PostgreSQL, PgBouncer, `db-backup.timer`, `laptop-backup-check.timer` | `playbook-deploy-db.yaml` |
| RabbitMQ; Traefik; Alloy and `almonium-ai-plans-metrics.timer` | `playbook-deploy-rabbitmq.yaml`; workflow "Deploy Traefik"; `playbook-deploy-monitoring.yaml` |
| The dictionary's writers, sync, publish, repair and status timers, and the daily removal of old Gemini sessions | `playbook-setup-lexicon-workspace.yaml`, units in `ansible/files/lexicon/` |
| The applications and sites | the `playbook-deploy-*` of each, run by its repository's pipeline |
| Wordle bot and the voice bots | plain `docker run` in the workflows of `okuzan/wordle-bot`, `okuzan/lb-voice-bot`, `okuzan/detroit-voice-bot` |

To see what a host has and compare: `ls /etc/systemd/system/*.timer /usr/local/sbin /etc/tmpfiles.d`.

### What has to be copied or restored

No playbook brings these back:

| What | Where | How |
| --- | --- | --- |
| All databases (`backup: true` tenants) | restic in Backblaze B2 | restore the newest `almonium-postgres` snapshot, `pg_restore` each dump |
| Dictionary entries | `almonium-lexicon-data` on GitHub | the workspace playbook clones it |
| The studio's original book files | `/home/almonium/studio/prod/media` | copy, or restore from the same `almonium-postgres` snapshot |
| Sign-ins of Codex, Claude and Gemini, and those programs | `~/.local/share/almonium-factory-pilot`, `~/.local/bin`, `~/.local/share/claude` | copy, or sign in again |
| Release downloads | `~/secundor/downloads`, `~/eonkeep/downloads` | copy |
| Small site data | `~/voices`, `~/wordle-bot-data`, `~/cosmos/data`, `~/syncthing/config` | copy |
| Emby's settings and the media library | `/var/lib/emby`, `~/media` | copy (about 16 GB) |
| Certificates | `~/infra/traefik/acme.json` | copy, or let Traefik ask for new ones |
| The key for the entries repository | `~/.ssh/lexicon_data_key` | the playbook makes a new one; register it as a deploy key on that repository |

The Wiktionary index is rebuilt by the workspace playbook when it is missing.

### Settings no repository holds

Found when andromeda was set up (24 December 2026). They are made by hand in a web
console, so write here what was chosen:

| What | Where | Value |
| --- | --- | --- |
| The cloud's own firewall | Oracle Cloud, the instance's subnet, its security list | inbound TCP 22, 80 and 443 from anywhere |
| The boot disk's size | Oracle Cloud, the instance's boot volume | 100 GB on both hosts (the default of 47 GB does not hold the studio's database and its nightly dump) |
| DNS records | Porkbun, domain `almonium.com` | one A record for each public name, pointing at the host that serves it |
| Traefik's DNS keys for certificates | GitHub secrets of this repository (`PORKBUN_*`) | not in a vault: a host's Traefik gets them from the workflow "Deploy Traefik" |
| The key for the entries repository | GitHub, `almonium-lexicon-data`, deploy keys | one write key for each host that has the workspace |

The two hosts are in two Oracle accounts whose private networks have the same numbers, so
they cannot be joined: what one host asks the other goes over the public names and HTTPS.

### Order

1. Open ports 22, 80 and 443 in the cloud's own firewall, and grow the boot disk.
2. Put the new address in `ansible/inventory/hosts.ini`, and in the host variable or
   secret of every repository that deploys here, the bots' included.
3. Run the bootstrap above, then the DB and RabbitMQ playbooks, `playbook-sync-infra.yaml`,
   and the Traefik and monitoring workflows with the host named.
4. Stop the applications and the dictionary's timers on the old host, run
   `db-backup.service` there once more, and restore that snapshot on the new one.
5. Copy the folders in the table, run "Set Up Lexicon Workspace", then deploy each application.
6. Point DNS at the new host, check the sites, and only then stop the old one. Two hosts must
   not run the backup of the same databases or the dictionary's timers at once.

Steps 1 to 3 were first run on an empty server on 24 December 2026 (andromeda), and the
studio alone was moved there that day; what that found is fixed in the roles, and its own
order, which also carries the queue, is the next section. The other applications have not
been moved.

## Moving the studio to another host

The studio, its database, its queue and the dictionary's writers move together; the backend
and the dictionary service stay where they are and are reached over HTTPS. Done on
24 December 2026, from almonium to andromeda: the studio was away for 17 minutes
(17:08 to 17:25 UTC) and nothing queued was lost.

The two hosts cannot log in to each other, so everything that goes from one to the other is
piped through the machine the move is run from (`ssh old '...' | ssh new '...'`).

### Days before: prepare the new host

Nothing on the old host changes, and the studio keeps working there.

1. Name both hosts in `app_hosts.almonium_studio`; leave `studio_live_host` as it is.
2. Bootstrap, DB, RabbitMQ and `playbook-sync-infra.yaml` with `-e target_host=<new>`.
   Workflow "Deploy Traefik" with the host named: it asks for the certificate over DNS, so
   it has one before any name points at the host.
3. Restore the newest snapshot of the old host and load the studio's database, to have a
   copy to look at ("PostgreSQL backups"). Measured: 6.6 GB from the bucket in 74 seconds.
4. The studio's "Prod Pipeline", run by hand with the new host: the web container alone, on
   the restored copy. It answers under the public name on the host itself
   (`curl --resolve studio.almonium.com:443:127.0.0.1 https://studio.almonium.com/healthz/`).
5. "Deploy Monitoring" and "Set Up Lexicon Workspace" with the host named. The second builds
   the Wiktionary index and starts no timer. It makes the host's key for the entries
   repository (`~/.ssh/lexicon_data_key.pub`); register it as a write deploy key of
   `almonium-lexicon-data` and run the workflow again.
6. Copy the programs of Claude and Gemini (`~/.local/bin`, `~/.local/share/claude`). The
   sign-ins are copied at the switch, after the old host's workers stopped, so that no token
   is renewed in two places.

Do not point DNS at the new host before the switch: the backend reads books from the public
name, so readers get the restored copy from that moment.

### The switch

Agree a time with whoever else works on the studio: no push to its repository or this one,
and no job started by hand, until it is over.

1. Stop whatever asks the old host from outside: a laptop's question worker
   (`systemctl --user stop almonium-asks-laptop`, then `almonium-asks-tunnel`).
2. On the old host, stop the dictionary's timers and what they started:

   ```bash
   sudo systemctl disable --now almonium-lexicon-{writers,data-sync,publish,repair,books,status}.timer \
     almonium-lexicon-wanted.service
   sudo systemctl stop almonium-lexicon-publish.service almonium-lexicon-repair.service \
     almonium-lexicon-writers.service 'almonium-lexicon-writer@*.service'
   ```

   Let a running `almonium-lexicon-data-sync.service` end; its push need not succeed, the
   folder is copied whole in step 9.
3. On the old host, stop every studio container but the web one (`almonium_studio_prod_<slot>`).
   The question workers finish the calls they hold; a plans job runs for hours, so waiting
   for it gains nothing: it is given back to the queue and goes on from what it had finished.

   ```bash
   web=$(docker ps --format '{{.Names}}' | grep -E '^almonium_studio_prod_(blue|green)$')
   all=$(docker ps --format '{{.Names}}' | grep '^almonium_studio_' | grep -v -x "$web")
   docker stop --time 20 $(echo "$all" | grep planner)
   docker stop --time 330 $(echo "$all" | grep _asks_) &
   docker stop --time 60 $(echo "$all" | grep -E '_(worker|live|sync|aligner)_|_plans_' | grep -v asks) &
   wait
   ```

4. Carry the queue. The jobs that wait are messages in the old host's RabbitMQ and are in
   no dump; a job the database calls "queued" whose message is gone waits for ever. With no
   consumer left, copy them out through the web container (they stay in the old queue too):

   ```bash
   queues=$(docker exec rabbitmq rabbitmqctl -q list_queues -p /almonium_studio_prod name messages \
     | grep -v 'celeryev\|pidbox\|^name' | awk '$2>0 {print $1}' | paste -sd,)
   docker exec -i -e MOVE_QUEUES=$queues $web python manage.py shell < ansible/files/studio-move/queue_out.py
   docker cp $web:/tmp/queue.dump /tmp/queue.dump     # then carry the file to the new host
   ```

5. Stop the web container, then send the database straight across (8.1 GB in 3.5 minutes;
   the nightly backup would take 12):

   ```bash
   ssh old 'bash -o pipefail -c "docker exec postgres pg_dump -U postgres -Fc -Z0 almonium_studio | gzip -1"' \
     | ssh new 'bash -o pipefail -c "gunzip | sudo tee /opt/db/backups/moved.dump > /dev/null"'
   ```

   Meanwhile copy `/home/almonium/studio/prod/media`, the sign-ins
   (`~/.local/share/almonium-factory-pilot`) and `~/.gemini`, `~/.codex`, `~/.claude`,
   `~/.config/antigravity` with `tar` through the same kind of pipe.
6. On the new host, stop the standby, delete the queues of its vhost (the standby may have
   queued something), and load the dump over the copy (9 minutes):

   ```bash
   docker exec postgres psql -U postgres -v ON_ERROR_STOP=1 \
     -c 'DROP DATABASE almonium_studio WITH (FORCE)' \
     -c 'CREATE DATABASE almonium_studio OWNER almonium_studio_prod' \
     -c 'REVOKE ALL ON DATABASE almonium_studio FROM PUBLIC' \
     -c 'CREATE ROLE studio_reader LOGIN'      # the dump grants to it; skip if it exists
   docker exec postgres pg_restore -U postgres -d almonium_studio -j 4 /backups/moved.dump
   ```

   Compare a few counts with the old host before going on, then delete the dump.
7. Here, set `studio_live_host` to the new host and push. Run the studio's "Prod Pipeline"
   by hand with the new host and the image digest the old host ran
   (`docker inspect <web> --format '{{.Config.Image}}'`): no build, the whole studio is up
   two minutes later.
8. Put the carried jobs into the new queue, once the workers there have declared it:

   ```bash
   docker cp /tmp/queue.dump almonium_studio_prod_<slot>:/tmp/queue.dump
   docker exec -i almonium_studio_prod_<slot> python manage.py shell < ansible/files/studio-move/queue_in.py
   ```

9. Copy `data`, `almonium-lexicon-data` and `writers` of `/home/almonium/lexicon` whole, over
   what the workspace playbook cloned (move that aside first). 1.4 million files took
   17 minutes, and git reads every one of them once afterwards (25 minutes; run
   `git status` there and wait for it). Then "Set Up Lexicon Workspace" for the new host:
   the timers start now. "Deploy Monitoring" for both hosts (the plan metrics move), and
   "Install Studio diagnostics reader".
10. Make the new host the default of the studio's release workflows and of the workflows
    here that name a host, so that a push goes there.
11. A laptop's question worker: point `ASKS_HOST` at the new host and start it again.

### Afterwards, on the old host

Take the old host off `app_hosts.almonium_studio` and run its DB playbook: the studio's
database stops being backed up there. No playbook removes what is left, so remove by hand:
the studio's stopped containers and `~/deploy_slots/almonium-studio_prod/blue` and `green`,
its route file in `~/traefik_dynamic`, the database `almonium_studio` with its roles
(`almonium_studio_prod`, `studio_reader`, and `almonium_studio_lexicon_prod`, which read the
dictionary for it), its last dump in `/opt/db/backups`, the broker's vhost
`/almonium_studio_prod` and its login, the unit files `almonium-lexicon-*` in
`/etc/systemd/system`, and `/home/almonium/lexicon` and `/home/almonium/studio/prod/media`
once the new host has been backed up.
While the old host is the reserve (section above), keep `~/.local/share/almonium-factory-pilot`,
`~/.local/bin`, `~/.local/share/claude`, `~/deploy_slots/almonium-studio_prod/reserve` and
`/home/almonium/studio/prod/models`, which the reserve's alignment worker reads.

Done for `almonium` on 26 December 2026, on the owner's word, after these checks: the old
database had not been written since 17:08 UTC on 24 December; the new host's database and
media were in its own nightly backup of 25 December; every folder of the old dictionary
workspace had as many files on the new host or more, and the two entries it alone held are
in the new host's history, rewritten. The old host's nightly snapshots of the studio's
database up to 25 December stay in its backup for as long as the retention keeps them.
