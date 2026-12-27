# Repository workflow

## Answer first, then build

When the owner's message asks a question, answer it before doing anything
else. The answers come first in the reply, in plain words, one for each
question asked, and only then does the work start. A message that both asks
and tells ("why three? put it in one place") gets its answers first and the
change second. Do not answer by pointing at a change you are about to make,
and do not leave a question for the summary at the end of the work. (The
owner, 5 December 2026: five questions went unanswered while an
implementation ran.)

## Almonium application boundaries

This repository owns the operational platform for neighboring application
repositories, not their source-level configuration contracts:

- `../almonium-be` owns the Spring Boot application, its environment-variable
  bindings/validation, `.env.template`, Liquibase changes, and backend GitHub
  Actions. Its CI builds the ARM64 image and invokes
  `ansible/playbook-deploy-almonium-be.yaml` for deployment.
- `../almonium-fe` owns the Angular client, API contract consumption, and
  browser-facing environment configuration. Its CI builds the ARM64 image and
  invokes `ansible/playbook-deploy-almonium-fe.yaml`.
- `../almonium-mobile` owns the Expo SDK 54 React Native client for iOS and
  Android. It consumes the backend with Firebase ID-token bearer
  authentication and is distributed through native/Expo build and release
  tooling; it is not currently deployed as a server container by this
  repository. Keep mobile public configuration in that repository and do not
  place native provider secrets or mobile app credentials in infra vaults
  unless a future release workflow explicitly requires them.

For an application configuration-key change, coordinate a separate commit in
the relevant application repository for its binding/template and a focused
infra commit for the Compose/Ansible mapping, applicable vault schema, and
encrypted vault value. Do not invent application variables solely in infra, do
not add secrets to an application template, and never expose decrypted vault
contents in source, logs, or tickets. Read the target repository's `AGENTS.md`
before editing it.

- Application deploy playbooks and templates take effect only when the relevant
  application deployment is run; coordinate that rollout rather than assuming
  an infra push redeploys an application.
- Production and staging share one Oracle Cloud ARM host but have separate
  application containers, database users/databases, RabbitMQ users/vhosts, and
  encrypted environment values. Preserve this isolation when editing shared
  topology.
- Treat SSH access as an operations/debugging mechanism, not standing
  authorization for an ad-hoc production deployment. Use the reviewed GitHub
  Actions/Ansible path unless the user explicitly requests an operational
  intervention.

## Grafana alerts and dashboards

The alert rules, contact point, notification policy and dashboard of the
Grafana Cloud stack (https://almonium.grafana.net) are kept as files in
`grafana/`. To change an alert, edit the file there and push it:

```bash
GRAFANA_TOKEN=$(cat ~/.config/grafana-mcp/token) grafana/apply.sh
```

- The token belongs to the `claude-code` service account (Editor). The same
  value is `GRAFANA_SA_TOKEN` in `../almonium-be/.env`. Never print it.
  `GRAFANA_TOKEN` in that `.env` is a Grafana Cloud access-policy token and
  does not work against this API.
- No workflow runs `apply.sh`: a pushed change reaches Grafana only when the
  script is run. Run it, then commit and push the files.
- Rules live in `grafana/alerting/rules-critical.json` and
  `rules-warning.json` (folder `Almonium`); each file is one rule group and is
  replaced as a whole. Keep `execErrState: KeepLast` on new rules.
- A warning mails when it starts and never when it ends, and more of the same
  alert waits an hour (`contact-point-warnings.json`, the `warning` route in
  `notification-policy.json`). A critical alert also mails when it is over. A
  used-up AI plan has no alert: it is normal, and the Studio dashboard shows it
  (the owner, 27 December 2026).
- An edit made in the Grafana UI is overwritten by the next run. Copy it back
  into the file first.
- The script calls the Grafana API over HTTPS, so an agent sandbox must allow
  network access (Codex: `sandbox_workspace_write.network_access = true`).

After completing a requested implementation and relevant verification, stage only
the files changed for that task and create a focused commit. Do not include
unrelated working-tree changes or amend an existing commit unless explicitly
asked. Report the commit hash in the handoff.

Push when done. After a verified commit, push it to `main` without asking
first: the owner wants finished work deployed, and a commit left local slows
everyone down. A push also carries any other unpushed commits on `main`; that
is expected. If the remote moved, rebase onto it and push. Stop to ask only
when you know the push would ship something broken or half-done. Never
force-push a shared branch.

Leave changes uncommitted only when the user explicitly asks for that, or when
the work is blocked or awaiting a material user decision.
