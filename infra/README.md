# infra

Terraform for Eng Pulse's Hetzner hosting. Stack lives in `infra/hetzner`: a
cx23 box, a 10 GB volume for Postgres data, a firewall, Cloudflare DNS records
for `eng-pulse.tsvetkov.org` and `api.eng-pulse.tsvetkov.org`, and cloud-init
that lays down `/opt/pulse/docker-compose.yml` (Caddy → pulse-api →
Postgres) plus a systemd unit and nightly backup cron.

## Running locally

State is stored remotely in GCS (`gs://tsvet01-terraform-state`, prefix
`hetzner`), created once outside Terraform — see `hetzner/backend.tf`.
Authenticate to GCS and export the provider tokens before running any
command:

```bash
gcloud auth application-default login
export HCLOUD_TOKEN=...
export CLOUDFLARE_API_TOKEN=...
export TF_VAR_cloudflare_zone_id=...
export TF_VAR_admin_cidr=...        # your IP/32, e.g. 203.0.113.7/32
export TF_VAR_ssh_public_key="$(cat ~/.ssh/id_ed25519.pub)"

cd infra/hetzner
terraform init
terraform plan
terraform apply
```

cloud-init only *enables* `pulse.service`; on the very first boot the stack
is started by the first CI `deploy-api` run (it writes `.env` then
`docker compose up -d`); every later reboot starts it via systemd.

Without credentials (e.g. in CI or for a quick syntax check), validate the
stack without touching the backend or any provider API:

```bash
cd infra/hetzner
terraform fmt -recursive
terraform init -backend=false
terraform validate
```

## Terraform provisions, CI deploys

Terraform's job stops at the box existing: server, volume, firewall, DNS,
and the cloud-init payload that installs Docker and seeds
`/opt/pulse/docker-compose.yml`. It does **not** push application releases.
Once the host is up, GitHub Actions CI owns deploys — it builds and pushes
the `pulse-api` image, syncs `docker-compose.yml`, `Caddyfile` and
`backup.sh` from `infra/hetzner/files` to `/opt/pulse`, writes `.env`, and
runs `docker compose up -d`, then gracefully reloads Caddy's configuration.
Both named HTTPS hosts send `Strict-Transport-Security: max-age=31536000`;
the policy is host-only, without `includeSubDomains` or preload. Keep valid
HTTPS available for the advertised year, including during rollback. To
withdraw the policy, serve `max-age=0` over valid HTTPS; removing the header
alone does not clear browsers' cached policy.

Caddyfile-only changes require CI dispatch on `main` with `deploy_api=true`
and `deploy_agents=false`; Terraform does not update the running proxy.
The privacy policy at `https://eng-pulse.tsvetkov.org/privacy` lives in the
Caddyfile: update it, and its date, when the app or a provider changes what is
collected.
After release, check both HTTPS hosts for HSTS and HTTP-to-HTTPS redirects.
The server ignores later `user_data` drift
(`lifecycle.ignore_changes`), so editing those files never replaces the box;
to rebuild it on purpose use `terraform apply -replace=hcloud_server.pulse`. Re-running `terraform apply` should be a no-op
between infrastructure changes; it must never be part of the normal release
path.

## First deploy

For bootstrapping a brand-new box (state bucket creation, backup bucket and
service account, first `terraform apply`, first CI deploy), follow
[`docs/runbooks/phase0-setup.md`](../docs/runbooks/phase0-setup.md).

## Backup bucket

Nightly dumps go to `gs://tsvet01-pulse-backups-eu` in Frankfurt. The bucket
deletes them after 30 days by itself, so they expire even if backups stop. It
was created once by hand, from the repository root:

```bash
gcloud storage buckets create gs://tsvet01-pulse-backups-eu --project=tsvet01 --location=europe-west3 --uniform-bucket-level-access --public-access-prevention --lifecycle-file=infra/hetzner/backup-lifecycle.json
gcloud storage buckets add-iam-policy-binding gs://tsvet01-pulse-backups-eu --member=serviceAccount:pulse-backup@tsvet01.iam.gserviceaccount.com --role=roles/storage.objectAdmin
```

The `backup` job in **Actions → Pilot feed freshness** fails when the newest
dump is missing or too small, and GitHub emails you about the failed run. Then
read `/var/log/pulse-backup.log` on the server, fix the cause, run
`/opt/pulse/backup.sh` as `deploy`, and run the workflow again. The check does
not restore the dump.
