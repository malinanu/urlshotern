# Private network for Redis and Postgres, and a central Redis

This guide does three things on the Oracle server, using **Portainer Community
Edition** (nothing here needs Business Edition):

1. Creates a private Docker network, `internal-services`, that the internet
   cannot reach.
2. Moves Redis out of the trunc.site stack into its own stack,
   `redis-central`, that other services can share. trunc.site keeps all its
   Redis data and stays up during the move.
3. (Optional, later) Puts Postgres on the private network and removes its
   public port 5432.

```
                    internet
                       │ 80 / 443
              reverse proxy / Cloudflare
                       │ :8082
 ┌─────────────────────┼──────────────────────────────┐
 │ urlshortener-network (normal: has internet)        │
 │              urlshortener-app      other apps      │
 └─────────────────────┼───────────────────┼──────────┘
                       │                   │
 ┌─────────────────────┼───────────────────┼──────────┐
 │ internal-services  172.30.0.0/24                   │
 │ no internet, no published ports                    │
 │        redis-central          postgresql-central   │
 └────────────────────────────────────────────────────┘
```

An app that needs the internet (like trunc.site, which sends email and calls
Google, Polar, OpenRouter and so on) joins **both** networks. Redis and
Postgres join only the private one.

Files used:

| File | What it is |
|---|---|
| `docker-compose.redis-central.yml` | The central Redis stack |
| `docker-compose.oracle.yml` | The trunc.site stack, now using the central Redis |
| `docker-compose.postgres-central.yml` | Postgres as a stack with no public port (Part 7) |

The whole sequence was rehearsed with real containers before this guide was
written. Every write made during the switch reached the central Redis, key
expiry times were kept, and Postgres data survived the swap and the rollback.

---

## Part 1: Create the private network (once)

In Portainer:

1. Pick your environment (usually **local**), then **Networks → + Add network**.
2. **Name:** `internal-services`
3. **Driver:** `bridge`
4. Under **IPv4 Network configuration**:
   - **Subnet:** `172.30.0.0/24`
   - **Gateway:** `172.30.0.1`
   - Leave IP range empty.
5. Under **Advanced configuration**, turn **on** *Restrict external access to
   the network* (some versions call it *Isolated network*). This switch is what
   makes the network private. The subnet only fixes which addresses it uses.
6. Leave *Enable manual container attachment* off (it is only for Swarm).
7. Click **Create the network**.

If Portainer says the pool *overlaps* with another network, another network
already uses those addresses. Pick another range, such as `172.31.0.0/24` or
`10.200.0.0/24`, and keep the gateway as the range's `.1`.

The same thing from an SSH session:

```bash
docker network create --driver bridge --internal \
  --subnet 172.30.0.0/24 --gateway 172.30.0.1 internal-services
```

On this network, containers can talk to each other by name, such as
`redis-central` or `postgresql-central`. Nothing on it can reach the
internet, and ports cannot be published from it.

---

## Part 2: Deploy the central Redis stack

1. Make a password, using letters and digits only. On the server, run:
   ```bash
   openssl rand -hex 32
   ```
   Keep it somewhere safe. You will paste it into two stacks.
2. Go to **Stacks → + Add stack**.
   - **Name:** `redis-central`
   - **Build method:** *Repository* (same repo as trunc.site, **Compose path**
     `docker-compose.redis-central.yml`), or *Web editor* and paste the contents
     of that file.
   - **Environment variables → Add an environment variable:**
     `REDIS_PASSWORD` = your password.
   - Click **Deploy the stack**.
3. Go to **Containers**. `redis-central` should show **healthy** within about
   10 seconds. Its *Published Ports* column should be empty.

Nothing has changed for trunc.site yet.

---

## Part 3: Copy trunc.site's Redis data into it (live, no downtime)

The central Redis copies the old one and keeps copying every new write until
the switch.

1. **Containers → urlshortener-redis**. Scroll to **Connected networks**,
   choose `internal-services` in *Join a network*, then click **Join network**.
2. **Containers → redis-central → Console**. Set *Command* to `/bin/sh`, then
   click **Connect**. Type `redis-cli`, then run:
   ```
   CONFIG SET replica-read-only no
   REPLICAOF urlshortener-redis 6379
   INFO replication
   ```
   Wait until `INFO replication` shows `master_link_status:up`.
3. Optional check: run `DBSIZE` here and in the same kind of console on
   `urlshortener-redis`. The numbers should be about the same. They move a
   little while people use the site.

`replica-read-only no` lets the new trunc.site container write to the central
Redis as soon as it starts. That way there is nothing to time by hand in
Part 4.

To undo this part, run `REPLICAOF NO ONE` in the redis-central console.
trunc.site was never touched.

---

## Part 4: Switch trunc.site to the central Redis

1. Open the trunc.site stack and add an environment variable:
   `REDIS_PASSWORD` = **the same password** as in Part 2.
2. Update the stack with the new `docker-compose.oracle.yml` (*Pull and
   redeploy* for a Git stack). Leave **Prune services off**. This keeps the old
   `urlshortener-redis` container running as a fallback; the stack just stops
   managing it.

   While the image builds, which takes a few minutes, the site runs normally on
   the old Redis, and every write is copied across. When the new container
   starts, it uses `redis-central`.
3. Wait until `urlshortener-app` shows **healthy**. Its logs must not say
   `Failed to connect to Redis`.
4. In the redis-central console (`redis-cli`), run:
   ```
   REPLICAOF NO ONE
   CONFIG SET replica-read-only yes
   ```
5. Test the site: sign in, create a link, open it, then sign out and back in.

**If the app keeps restarting:**

| Log line | Cause | Fix |
|---|---|---|
| `Failed to connect to Redis: WRONGPASS` | The two stacks have different passwords | Fix `REDIS_PASSWORD` in the trunc.site stack, then update the stack |
| `... redis-central ... no such host` / `Name does not resolve` | The app is not on `internal-services` | Check that the network exists with exactly that name, then update the stack |
| Portainer refuses to deploy: `required variable REDIS_PASSWORD is missing` | The variable is not set | Add it (step 1). Nothing was changed. |

**Rollback** (until Part 5): redeploy the previous version of
`docker-compose.oracle.yml`. trunc.site goes back to `urlshortener-redis`.
Anything written to Redis after the switch stays only in the central Redis.
That means recent logouts, click counters and similar data.

---

## Part 5: Clean up (a few days later)

1. **Containers → urlshortener-redis → Stop**, then **Remove**.
2. The old data stays in **Volumes** as `<trunc stack name>_redis-data`. Keep it
   for a while as a backup, then remove it.

---

## Part 6: Use the central Redis from another service

Add the private network and the connection details to that service's stack:

```yaml
services:
  myservice:
    environment:
      - REDIS_HOST=redis-central
      - REDIS_PORT=6379
      - REDIS_PASSWORD=${REDIS_PASSWORD}
      - REDIS_DB=1          # trunc.site uses 0; give each service its own number (0-15)
    networks:
      - internal-services   # to reach Redis
      - default             # keep this if the service needs the internet or a published port

networks:
  internal-services:
    external: true
```

If the service takes a URL instead, use `redis://:PASSWORD@redis-central:6379/1`.

All services share one password and one pool of memory. Any of them could
read or wipe another's database (`FLUSHALL` wipes them all). If you add
services you don't fully trust, give each one its own Redis user with Redis
ACLs.

---

## Part 7: Make Postgres private (optional, separate maintenance window)

Today `postgresql-central` was started with `docker run ... -p 5432:5432`. That
publishes Postgres on every interface of the server. Docker opens that port in
the firewall itself, so `ufw` does not block it. The only thing between
Postgres and the internet is Oracle Cloud's security list.

### 7.1 Put Postgres on the private network (no downtime)

**Containers → postgresql-central → Connected networks → Join a network →
`internal-services` → Join network.** The name `postgresql-central` now works
on both networks, so apps keep working.

### 7.2 Put the apps on it too

trunc.site already is, after Part 4. For every other app that uses Postgres
(Odoo, for example), add `internal-services` to its stack the same way as in
Part 6, then redeploy it. Keep `shared-db-network` for now.

### 7.3 Remove the public port (about 1 minute of database downtime)

You cannot remove a port from a running container, so the container is
replaced by the stack in `docker-compose.postgres-central.yml`. It uses the
same name and the same data folder.

1. Open **Containers → postgresql-central** and write down two things:
   - **Image**, for example `postgres:15-alpine`. You need the part after the
     colon: `15-alpine`.
   - Under **Volumes**, the host folder mounted at `/var/lib/postgresql/data`,
     for example `/opt/postgresql/data`. If it shows a volume name instead of a
     folder path, stop here: the stack file needs a small change first.
2. Take a backup over SSH:
   ```bash
   docker exec postgresql-central pg_dumpall -U postgres > ~/pg-backup-$(date +%F).sql
   ```
3. Stop `postgresql-central`, then rename it to `postgresql-central-old`. You
   can do this on its container page in Portainer, or over SSH with
   `docker rename postgresql-central postgresql-central-old`.
4. Go to **Stacks → + Add stack**.
   - **Name:** `postgres-central`
   - **Compose:** `docker-compose.postgres-central.yml`
   - **Environment variables:**
     - `POSTGRES_IMAGE_TAG` = the tag from step 1, for example `15-alpine`
     - `POSTGRES_DATA_DIR` = the folder from step 1, for example `/opt/postgresql/data`
   - Click **Deploy the stack**.
5. Check that `postgresql-central` is **healthy** and its *Published Ports* is
   empty. Then check that trunc.site and your other apps work. Restart an app if
   it does not reconnect by itself.

If the Postgres logs say `Database is uninitialized and superuser password is
not specified`, `POSTGRES_DATA_DIR` points at the wrong folder. Nothing was
written. Remove the stack, fix the variable and deploy again.

**Rollback:** remove the `postgres-central` stack, rename
`postgresql-central-old` back to `postgresql-central`, and start it. **Never run
both at the same time**: they use the same data folder.

After a few good days, remove `postgresql-central-old`. Removing a container
does not delete a host data folder.

### 7.4 Later

- When every app is on `internal-services`, remove `shared-db-network` from the
  stack files.
- **Adminer** (port 8081) is a login page for your database, open to the
  world. Remove it when you don't need it. Or change its port to
  `"127.0.0.1:8081:8080"` and open it through an SSH tunnel:
  `ssh -L 8081:localhost:8081 <you>@<server>`, then go to
  `http://localhost:8081`. Adminer must join `internal-services` once Postgres
  leaves `shared-db-network`.
- If the Postgres superuser password matches the one written in
  `docs/deployment/ORACLE_SERVER_DEPLOYMENT.md`, change it. That password has
  been in the repository, and the port was public.

---

## Part 8: Check what is reachable from outside

```bash
docker ps --format 'table {{.Names}}\t{{.Ports}}'
```

Portainer shows the same information in the *Published Ports* column of
**Containers**.

- `0.0.0.0:PORT` or `[::]:PORT`: open on every interface. It is public unless
  Oracle's security list blocks it.
- `127.0.0.1:PORT`: only reachable from the server itself.
- Empty: reachable only from containers on the same Docker networks.

The real outer wall is the Oracle Cloud **security list** (or network security
group) on the VM's subnet. Allow only 22, 80 and 443 inbound. If you open
Portainer's 9443 at all, allow it only from your own IP.

After this guide you should see:

- `redis-central` and `postgresql-central`: no published ports.
- `urlshortener-app`: `0.0.0.0:8082`. If your reverse proxy runs on the same
  server, this can become `127.0.0.1:8082`.
- Adminer: see 7.4.
