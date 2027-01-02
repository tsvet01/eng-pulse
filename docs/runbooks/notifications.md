# Push notifications

Pilot users are notified by push only (no email). The sender is a worker inside the API process, gated by `NOTIFY_PUSH_ENABLED` (default `false`). It reads the `notification_outbox` table, sends through APNs to each active iOS token of the user, and rechecks account, membership, preference and token before every send.

## Configure

Add all three secrets separately in the GitHub `production` environment; the flag itself lives in [`config/pilot-auth.json`](../../config/pilot-auth.json). These credentials are retained for daily delivery. The deployment combines them with the existing `PULSE_ENV` without changing its database password or pipeline token.

For compatibility, the three values may instead live in `PULSE_ENV`. A complete separate set takes precedence; a partial separate set fails validation rather than mixing credentials from different sources.

| Name | Value |
|---|---|
| `APNS_KEY_BASE64` | the APNs `.p8` key, base64 on one line |
| `APNS_KEY_ID` | key ID shown in Apple Developer |
| `APNS_TEAM_ID` | Apple team ID |

```bash
base64 -i AuthKey_XXXXXXXXXX.p8 | tr -d '\n' | pbcopy
```

Optional: `APNS_TOPIC` (default `org.tsvetkov.eng-pulse`), `APNS_PRODUCTION_URL`, `APNS_SANDBOX_URL`. Deploy validation requires the three secrets only while the flag is `true`, and the API refuses to start when the key is not a valid P-256 PEM.

## Enable

1. With the flag `false`, deploy and confirm `GET /healthz/notifications` returns 503 `{"reason":"disabled"}`. The `Pilot feed freshness` workflow accepts that state.
2. Set `NOTIFY_PUSH_ENABLED` to `true` in `config/pilot-auth.json`, merge and deploy. The endpoint returns 200 `{"reason":"current"}`; 503 reasons are `failed` (a push failed in the last 24 h), `backlog` (a pending push waited over 30 min) and `unavailable` (database error).
3. Pushes are queued when a new brief dated today is published or first imported. Existing imported history is not replayed. On a first enable there is nothing to release. Confirm receipt on a real device after the next 06:00 UTC brief becomes available.

On a re-enable, rows still `pending` from before the flag was turned off are sent if they are under 12 hours old. Skip them first if that is unwanted:

```sql
update notification_outbox set state='skipped', last_error='operator', lease_expires_at=null where state='pending';
```

## Test

Admins: Settings → Testing → "Send a test alert". It calls `POST /admin/push-test`, which alerts every phone registered to that admin and shows Apple's answer and what happened to the last daily alert. Apple accepting an alert does not prove that the phone showed it.

## Inspect

Backlog:

```sql
select feed_id, date, count(*), min(created_at) from notification_outbox
where channel = 'push' and state = 'pending' group by 1, 2;
```

Failures:

```sql
select date, attempts, last_error, updated_at from notification_outbox
where channel = 'push' and state = 'failed' order by updated_at desc limit 20;
```

## Turn off

Set `NOTIFY_PUSH_ENABLED` to `false` and deploy. Nothing is enqueued and the worker does not start. Rows left `pending` stay in the table: on a later enable those under 12 hours old are sent, older ones are skipped as expired. Run the `skipped` update from [Enable](#enable) before re-enabling to drop them.

## Failed rows

One `failed` row keeps `/healthz/notifications` degraded for 24 hours. After a credentials mistake, fix the secrets and acknowledge the rows:

```sql
update notification_outbox set state='skipped', last_error='operator' where state='failed';
```

Failed rows are never resent: that day's push is lost.

## Delivery guarantees

Delivery is at least once. If the API crashes after APNs accepts a push but before the row is marked `sent`, the lease expires and the push is sent again. One row per user, feed and date keeps routine re-ingestion from queuing a second push.

## Legacy overlap

The pilot bundle `org.tsvetkov.eng-pulse` has its own APNs tokens, so the legacy sender cannot double-push a pilot device. The legacy email to `DEST_EMAIL` and old-app push are untouched and keep running.
