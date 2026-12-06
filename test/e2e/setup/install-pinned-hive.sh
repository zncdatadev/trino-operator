#!/usr/bin/env bash
set -euo pipefail

readonly helm="$1" ns=kubedoop-operators release=hive-operator
# Matched artifacts from Hive main 08460918, Publish run 47648516693.
readonly chart=oci://quay.io/kubedoopcharts/hive-operator@sha256:3d2f21411f8a0d3ba68f6ad394894476afe32f824534f5b5067372aec0214a6c
readonly repo=quay.io/zncdatadev/hive-operator
readonly tag=0.0.0-dev@sha256:e6de65cadd15895393a3abd25c2570664e6e9ead5a40c186e2cae7851f46ece8
readonly platform=sha256:9ca7549f33c1caf7397922e64ab2a7c9ae6027c71eea0f483d81b7753924a9fb
readonly config=sha256:2c253b0e04a5d158027f9bac52887844eca5af0876ec95fee8a20c575fe209d4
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
