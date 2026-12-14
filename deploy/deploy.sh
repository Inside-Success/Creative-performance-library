#!/bin/sh
# Forced command for CPL's GitHub deploy key, at /opt/bots/cpl/deploy.sh on vps2.
# Accepts only a 40-character commit SHA. Points the Deployment at that image, waits for the
# rollout, and checks that the app answers. If either fails, it rolls back to the previous image.
set -eu
SHA="${SSH_ORIGINAL_COMMAND:-}"
case "$SHA" in ''|*[!0-9a-f]*) echo "expected a 40-char commit SHA" >&2; exit 2;; esac
[ "${#SHA}" -eq 40 ] || { echo "expected a 40-char commit SHA" >&2; exit 2; }
# Runs as the deploy account, so $HOME is that account's home.
K="/usr/local/bin/kubectl --kubeconfig $HOME/.kube/cpl-ci.yaml -n cpl"
# The Service's fixed ClusterIP (deploy/k8s.yaml), reachable from this node without Caddy, TLS or DNS.
# /login is the one page that answers 200 without a session.
URL=http://10.43.10.80:3000/login

roll_back() {
  echo "$1; rolling back to the previous image" >&2
  $K rollout undo deployment/cpl
  $K rollout status deployment/cpl --timeout=300s || true
  exit 1
}

$K set image deployment/cpl "cpl=ghcr.io/inside-success/creative-performance-library:$SHA"
$K rollout status deployment/cpl --timeout=300s || roll_back "rollout failed"
# The Service can take a few seconds to route to the new pod after the rollout reports ready,
# so early failures are expected. Only the last one is printed, and only if every attempt fails.
for attempt in 1 2 3 4 5 6 7 8; do
  if problem=$(curl -fsS -o /dev/null --max-time 5 "$URL" 2>&1); then
    echo "cpl deployed: $SHA"
    exit 0
  fi
  [ "$attempt" = 8 ] || sleep 5
done
echo "$problem" >&2
roll_back "the app does not answer at $URL"
