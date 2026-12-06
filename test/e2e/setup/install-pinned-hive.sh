#!/usr/bin/env bash
set -euo pipefail

readonly helm="$1" ns=kubedoop-operators release=hive-operator
# Use the matched Hive 0.4.0 chart and image, retained by their release tag.
readonly chart=oci://quay.io/kubedoopcharts/hive-operator@sha256:558769e328bfd44237c9967920d5ccae7b22e6442b9dec6ccc81bb6035da37e0
readonly repo=quay.io/zncdatadev/hive-operator
readonly tag=0.4.0@sha256:d66ba9149c22cc635c60638c57d83184a7ebef564eb0204a21f84cf31e82e695
readonly platform=sha256:e97452fc1fc1d692e50f3df9019a244682159fac525897a9a0e0564b8534ea0d
readonly config=sha256:c4d0345bcc66d49c0eabaa70a67bcb1a91c07225b0d17fbd9dce7f5d25fa823c
readonly image="$repo:$tag"

src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
"$helm" pull "$chart" --destination "$src"
shopt -s nullglob
archive=("$src"/*.tgz)
if (( ${#archive[@]} != 1 )) || [[ ! -f "${archive[0]}" ]]; then
  printf 'Expected one Hive chart archive in %s, found %d .tgz entries\n' "$src" "${#archive[@]}" >&2
  exit 1
fi
args=(--namespace "$ns" --set-string "image.tag=$tag")
rendered=$("$helm" template "$release" "${archive[0]}" "${args[@]}")
if ! grep -Fq "image: \"$image\"" <<<"$rendered"; then
  printf 'Rendered Hive chart does not use expected image %s\n' "$image" >&2
  exit 1
fi
selector="app.kubernetes.io/instance=$release"
if "$helm" upgrade --install --create-namespace --wait "$release" "${archive[0]}" "${args[@]}"; then
  :
else
  helm_status=$?
  printf 'Hive fixture did not become ready; collecting workload state (Helm status %s)\n' "$helm_status" >&2
  kubectl --request-timeout=10s -n "$ns" get deployments,pods -l "$selector" -o wide >&2 || true
  kubectl --request-timeout=10s -n "$ns" get pods -l "$selector" \
    -o 'custom-columns=POD:.metadata.name,PHASE:.status.phase,WAITING:.status.containerStatuses[*].state.waiting.reason,TERMINATED:.status.containerStatuses[*].state.terminated.reason,PREVIOUS:.status.containerStatuses[*].lastState.terminated.reason,RESTARTS:.status.containerStatuses[*].restartCount,IMAGEID:.status.containerStatuses[*].imageID' >&2 || true
  kubectl --request-timeout=10s -n "$ns" get events --sort-by=.metadata.creationTimestamp \
    -o 'custom-columns=OBJECT:.involvedObject.name,TYPE:.type,REASON:.reason,MESSAGE:.message' \
    | awk -v release="$release" 'NR == 1 || index($1, release) == 1' | tail -n 25 >&2 || true
  exit "$helm_status"
fi
requested=$(kubectl -n "$ns" get deployments -l "$selector" -o 'jsonpath={.items[*].spec.template.spec.containers[?(@.name=="hive-operator")].image}')
if [[ "$requested" != "$image" ]]; then
  printf 'Hive Deployment image mismatch: expected %s, got %s\n' "$image" "$requested" >&2
  exit 1
fi
running=$(kubectl -n "$ns" get pods -l "$selector" -o 'jsonpath={.items[*].status.containerStatuses[?(@.name=="hive-operator")].imageID}')
case "$running" in
  "$config"|"$platform"|"$repo@$platform"|*"$repo@$platform"|"$repo@${tag#*@}"|*"$repo@${tag#*@}") ;;
  *) printf 'Unexpected running Hive imageID: %s\n' "$running" >&2; exit 1 ;;
esac
printf 'Pinned Hive operator running imageID: %s\n' "$running"
