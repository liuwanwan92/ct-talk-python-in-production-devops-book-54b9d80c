# Python in Production Example Setup

## Verifying the deployment

`docker ps` showing every container **Up** does not prove the site works. The
request path has several hops that can break independently:

```
GET /  (Host: video-collector-test.com)
  -> nginx :80          (web-servers)              matches the server_name block in sites-enabled
  -> proxy_pass         http://174.44.0.100:15000
  -> Granian app        (core-app: video-collector) on cluster-network
/static/*                is served by nginx directly (never touches the app)
```

### The "false success after a re-run" problem

Re-running `deploy.sh` / `build_containers.sh` after a *partial* cleanup is the
dangerous case: the scripts exit 0 and every container is Up, yet the chain is
silently broken. Three ways it happens here:

1. **nginx serves its default welcome page.** `local-nginx.conf` includes both
   `sites-enabled/*` and `conf.d/*.conf`, and the stock `nginx:latest` image
   ships `conf.d/default.conf` with `listen 80 default_server`. If
   `${NGINX_SITES_ENABLED}` resolves to an empty/stale directory (e.g. your
   `.env` is missing, or points at a `/cluster-data` path you cleaned), nginx
   starts fine and `GET /` returns **200 — from the welcome page, not the app.**
2. **App container Up but not serving.** core-app's healthcheck is commented
   out, so `docker ps` reports `Up` the instant the container starts — even
   while Granian is still booting or has already crashed, and nginx returns 502.
3. **Stale / orphan upstream.** After a network rm/re-create or a leftover
   container, whatever answers at `174.44.0.100:15000` is not the freshly-built
   app, or the rebuilt app came up on a different IP than the `proxy_pass`
   target.

In every case the **external** result and the **internal** actual state
disagree — which is exactly what the check below looks for.

### `verify-deployment.sh`

Run it **after** a deploy. It is read-only — it never starts, stops, rebuilds,
or "fixes" anything (fixing would hide the bug). It triangulates three probes —
the external request on :80, the app on nginx's actual `proxy_pass` target over
the cluster network, and the loaded nginx config / running app identity — and
requires them to agree (the external and internal **response bodies must match**,
not merely return 200). When they don't, it tells you which hop broke.

```bash
book/ch11-example-setup/scripts/verify-deployment.sh
# override the host header / url / names if your setup differs:
book/ch11-example-setup/scripts/verify-deployment.sh --host example.com --url http://localhost/
```

| Exit | Meaning |
|------|---------|
| 0  | PASS — external request reaches the app; external == internal |
| 2  | usage error |
| 3  | cannot verify — docker missing, or nginx/app not running (never a false PASS) |
| 10 | network / upstream identity — `proxy_pass` IP != running app IP (stale/orphan) |
| 11 | app layer — container Up but not serving (5xx / unreachable on the network) |
| 12 | nginx / proxy config — default welcome page; video-collector block not loaded |
| 13 | external/internal divergence not localizable to the above |

A failure prints a locating report so you don't have to dig through logs:

```
[verify] FAIL (exit 12): nginx / proxy configuration
  reason: the video-collector server block (server_name video-collector-test.com) is NOT in the loaded nginx config
  evidence:
    - nginx is falling back to conf.d/default.conf -> the '200 welcome page' trap
    - external GET / -> 200 (sig 1839...) vs internal app (sig 4471...) -> they DIVERGE
    - likely cause: ${NGINX_SITES_ENABLED} points at an empty/stale dir after a partial cleanup; check `docker exec nginx nginx -T`
```

### Tests

```bash
# Unit tests — run ANYWHERE, no docker needed. They reproduce each failure mode
# above with fake docker/curl and assert the verifier's exit code + diagnostic.
bash book/ch11-example-setup/tests/test-verify-deployment.sh

# Real end-to-end re-run self-test — actually deploys, induces residual state,
# asserts the verifier catches it, then recovers. Needs a host set up per
# setup-host-server.sh; SKIPs with exit 77 if docker is unavailable.
bash book/ch11-example-setup/tests/idempotency-rerun.sh
```

The unit tests prove the **decision logic**; `idempotency-rerun.sh` is the
**integration proof** on a live cluster. (HTTPS / :443 is out of scope — the
example server block only listens on :80.)

