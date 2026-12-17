# Deploying and rolling back

## Normal deployment

1. Merge the approved change into `main`.
2. Open **Actions** in GitHub.
3. Select **Deploy to Azure**.
4. Click **Run workflow**.
5. Select `main` and start the workflow.

The workflow verifies the published images, connects to the vm, and runs the
`deploy-with-rollback.sh` script

## Reading the GitHub Actions messages

Open the workflow run and expand the **Deploy release to Azure** step.

Important messages include:

- `Deploying SHA ...`
- `Health check passed.`
- `Recorded successful deployment as DEPLOY_ID ...`
- `Deployment failed for SHA ...`
- `Rolling back to previous successful SHA ...`
- `Rollback succeeded for SHA ...`
- `Rollback failed for SHA ...`

A red workflow means the requested release was not accepted. If rollback
succeeded, the previous release should be active.

## Files and history

The Makefile is in the SSH user's home directory:

```text
~/Makefile
```

The deployment scripts are installed in:

```text
/opt/ascendingmonk-deploy/
```

The deployment history is stored in:

```text
/var/log/ascendingmonk/deployments.log
```

## Log record types

The raw log is tab-separated. The first field identifies the record type:

| Letter | Meaning |
|---|---|
| `D` | Successful deployment record. This receives a `DEPLOY_ID`. |
| `A` | Deployment attempt started. |
| `S` | Requested deployment completed successfully. |
| `F` | Requested deployment failed. |
| `R` | Rollback event from script. The status identifies whether rollback started, succeeded, or failed. |
| `C` | User comment attached to a `DEPLOY_ID`. |
| `I` | Informational note, such as a SHA being deployed previously. |

Only `D` records are used when the script selects the previous successful deployment.
`A`, `S`, `F`, and `R` records describe the operation history but are not
deployment candidates.

## List deployments

After SSH-ing into the VM you arrive in the directory where the Makefile is located:

```bash
make list
```

A list entry looks like:

```text
DEPLOY_ID 2 | timestamp | sha
    COMMENT_ID 1 (ADD): Known-good rendering
```

- `DEPLOY_ID` identifies a successful deployment.
- The SHA identifies the image hash.
- `COMMENT_ID` identifies one comment belonging to the deployment above.
- `ADD` and `REPLACE` describe the comment event (comments are not deleted but replaced)
- Attempt and rollback events are also available in the raw log:

```bash
sudo cat /var/log/ascendingmonk/deployments.log
```

## Roll back to the previous successful deployment

```bash
make rollback
```

This automatically selects the previous successful deployment and uses the existing
deployment mechanism to restore it.

## Deploy a selected deployment

By deployment ID:

```bash
make deploy DEPLOY_ID=2
```

By full SHA:

```bash
make deploy DEPLOY_ID=8b578cedaeaa8524d7f9de22e67ed7fb8f2d0502
```

## Add a comment

```bash
make comment DEPLOY_ID=2 TEXT='First good rendering of nav links'
```

Quotes inside the comment are preserved:

```bash
make comment DEPLOY_ID=2 TEXT='Correct "stable" navigation'
```

## Replace one specific comment

Use the deployment and comment IDs:

```bash
sudo -n /opt/ascendingmonk-deploy/rollback.sh \
  comment replace 2 1 'Updated rendering after CSS fix'
```

This appends a replacement record; it does not erase the old comment from
the raw log.

## When the workflow has a red dot

1. Read the **Deploy release to Azure** step in GitHub Actions.
2. Look for whether rollback was attempted and whether it succeeded.
3. SSH into the VM.
4. Inspect the history:

   ```bash
   make list
   sudo cat /var/log/ascendingmonk/deployments.log
   ```

5. Check the running containers and site if needed:

   ```bash
   sudo docker ps
   curl -k -I --max-time 5 https://ascendingmonk.dk/
   ```

If rollback succeeded, the previous release should be running. If rollback
failed, identify a known-good `DEPLOY_ID` and deploy it explicitly:

```bash
make deploy DEPLOY_ID=<known-good-DEPLOY_ID>
```

Do not run `make rollback` until the history and current state have
been inspected.

## Provision the import role in production

The import role `ascendingmonk_importer` lets AscendingScraping's
`scripts/import_to_production.sh` add and update rows in `pages`, and nothing
else. Deployments never create or change database roles, so this is a manual,
one-time step on the VM. Run it again only if the role is missing or a
migration has recreated the `pages` table.

1. SSH into the VM with an account that has full sudo access (not
   `monkdeploy`).
2. Update the installed configuration loader. `deploy.sh` and the
   PostgreSQL backup load `/opt/ascendingmonk-deploy/lib/postgres-env.sh`,
   which rejects unknown keys. A copy older than the import role makes them
   fail once `IMPORTER_DB_*` is in `postgres.env`, and deployments do not
   update it. From a checkout of this repository on the VM, at a commit that
   includes the import role, copy the loader while holding the deployment
   lock:

   ```bash
   sudo flock -n /run/lock/ascendingmonk-deploy.lock \
     cp scripts/lib/postgres-env.sh /opt/ascendingmonk-deploy/lib/postgres-env.sh
   ```

   `cp` keeps the installed file's owner and mode. Confirm that the installed
   copy matches the checkout, and do not continue until it does:

   ```bash
   sudo cmp scripts/lib/postgres-env.sh /opt/ascendingmonk-deploy/lib/postgres-env.sh \
     && echo "Loader matches the checkout"
   ```

3. Add the role to `/etc/ascendingmonk/postgres.env`. Both values are
   required, the name may contain letters, digits and `_`, and the password
   must be alphanumeric:

   ```bash
   sudoedit /etc/ascendingmonk/postgres.env
   ```

   ```text
   IMPORTER_DB_USER=ascendingmonk_importer
   IMPORTER_DB_PASSWORD=<alphanumeric password>
   ```

4. From the same checkout, run the provisioning script
   while holding the deployment lock, so that it cannot overlap a deployment,
   a rollback or an import:

   ```bash
   sudo flock -n /run/lock/ascendingmonk-deploy.lock \
     bash scripts/provision-postgres.sh \
       /etc/ascendingmonk/postgres.env ascendingmonk-deploy
   ```

   If `flock` exits without output, the lock is taken. Wait and try again.

   The script drops the import role and creates it again, so grants and
   role memberships added by hand are discarded. It stops, and changes
   nothing, in two cases:

   - `already exists but was not created by provisioning`: a role with
     this name exists that the script did not create. It is never reused.
     Drop it, or choose another `IMPORTER_DB_USER`.
   - `cannot be dropped because some objects depend on it`: the role owns
     objects or holds privileges the script did not grant. PostgreSQL
     lists them. Remove them manually, then run the step again.

5. Check that the role can read and change `pages`. Use `POSTGRES_USER` and
   `POSTGRES_DB` from `postgres.env`:

   ```bash
   sudo docker exec ascendingmonk-deploy-postgres-1 \
     psql -U <POSTGRES_USER> -d <POSTGRES_DB> -c '\dp public.pages'
   ```

   The access privileges should include `ascendingmonk_importer=arw/...`
   (SELECT, INSERT and UPDATE).

`postgres.env` is the only place the import role's password is stored. The
import script reads `POSTGRES_DB`, `IMPORTER_DB_USER` and
`IMPORTER_DB_PASSWORD` from the same file, so it needs no configuration of
its own on the VM.

Because the import role is created again on every run, changing
`IMPORTER_DB_PASSWORD` takes effect the next time step 4 is run. Until
then, imports fail to log in with the new password.

If an import fails with `permission denied for table pages` after a
deployment, a migration has probably recreated the table. Repeat step 4.
