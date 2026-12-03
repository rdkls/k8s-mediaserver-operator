#!/usr/bin/env bash
# Build a peers-first *arr image and load it into minerva's k3s containerd.
#
#   arr-images/build.sh radarr|sonarr [--tag TAG]      (run on minerva)
#
# The Deployments use image docker.io/library/<app>-peers-first:dev with
# imagePullPolicy Never (see my-values.yaml), so the image has to be in the
# node's containerd, not a registry, and the pods are pinned to minerva.
# Default TAG is "rebuild" so a test build never replaces the running :dev;
# pass --tag dev to replace it, then restart the Deployment.
#
# Pins (keep base version == the version the fork commit is built on):
#   radarr  rdkls/Radarr feat/peers-first-v6 d2d755a7b, linuxserver 6.1.1.10360-ls303, net8.0
#   sonarr  rdkls/Sonarr feat/peers-first-v4 9784a69b5, linuxserver 4.0.17.2952-ls312, net6.0
# The running :dev images (built 30 May 2026 with the host's .NET 10 SDK) have
# Core.dll sha256 radarr a08e7f20..., sonarr 8922093c...; this script builds in
# the matching Microsoft SDK image instead, so its DLL hash differs but the
# code is the same commit.
set -euo pipefail

app=${1:?usage: build.sh radarr|sonarr [--tag TAG]}
tag=rebuild
if [[ "${2:-}" == "--tag" ]]; then tag=${3:?--tag needs a value}; fi

case "$app" in
  radarr) repo=https://github.com/rdkls/Radarr.git; sha=d2d755a7bedb9b8f0074ca606e74bd990a966029
          base=lscr.io/linuxserver/radarr:6.1.1.10360-ls303; sdk=mcr.microsoft.com/dotnet/sdk:8.0
          ver=6.1.1.10360; fw=net8.0; dll=Radarr.Core.dll; proj=src/NzbDrone.Core/Radarr.Core.csproj ;;
  sonarr) repo=https://github.com/rdkls/Sonarr.git; sha=9784a69b5b3c97d65bff3834829441ee21246a8a
          base=lscr.io/linuxserver/sonarr:4.0.17.2952-ls312; sdk=mcr.microsoft.com/dotnet/sdk:6.0
          ver=4.0.17.2952; fw=net6.0; dll=Sonarr.Core.dll; proj=src/NzbDrone.Core/Sonarr.Core.csproj ;;
  *) echo "ERROR: unknown app '$app' (radarr or sonarr)" >&2; exit 2 ;;
esac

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
[[ "$tag" == dev ]] && echo "now: kubectl -n default rollout restart deploy/$app"
exit 0
