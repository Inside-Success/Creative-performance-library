# Deploying Creative Performance Library to istv-k3s

Target address: <https://cpl.insidesuccess.ai>. Until cutover the app also runs on Render at
<https://creative-performance-library.onrender.com>.

Cluster: `istv-k3s` (control plane `istv-vps1`, worker `istv-vps2`). This repo is public, so server
addresses and account names are left out on purpose: take them from the private `promo-image`
repo's `deploy/README.md`, which describes the same setup.
The app runs in namespace `cpl` as one replica pinned to `istv-vps2`. The only thing it writes is
the Meta snapshot cache, kept on a 1Gi `local-path` PVC at `/var/lib/cpl`. Losing that file is
harmless: the next refresh rebuilds it from Meta.

This setup follows the `promo-image` repo's `deploy/` folder.

## Release a new build

Every push to `main` runs `.github/workflows/deploy.yml`. The workflow builds
`ghcr.io/inside-success/creative-performance-library:<sha>` and SSHes to vps2 as the deploy account
(`VPS2_DEPLOY_USER`) with the `VPS2_DEPLOY_SSH_KEY` repo secret. That key is locked by a forced command to
`/opt/bots/cpl/deploy.sh` (a copy of `deploy/deploy.sh`), which accepts only a 40-character commit
SHA. The script runs `kubectl set image` with `~/.kube/cpl-ci.yaml`. That kubeconfig
belongs to the `cpl-ci` ServiceAccount (`deploy/ci-rbac.yaml`), which can only change Deployments
and read pods and ReplicaSets in this namespace. If the rollout isn't ready within 5 minutes, or
`/login` doesn't answer afterwards, the script runs `rollout undo`.

Each rollout restarts the only pod (`Recreate`), so the site is down for a few seconds.

To change the manifest itself, apply it with the image that's currently running, so the
placeholder doesn't replace it:

```sh
IMG=$(kubectl -n cpl get deploy cpl -o jsonpath='{.spec.template.spec.containers[0].image}')
sed "s|image: IMAGE .*|image: $IMG|" deploy/k8s.yaml | kubectl apply -f -
```

## First deployment

1. Create the namespace, then the two Secrets (below), before applying the rest of
   `deploy/k8s.yaml`.
2. Copy the `ghcr-pull` secret into the namespace so the node can pull the private image:

   ```sh
   kubectl -n cast-images get secret ghcr-pull -o yaml \
     | sed 's/namespace: cast-images/namespace: cpl/' \
     | grep -vE '^\s+(uid|resourceVersion|creationTimestamp):' | kubectl apply -f -
   ```

3. Apply `deploy/ci-rbac.yaml` and write a kubeconfig for the `cpl-ci` token to
   `~/.kube/cpl-ci.yaml` in the deploy account's home on vps2 (owned by that account, mode 600),
   with the cluster's API address as server, user `cpl-ci` and namespace `cpl`.
4. Install the script on vps2:
   `install -d -o root -g <deploy group> -m 0750 /opt/bots/cpl`, then
   `install -o root -g <deploy group> -m 0750 deploy/deploy.sh /opt/bots/cpl/deploy.sh`.
5. Create an SSH key pair for the workflow. Add the public key to the deploy
   account's `~/.ssh/authorized_keys` on vps2 as one line:

   ```
   command="/opt/bots/cpl/deploy.sh",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 <public key> cpl-deploy
   ```

6. Run the workflow once from the Actions tab. It pushes the image and then fails at the rollout
   step, because the repo secrets aren't set yet. Check that vps2 can pull that image:

   ```sh
   kubectl -n cpl run pull-test --rm -i --restart=Never \
     --image=ghcr.io/inside-success/creative-performance-library:latest \
     --overrides='{"spec":{"imagePullSecrets":[{"name":"ghcr-pull"}],"nodeSelector":{"kubernetes.io/hostname":"istv-vps2"}}}' \
     --command -- true
   ```

   If the pull is denied, give the token in `ghcr-pull` read access to the
   `creative-performance-library` package.
7. Apply `deploy/k8s.yaml` with that image in place of `IMAGE`.
8. Set the repo secrets `VPS2_DEPLOY_SSH_KEY` (the private key), `VPS2_HOST` (vps2's public
   address) and `VPS2_DEPLOY_USER` (the deploy account's name), then run the workflow again.

## Secret

`cpl-env` holds every variable the Render service has (the list is in `DEPLOYMENT.md`), copied
from Render's Environment page. `AUTH_URL` and `META_SNAPSHOT_PATH` are set in `deploy/k8s.yaml`
and win over the same names in the Secret. Write the values without quotes. To create or rotate:

```sh
kubectl -n cpl create secret generic cpl-env --from-env-file=<clean env file> \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n cpl rollout restart deploy/cpl
```

## Google sign-in

Add `https://cpl.insidesuccess.ai/api/auth/callback/google` to the OAuth client's authorised
redirect URIs in Google Cloud before anyone signs in at the new address. Leave the Render one in
place until Render is switched off.

## Public routing

There is no in-cluster ingress. The Caddy container `caddy` on vps2 (`/opt/caddy/Caddyfile`)
proxies to the Service's fixed ClusterIP `10.43.10.80`. The site block is in
`deploy/Caddyfile.snippet`. Keep the Service in place.

The Caddyfile is a single-file bind mount shared with other apps. Back it up, append to it in
place with `>>` rather than an editor that renames the file, then validate and reload:

```sh
docker exec caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

DNS: Cloudflare A record `cpl` → vps2's public address, DNS only (grey cloud).

## Scheduled sync

`render.yaml` describes a six-hourly cron that POSTs to `/api/sync`, but no such cron exists on
Render today, so none is set up here either. The dashboard's own auto-refresh is what keeps the
snapshot fresh.
