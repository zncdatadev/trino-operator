#!/usr/bin/env bash
set -euo pipefail

readonly helm="$1" ns=kubedoop-operators release=hive-operator
# Matched artifacts from Hive main d5b1760, Publish run 46281160915.
readonly chart=oci://quay.io/kubedoopcharts/hive-operator@sha256:2eb4a208cb93f7b8e97cc1c03ef349590cd0588132c12f8cbc5284a8eb7764f3
readonly repo=quay.io/zncdatadev/hive-operator
readonly tag=0.0.0-dev@sha256:b38487c0497c30d8242c6c0b760d83e8ab25fb4699b624ef01fca251c1b1dbf8
readonly platform=sha256:10bc344328ffad8abbf3da5b8bafbcda7e6458e2b8f1189a7747425bde46b17a
readonly config=sha256:224c015c575776d4e9b9706a99d210cd9acf62717878cc1a38f890d518fd26e6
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
"$helm" upgrade --install --create-namespace --wait "$release" "${archive[0]}" "${args[@]}"

selector="app.kubernetes.io/instance=$release"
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
