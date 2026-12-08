#!/usr/bin/env bats
# A head build seeds its system charts from a rancher-assets -dev image chosen by
# one policy and nothing else: the charts branch the image names, the
# rancher-turtles version in the rancher build.yaml matched exactly, the newest
# tag whose charts commit lists it, and a hard stop when none does. Release and GA
# installs are left exactly as they were.
#
# skopeo, git, curl, helm and kubectl are stubbed: these assert the decisions and
# the commands those decisions would run.

HEAD_SHA=3cf7229807aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NEWER_SHA=ffffffffffffffffffffffffffffffffffffffff
OLD_SHA=e743814ad36ad8f36387ad282ddeb1111b165ae7
TURTLES=111.0.1+up0.28.1-rc.0
SEED_TAG=v2.16-20261208T1504Z-dev

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=../lib/util.sh
  . "$ROOT/lib/util.sh"
  # shellcheck source=../lib/ui.sh
  . "$ROOT/lib/ui.sh"
  # shellcheck source=../lib/helm.sh
  . "$ROOT/lib/helm.sh"
  # shellcheck source=../lib/gates.sh
  . "$ROOT/lib/gates.sh"
  # shellcheck source=../lib/mirror.sh
  . "$ROOT/lib/mirror.sh"
  # shellcheck source=../lib/plan.sh
  . "$ROOT/lib/plan.sh"

  CALLS="$BATS_TEST_TMPDIR/calls"
  INSTALL_LOG="$BATS_TEST_TMPDIR/install"
  : >"$CALLS"
  : >"$INSTALL_LOG"

  # The registry publishes the prod snapshot, three 2.16 -dev tags and a 2.15 one.
  TAGS="v2.16-20261126T1714Z v2.16-20261208T1442Z-dev $SEED_TAG v2.16-20261209T0900Z-dev v2.15-20261208T1504Z-dev"
  # The newest tag is built from a later commit that only has the previous turtles
  # rc; the two older ones are built from the commit that has the required one.
  declare -gA TAG_COMMIT=(
    [v2.16-20261208T1442Z-dev]="$HEAD_SHA"
    [$SEED_TAG]="$HEAD_SHA"
    [v2.16-20261209T0900Z-dev]="$NEWER_SHA"
    [v2.15-20261208T1504Z-dev]="$OLD_SHA"
  )
  declare -gA TAG_BRANCH=()
  declare -gA INDEX_TURTLES=(
    [$HEAD_SHA]="$TURTLES"
    [$NEWER_SHA]="111.0.0+up0.28.0"
    [$OLD_SHA]="111.0.0+up0.28.0"
  )
  BUILD_TURTLES="$TURTLES"
  BUILD_BRANCH_LINE=""
  BUILD_YAML_REFS="release/v2.16 main"
  BUILD_YAML_FAIL=0
  INDEX_FAIL=0
  IMAGE_BRANCH=dev-v2.16
  LIVE_HEAD="$HEAD_SHA"
  SKOPEO_MODE=ok
  KUBECTL_FAIL_GET=0
  CHART_HAS_ASSETS=1
  REPO_COMMIT=""

  unset MUSTER_ASSETS_TAG RANCHER_IMAGE_TAG_FROM_CHART RANCHER_IMAGE MUSTER_UI_OFFLINE DASHBOARD_DIST
  unset RANCHER_ASSETS_TAG RANCHER_ASSETS_REPO RANCHER_ASSETS_COMMIT RANCHER_ASSETS_BRANCH AIRGAP EXTERNAL CHANNEL_SOURCE
  MUSTER_CHARTS_REFRESH_TIMEOUT=0
  MUSTER_CHARTS_REFRESH_INTERVAL=0
  RANCHER_REPO=rancher-com-rc
  RANCHER_CHART_VERSION=2.16.0
  RANCHER_IMAGE_TAG_RESOLVED=v2.16-head

  require_cmd() { :; }
  helm_install_cert_manager() { :; }
  sleep() { :; }
}

skopeo() {
  echo "skopeo $*" >>"$CALLS"
  case "$1" in
    list-tags)
      case "$SKOPEO_MODE" in
        fail) return 1 ;;
        empty) return 0 ;;
        garbage)
          printf 'Fatal: not json\n<html>502 Bad Gateway</html>\n{ "Tags": [ \n'
          return 0
          ;;
      esac
      printf '{\n    "Repository": "docker.io/rancher/rancher-assets",\n    "Tags": [\n'
      local t
      for t in $TAGS; do printf '        "%s",\n' "$t"; done
      printf '    ]\n}\n'
      ;;
    inspect)
      if [ "$2" = --config ]; then
        if [ -n "$IMAGE_BRANCH" ]; then
          printf '{"config":{"Env":["PATH=/usr/bin","CATTLE_CHART_DEFAULT_BRANCH=%s","CATTLE_X=1"]}}\n' "$IMAGE_BRANCH"
        else
          printf '{"config":{"Env":["PATH=/usr/bin","CATTLE_X=1"]}}\n'
        fi
        return 0
      fi
      local ref c b
      ref="${2##*:}"
      c="${TAG_COMMIT[$ref]:-}"
      b="${TAG_BRANCH[$ref]-dev-v2.16}"
      printf '{\n  "Labels": {\n    "io.rancher.charts.commit": "%s",\n    "io.rancher.charts.branch": "%s"\n  }\n}\n' "$c" "$b"
      ;;
  esac
}

git() {
  echo "git $*" >>"$CALLS"
  if [ "$1" = ls-remote ]; then
    case "$3" in
      refs/heads/dev-v2.16) [ -z "$LIVE_HEAD" ] || printf '%s\t%s\n' "$LIVE_HEAD" "$3" ;;
    esac
  fi
  return 0
}

# raw.githubusercontent.com: the rancher build.yaml per ref and the charts
# index.yaml per commit.
curl() {
  echo "curl $*" >>"$CALLS"
  local url="${*: -1}" ref sha v
  case "$url" in
    */build.yaml)
      [ "$BUILD_YAML_FAIL" != 1 ] || return 22
      ref="${url#https://raw.githubusercontent.com/rancher/rancher/}"
      ref="${ref%/build.yaml}"
      case " $BUILD_YAML_REFS " in *" $ref "*) ;; *) return 22 ;; esac
      printf '# build\ndefaultAssetsImage: rancher/rancher-assets:v2.16-x-dev\n'
      [ -z "$BUILD_BRANCH_LINE" ] || printf 'chartDefaultBranch: %s\n' "$BUILD_BRANCH_LINE"
      [ -z "$BUILD_TURTLES" ] || printf 'turtlesVersion: %s\n' "$BUILD_TURTLES"
      ;;
    */index.yaml)
      [ "$INDEX_FAIL" != 1 ] || return 22
      sha="${url%/index.yaml}"
      sha="${sha##*/}"
      printf 'apiVersion: v1\nentries:\n  fleet:\n  - apiVersion: v2\n    version: %s\n' "$TURTLES"
      printf '  rancher-turtles:\n'
      for v in ${INDEX_TURTLES[$sha]:-}; do
        printf '  - apiVersion: v2\n    created: "2026-12-08T00:00:00Z"\n    version: %s\n' "$v"
      done
      printf '  rancher-webhook:\n  - apiVersion: v2\n    version: 1.0.0\n'
      ;;
    *) return 22 ;;
  esac
}

helm() {
  echo "helm $*" >>"$CALLS"
  case "$1" in
    template)
      # Renders the assets image the way the chart would: its own pin unless a
      # --set-string overrides the repository or the tag.
      local a r=rancher/rancher-assets t=v2.16-20261126T1714Z
      for a in "$@"; do
        case "$a" in
          assetsImage.repository=*) r="${a#*=}" ;;
          assetsImage.tag=*) t="${a#*=}" ;;
        esac
      done
      printf '        image: "%s:%s"\n' "$r" "$t"
      ;;
    show)
      if [ "$CHART_HAS_ASSETS" = 1 ]; then
        printf 'replicas: 3\nassetsImage:\n  repository: rancher/rancher-assets\n  tag: v2.16-20261126T1714Z\n\ncertmanager:\n  version: ""\n'
      else
        printf 'replicas: 3\ncertmanager:\n  version: ""\n'
      fi
      ;;
    --kubeconfig)
      shift 2
      printf '%s\n' "$*" >"$INSTALL_LOG"
      ;;
  esac
  return 0
}

kubectl() {
  echo "kubectl $*" >>"$CALLS"
  case "$*" in
    *"get clusterrepo"*)
      [ "$KUBECTL_FAIL_GET" = 1 ] && return 1
      printf '%s' "$REPO_COMMIT"
      ;;
  esac
  return 0
}

# Negated greps do not fail a bats test on every version, so spell the refusal.
refute_in() {
  if grep -qE -- "$1" "$2"; then
    echo "unexpected match for '$1' in $2:" >&2
    cat "$2" >&2
    return 1
  fi
}

# --- policy: branch ----------------------------------------------------------

@test "the charts branch is the one the image names in CATTLE_CHART_DEFAULT_BRANCH" {
  IMAGE_BRANCH=dev-v2.16
  run head_chart_branch rancher/rancher v2.16-head 2.16 ""
  [ "$output" = "dev-v2.16" ]
  grep -q 'skopeo inspect --config .*docker://rancher/rancher:v2.16-head' "$CALLS"
  IMAGE_BRANCH=main
  run head_chart_branch rancher/rancher v2.16-head 2.16 "dev-v2.16"
  [ "$output" = "main" ]
}

@test "the image's branch wins over build.yaml; build.yaml wins over dev-vX.Y" {
  IMAGE_BRANCH=""
  run head_chart_branch rancher/rancher v2.16-head 2.16 "dev-v2.16-x"
  [ "$output" = "dev-v2.16-x" ]
  run head_chart_branch rancher/rancher v2.16-head 2.16 ""
  [ "$output" = "dev-v2.16" ]
}

@test "a seed is taken from the branch the image names, and a tag built from another branch is skipped" {
  IMAGE_BRANCH=dev-v2.16
  TAG_BRANCH[v2.16-20261209T0900Z-dev]=main
  INDEX_TURTLES[$NEWER_SHA]="$TURTLES"
  helm_resolve_assets 2>"$BATS_TEST_TMPDIR/err"
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  [ "$RANCHER_ASSETS_BRANCH" = dev-v2.16 ]
  grep -q 'built from main, not dev-v2.16' "$BATS_TEST_TMPDIR/err"
  refute_in "curl .*/${NEWER_SHA}/index.yaml" "$CALLS"
}

@test "an image that names another charts branch selects against that branch" {
  IMAGE_BRANCH=main
  TAG_BRANCH[$SEED_TAG]=main
  TAG_BRANCH[v2.16-20261209T0900Z-dev]=dev-v2.16
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  [ "$RANCHER_ASSETS_BRANCH" = main ]
}

@test "release-vX.Y is never read for seed selection" {
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  refute_in 'release-v' "$CALLS"
  refute_in 'git ls-remote' "$CALLS"
}

# --- policy: turtles ---------------------------------------------------------

@test "the required turtles version is turtlesVersion from the build.yaml of the release branch" {
  helm_resolve_assets 2>"$BATS_TEST_TMPDIR/err"
  grep -q 'curl .*/rancher/rancher/release/v2.16/build.yaml' "$CALLS"
  grep -q "listing rancher-turtles ${TURTLES}" "$BATS_TEST_TMPDIR/err"
}

@test "build.yaml falls back to main when the release branch has none; a bare head reads main" {
  BUILD_YAML_REFS=main
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  grep -q 'release/v2.16/build.yaml' "$CALLS"
  grep -q 'rancher/rancher/main/build.yaml' "$CALLS"
  : >"$CALLS"
  RANCHER_IMAGE_TAG_RESOLVED=head
  RANCHER_CHART_VERSION=2.16.0-abc1234-head
  helm_resolve_assets 2>/dev/null
  refute_in 'release/v' "$CALLS"
  grep -q 'rancher/rancher/main/build.yaml' "$CALLS"
}

@test "the turtles version must match exactly: a newer rc, a GA and a longer rc are all rejected" {
  local v
  for v in 111.0.1+up0.28.1-rc.1 111.0.1+up0.28.1 111.0.1+up0.28.1-rc.00 111.0.0+up0.28.1-rc.0; do
    INDEX_TURTLES[$HEAD_SHA]="$v"
    run helm_resolve_assets
    [ "$status" -ne 0 ]
  done
  INDEX_TURTLES[$HEAD_SHA]="111.0.0+up0.28.0 $TURTLES"
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
}

@test "only the rancher-turtles entry counts, not another chart at the same version" {
  INDEX_TURTLES[$HEAD_SHA]=""
  run helm_resolve_assets
  [ "$status" -ne 0 ]
}

@test "the newest tag that lists the required turtles version wins, older commits are never read" {
  INDEX_TURTLES[$NEWER_SHA]="$TURTLES"
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "v2.16-20261209T0900Z-dev" ]
  [ "$RANCHER_ASSETS_COMMIT" = "$NEWER_SHA" ]
  refute_in "curl .*/${HEAD_SHA}/index.yaml" "$CALLS"
}

@test "a newer tag without the required turtles version is skipped for an older one that has it" {
  helm_resolve_assets 2>"$BATS_TEST_TMPDIR/err"
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  [ "$RANCHER_ASSETS_COMMIT" = "$HEAD_SHA" ]
  grep -q "v2.16-20261209T0900Z-dev (ffffffffff) does not list rancher-turtles ${TURTLES}" "$BATS_TEST_TMPDIR/err"
}

@test "two tags built from one commit read that commit's index once" {
  TAGS="v2.16-20261208T1442Z-dev v2.16-20261208T1443Z-dev $SEED_TAG"
  TAG_COMMIT[v2.16-20261208T1443Z-dev]="$NEWER_SHA"
  TAG_COMMIT[$SEED_TAG]="$NEWER_SHA"
  TAG_COMMIT[v2.16-20261208T1442Z-dev]="$NEWER_SHA"
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [ "$(grep -c "index.yaml" "$CALLS")" -eq 1 ]
}

# --- policy: no qualifying seed is a hard stop ----------------------------------

@test "no tag lists the required turtles version: die, nonzero, and nothing is installed" {
  INDEX_TURTLES[$HEAD_SHA]="111.0.0+up0.28.0"
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [[ "$output" == *"no v2.16-<time>-dev tag"* ]]
  [[ "$output" == *"rancher-turtles ${TURTLES}"* ]]
  run helm_install_rancher /tmp/kc rancher.example.com
  [ "$status" -ne 0 ]
  [ ! -s "$INSTALL_LOG" ]
}

@test "no tag is built from the image's branch: die, never the chart's own seed" {
  TAG_BRANCH=([v2.16-20261208T1442Z-dev]=main [$SEED_TAG]=main [v2.16-20261209T0900Z-dev]=main)
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [[ "$output" == *"built from dev-v2.16"* ]]
  [ ! -s "$INSTALL_LOG" ]
}

@test "an unreadable registry, an empty list or garbage is a die for a head build" {
  local m
  for m in empty fail garbage; do
    SKOPEO_MODE=$m
    run helm_resolve_assets
    [ "$status" -ne 0 ]
    [[ "$output" == *"no v2.16-<time>-dev tag"* ]]
  done
}

@test "an unreadable build.yaml is a die, naming the missing turtlesVersion" {
  BUILD_YAML_FAIL=1
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [[ "$output" == *"turtlesVersion"* ]]
  BUILD_YAML_FAIL=0
  BUILD_TURTLES=""
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [[ "$output" == *"turtlesVersion"* ]]
}

@test "an unreadable charts index is a die" {
  INDEX_FAIL=1
  run helm_resolve_assets
  [ "$status" -ne 0 ]
}

@test "a head tag that names no line is a die" {
  RANCHER_IMAGE_TAG_RESOLVED=head
  RANCHER_CHART_VERSION=latest
  IMAGE_BRANCH=""
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot tell which release line"* ]]
}

@test "the scan stops at MUSTER_ASSETS_SCAN_MAX tags and dies" {
  MUSTER_ASSETS_SCAN_MAX=1
  run helm_resolve_assets
  [ "$status" -ne 0 ]
  [ "$(grep -c '^skopeo inspect docker' "$CALLS")" -eq 1 ]
}

@test "a tag with no charts commit label is skipped" {
  TAG_COMMIT[v2.16-20261209T0900Z-dev]=""
  helm_resolve_assets 2>"$BATS_TEST_TMPDIR/err"
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  grep -q 'v2.16-20261209T0900Z-dev has no charts commit label' "$BATS_TEST_TMPDIR/err"
}

# --- policy: pin and explicit override -----------------------------------------

@test "the tag, repository, commit and branch are pinned together" {
  helm_resolve_assets 2>/dev/null
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
  [ "$RANCHER_ASSETS_REPO" = "rancher/rancher-assets" ]
  [ "$RANCHER_ASSETS_COMMIT" = "$HEAD_SHA" ]
  [ "$RANCHER_ASSETS_BRANCH" = "dev-v2.16" ]
}

@test "a pre-2.16 chart without assetsImage is not a head seed case: nothing resolved, no lookups" {
  CHART_HAS_ASSETS=0
  helm_resolve_assets
  [ -z "$RANCHER_ASSETS_TAG" ]
  refute_in 'skopeo|curl' "$CALLS"
}

@test "an explicit --assets-tag bypasses the selection and warns that it does" {
  MUSTER_ASSETS_TAG=v2.16-custom
  helm_resolve_assets 2>"$BATS_TEST_TMPDIR/err"
  [ "$RANCHER_ASSETS_TAG" = "v2.16-custom" ]
  [ -z "$RANCHER_ASSETS_COMMIT" ]
  grep -q 'WARN.*--assets-tag v2.16-custom bypasses the seed policy' "$BATS_TEST_TMPDIR/err"
  refute_in 'skopeo|curl' "$CALLS"
}

@test "an explicit --assets-tag is installed even when no seed would qualify" {
  MUSTER_ASSETS_TAG=v2.16-custom
  INDEX_TURTLES[$HEAD_SHA]=""
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  grep -q -- '--set-string assetsImage.tag=v2.16-custom' "$INSTALL_LOG"
}

@test "--assets-tag none keeps the chart's own tag, with no lookups" {
  MUSTER_ASSETS_TAG=none
  helm_resolve_assets
  [ -z "$RANCHER_ASSETS_TAG" ]
  [ ! -s "$CALLS" ]
  INDEX_TURTLES[$HEAD_SHA]=""
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  [ -s "$INSTALL_LOG" ]
  refute_in 'assetsImage' "$INSTALL_LOG"
}

# --- helm install arguments --------------------------------------------------

@test "head install carries assetsImage.tag and keeps extraEnv at 0 and 1" {
  MUSTER_UI_OFFLINE=true
  RANCHER_IMAGE=rancher/rancher
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  grep -q -- "--set-string assetsImage.tag=${SEED_TAG}" "$INSTALL_LOG"
  grep -q 'extraEnv\[1\].name=CATTLE_UI_OFFLINE_PREFERRED' "$INSTALL_LOG"
  refute_in 'extraEnv\[[2-9]\]' "$INSTALL_LOG"
}

@test "head install sets the assets repository with the tag, from the chart's own value" {
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  grep -q -- '--set-string assetsImage.repository=rancher/rancher-assets' "$INSTALL_LOG"
  grep -q -- "--set-string assetsImage.tag=${SEED_TAG}" "$INSTALL_LOG"
}

# --- release and GA are unchanged -----------------------------------------------

@test "a pinned release resolves nothing and reads no registry" {
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  helm_resolve_assets
  [ -z "$RANCHER_ASSETS_TAG" ]
  [ ! -s "$CALLS" ]
}

@test "a chart-named image (GA) resolves nothing" {
  RANCHER_IMAGE_TAG_FROM_CHART=1
  helm_resolve_assets
  [ -z "$RANCHER_ASSETS_TAG" ]
  [ ! -s "$CALLS" ]
}

@test "release install does not carry assetsImage.tag" {
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  RANCHER_CHART_VERSION=2.16.1
  RANCHER_IMAGE=rancher/rancher
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  [ -s "$INSTALL_LOG" ]
  refute_in assetsImage "$INSTALL_LOG"
  refute_in 'skopeo|curl|git ls-remote|helm show' "$CALLS"
}

@test "GA install (image named by the chart) does not carry assetsImage.tag" {
  RANCHER_IMAGE_TAG_FROM_CHART=1
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  RANCHER_CHART_VERSION=2.16.1
  RANCHER_IMAGE=rancher/rancher
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  [ -s "$INSTALL_LOG" ]
  refute_in assetsImage "$INSTALL_LOG"
}

@test "CATTLE_SYSTEM_CATALOG is never set" {
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  refute_in 'CATTLE_SYSTEM_CATALOG' "$INSTALL_LOG"
  ! grep -n 'CATTLE_SYSTEM_CATALOG' "$ROOT"/lib/*.sh "$ROOT/muster"
}

# --- charts gate: pinned seed or live head ---------------------------------------

pin() {
  RANCHER_ASSETS_TAG="$SEED_TAG"
  RANCHER_ASSETS_COMMIT="$HEAD_SHA"
  RANCHER_ASSETS_BRANCH=dev-v2.16
}

@test "gate passes when status.commit is the pinned seed, logging both commits" {
  pin
  REPO_COMMIT="$HEAD_SHA"
  LIVE_HEAD="$NEWER_SHA"
  run gates_verify_head_charts /tmp/kc
  [ "$status" -eq 0 ]
  [[ "$output" == *"pinned seed 3cf7229807"* ]]
  [[ "$output" == *"live dev-v2.16 head ffffffffff"* ]]
}

@test "gate accepts drift to the live dev head and logs the pinned and the live commit" {
  pin
  REPO_COMMIT="$NEWER_SHA"
  LIVE_HEAD="$NEWER_SHA"
  run gates_verify_head_charts /tmp/kc
  [ "$status" -eq 0 ]
  [[ "$output" == *"moved on to the live dev-v2.16 head ffffffffff"* ]]
  [[ "$output" == *"pinned seed was 3cf7229807"* ]]
}

@test "gate never forces a refresh of the repo" {
  pin
  REPO_COMMIT="$HEAD_SHA"
  run gates_verify_head_charts /tmp/kc
  [ "$status" -eq 0 ]
  refute_in 'patch|forceUpdate' "$CALLS"
}

@test "gate dies, naming both commits, when the repo is on neither the pinned seed nor the live head" {
  pin
  REPO_COMMIT=e8efb92c00000000000000000000000000000000
  LIVE_HEAD="$NEWER_SHA"
  run gates_verify_head_charts /tmp/kc
  [ "$status" -ne 0 ]
  [[ "$output" == *"rancher-charts stayed at 'e8efb92c"* ]]
  [[ "$output" == *"pinned seed is ${HEAD_SHA}"* ]]
  [[ "$output" == *"live dev-v2.16 head is ${NEWER_SHA}"* ]]
  [[ "$output" == *"capi-webhook-service"* ]]
}

@test "gate dies when reading the clusterrepo keeps failing" {
  pin
  KUBECTL_FAIL_GET=1
  run gates_verify_head_charts /tmp/kc
  [ "$status" -ne 0 ]
  [[ "$output" == *"rancher-charts stayed at 'none'"* ]]
}

@test "gate waits again when the repo is not there yet" {
  pin
  MUSTER_CHARTS_REFRESH_TIMEOUT=20
  MUSTER_CHARTS_REFRESH_INTERVAL=10
  REPO_COMMIT=e8efb92c00000000000000000000000000000000
  run gates_verify_head_charts /tmp/kc
  [ "$status" -ne 0 ]
  [ "$(grep -c 'get clusterrepo' "$CALLS")" -eq 3 ]
}

@test "gate has nothing to verify without a pinned seed (explicit --assets-tag)" {
  RANCHER_ASSETS_TAG=v2.16-custom
  run gates_verify_head_charts /tmp/kc
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "gate does nothing for a release install" {
  pin
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  run gates_verify_head_charts /tmp/kc
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

# --- one resolution for plan, mirror and install ------------------------------

@test "the mirror renders the chart with the same assets tag and repository as install" {
  helm_assets_ensure 2>/dev/null
  run mirror_chart_images
  [ "$status" -eq 0 ]
  [ "$output" = "rancher/rancher-assets:${SEED_TAG}" ]
  grep -E '^helm template .*assetsImage.repository=rancher/rancher-assets' "$CALLS" | grep -q "assetsImage.tag=${SEED_TAG}"
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  grep -q -- "--set-string assetsImage.tag=${RANCHER_ASSETS_TAG}" "$INSTALL_LOG"
  [ "$RANCHER_ASSETS_TAG" = "$SEED_TAG" ]
}

@test "the mirror renders the chart's own assets image when nothing is overridden" {
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  run mirror_chart_images
  [ "$status" -eq 0 ]
  [ "$output" = "rancher/rancher-assets:v2.16-20261126T1714Z" ]
  refute_in 'helm template .*assetsImage' "$CALLS"
}

@test "a head build resolves the seed once across mirror and install" {
  helm_assets_ensure 2>/dev/null
  mirror_chart_images >/dev/null 2>&1
  # A newer qualifying tag published after the first resolution must not be picked up.
  TAGS="$TAGS v2.16-20261209T1000Z-dev"
  TAG_COMMIT[v2.16-20261209T1000Z-dev]="$HEAD_SHA"
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  [ "$(grep -c '^skopeo list-tags' "$CALLS")" -eq 1 ]
  [ "$(grep -c 'build.yaml' "$CALLS")" -eq 1 ]
  grep -q -- "--set-string assetsImage.tag=${SEED_TAG}" "$INSTALL_LOG"
}

@test "plan and install report the same assets tag" {
  plan_row() { printf '%s=%s\n' "$1" "$2" >>"$BATS_TEST_TMPDIR/rows"; }
  helm_resolve_version() { :; }
  PROVIDER=k3d INSTANCE=x EXTERNAL=false RANCHER_CHART_URL=u
  plan_report >/dev/null 2>&1 || true
  grep -q "^assets tag=rancher/rancher-assets:${SEED_TAG}\$" "$BATS_TEST_TMPDIR/rows"
  grep -q '^assets charts=dev-v2.16 3cf7229807$' "$BATS_TEST_TMPDIR/rows"
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  grep -q -- "--set-string assetsImage.tag=${SEED_TAG}" "$INSTALL_LOG"
  [ "$(grep -c '^skopeo list-tags' "$CALLS")" -eq 1 ]
}

@test "resolution is redone when the resolved build changes" {
  helm_assets_ensure 2>/dev/null
  [ -n "$RANCHER_ASSETS_TAG" ]
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  helm_assets_ensure
  [ -z "$RANCHER_ASSETS_TAG" ]
  [ -z "$RANCHER_ASSETS_COMMIT" ]
}

@test "no assets flags are produced when no tag was resolved" {
  RANCHER_IMAGE_TAG_RESOLVED=v2.16.1
  helm_assets_ensure
  helm_assets_set_args
  [ "${#RANCHER_ASSETS_SET_ARGS[@]}" -eq 0 ]
  helm_install_rancher /tmp/kc rancher.example.com 2>/dev/null
  refute_in 'assetsImage' "$INSTALL_LOG"
}

@test "the repository override is the chart's own, never another repository" {
  helm_assets_ensure 2>/dev/null
  helm_assets_set_args
  [ "${RANCHER_ASSETS_SET_ARGS[1]}" = "assetsImage.repository=rancher/rancher-assets" ]
  CHART_HAS_ASSETS=0
  RANCHER_IMAGE_TAG_RESOLVED=head
  RANCHER_CHART_VERSION=2.16.0-x-head
  helm_assets_ensure
  helm_assets_set_args
  [ "${#RANCHER_ASSETS_SET_ARGS[@]}" -eq 0 ]
}

# --- helpers ---------------------------------------------------------------------

@test "commit_matches accepts an abbreviated id on either side" {
  commit_matches 3cf7229807 "$HEAD_SHA"
  commit_matches "$HEAD_SHA" 3cf7229807
  run commit_matches abc123 "$HEAD_SHA"
  [ "$status" -ne 0 ]
  run commit_matches "" "$HEAD_SHA"
  [ "$status" -ne 0 ]
}

@test "build_yaml_value reads a scalar and strips quotes" {
  run build_yaml_value turtlesVersion <<<$'a: 1\nturtlesVersion: "111.0.1+up0.28.1-rc.0"\n'
  [ "$output" = "$TURTLES" ]
  run build_yaml_value missing <<<$'a: 1\n'
  [ -z "$output" ]
}

@test "charts_index_lists accepts a quoted version and refuses a prefix" {
  INDEX_TURTLES[$HEAD_SHA]="\"$TURTLES\""
  charts_index_lists "$HEAD_SHA" rancher-turtles "$TURTLES"
  INDEX_TURTLES[$HEAD_SHA]="${TURTLES}0"
  run charts_index_lists "$HEAD_SHA" rancher-turtles "$TURTLES"
  [ "$status" -ne 0 ]
}
