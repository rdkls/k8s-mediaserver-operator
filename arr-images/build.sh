#!/usr/bin/env bash
# Build a peers-first *arr image and load it into minerva's k3s containerd.
#
#   arr-images/build.sh radarr|sonarr [--tag TAG]      (run on minerva)
#
# The Deployments use image docker.io/library/<app>-peers-first:dev with
# imagePullPolicy Never (see my-values.yaml), so the image has to be in the
# node's containerd, not a registry, and the pods are pinned to minerva.
# Default TAG is the app version (e.g. 7.0.3.10918), so a build never replaces
# the image a Deployment runs; point the Deployment at the new tag to switch,
# and back at the old one to roll back.
#
# Pins (keep base version == the version the fork commit is built on):
#   radarr  rdkls/Radarr feat/peers-first-v7.0.3 d2fda0adc, linuxserver 7.0.3.10918-ls329, net10.0
#   sonarr  rdkls/Sonarr feat/peers-first-v4.0.20 abc1c1713, linuxserver 4.0.20.3014-ls7, net6.0
# Each branch is the upstream release tag plus the one peers-first commit
# (cherry-picked; the comparer file has not changed upstream since 2025).
# Previous: the :dev images of 30 May (Radarr 6.1.1.10360, Sonarr 4.0.17.2952,
# branches feat/peers-first-v6 / -v4), built by hand with the host's .NET 10 SDK.
set -euo pipefail

app=${1:?usage: build.sh radarr|sonarr [--tag TAG]}
tag=
if [[ "${2:-}" == "--tag" ]]; then tag=${3:?--tag needs a value}; fi

case "$app" in
  radarr) repo=https://github.com/rdkls/Radarr.git; sha=d2fda0adc18e450495df0749fdbdc9466565600e
          base=lscr.io/linuxserver/radarr:7.0.3.10918-ls329; sdk=mcr.microsoft.com/dotnet/sdk:10.0
          ver=7.0.3.10918; fw=net10.0; dll=Radarr.Core.dll; proj=src/NzbDrone.Core/Radarr.Core.csproj ;;
  sonarr) repo=https://github.com/rdkls/Sonarr.git; sha=abc1c17139d441f609467722444fdbed8c5cd769
          base=lscr.io/linuxserver/sonarr:4.0.20.3014-ls7; sdk=mcr.microsoft.com/dotnet/sdk:6.0
          ver=4.0.20.3014; fw=net6.0; dll=Sonarr.Core.dll; proj=src/NzbDrone.Core/Sonarr.Core.csproj ;;
  *) echo "ERROR: unknown app '$app' (radarr or sonarr)" >&2; exit 2 ;;
esac
tag=${tag:-$ver}

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
# A plain shallow fetch of the pinned commit: a --filter (partial) clone sets
# repositoryformatversion 1, which the old SourceLink in Sonarr 4 rejects
# ("Unsupported repository version 1").
git init -q "$work/src"
git -C "$work/src" fetch -q --depth 1 "$repo" "$sha"
git -C "$work/src" checkout -q FETCH_HEAD

# Build only the Core project, in the SDK image (no host .NET needed), with
# 2 CPUs at low priority: minerva throttles hard when it heats up.
# RunAnalyzers=false: building one project outside the solution trips StyleCop
# rules the solution configures (SA1200...); analyzers are lint only, the
# compiled DLL is the same.
# NuGetAudit=false: advisories published since these releases (MailKit,
# ImageSharp in Radarr 6.1.1) fail restore as warnings-as-errors. The audit
# does not change the build; the stock image ships the same packages. The
# real fix is rebasing the fork branch onto a newer release.
# AssemblyVersion=$ver: the repo default is 10.0.0.*, and the swapped DLL then
# looks for <App>.Common 10.0.0.x, which the image (the real release) does not
# have: "Could not load file or assembly 'Radarr.Common, Version=10.0.0...'".
# The upstream build.sh stamps the release version the same way.
# global.json pins an exact SDK patch the image may not have; the major
# version matches, so let it roll forward within that major.
docker run --rm --cpus 2 -u "$(id -u):$(id -g)" -e HOME=/tmp -e DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    -v "$work/src:/src" -w /src "$sdk" sh -c "
      sed -i 's/\"version\": *\"\([0-9.]*\)\"/\"version\": \"\1\", \"rollForward\": \"latestFeature\"/' global.json &&
      nice -n 19 dotnet build $proj -c Release -f $fw -p:Platform=Posix -p:RuntimeIdentifier=linux-x64 \
        -p:SelfContained=false -p:EnableSourceControlManagerQueries=false \
        -p:RunAnalyzers=false -p:NuGetAudit=false -p:AssemblyVersion=$ver -o /src/out"
out="$work/src/out/$dll"
if [[ ! -s "$out" ]]; then echo "ERROR: build produced no $dll" >&2; exit 1; fi
cp "$out" "$work/$dll"

img=docker.io/library/$app-peers-first:$tag
docker build -q -f "$here/Dockerfile" --build-arg BASE="$base" --build-arg APP="$app" --build-arg DLL="$dll" \
    -t "$img" "$work" >/dev/null
docker save "$img" | sudo k3s ctr -n k8s.io images import - >/dev/null
echo "$img loaded into k3s containerd; $dll sha256 $(sha256sum "$out" | cut -c1-16)"
echo "switch: set $app.container.tag: $tag in my-values.yaml, or kubectl -n default set image deploy/$app k8s-mediaserver=$img"
exit 0
