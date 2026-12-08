#!/usr/bin/env bats
# Divergence and precedence tests for config + flag resolution.
# Uses the `show` command, which prints resolved settings without a substrate.

setup() {
  MUSTER="$(cd "$BATS_TEST_DIRNAME/.." && pwd)/muster"
  # Run from an isolated dir so a stray ./config.sh never leaks in.
  cd "$BATS_TEST_TMPDIR"
}

field() {
  # field <key> <show-output>
  printf '%s\n' "$2" | grep "^$1=" | cut -d= -f2-
}

@test "defaults when no config and no flags" {
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "k3d" ]
  [ "$(field instance "$output")" = "e2e" ]
  [ "$(field external "$output")" = "false" ]
  [ "$(field repo "$output")" = "rancher-com-alpha" ]
  [ "$(field version "$output")" = "head" ]
  [ "$(field out "$output")" = "env" ]
  [ "$(field config "$output")" = "<none>" ]
}

@test "flags override every default" {
  run "$MUSTER" show --provider existing --instance lab \
    --external --repo rancher-alpha --version 2.10.1 --out json
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "existing" ]
  [ "$(field instance "$output")" = "lab" ]
  [ "$(field external "$output")" = "true" ]
  [ "$(field repo "$output")" = "rancher-alpha" ]
  [ "$(field version "$output")" = "2.10.1" ]
  [ "$(field out "$output")" = "json" ]
}

@test "an unknown --repo channel is rejected" {
  run "$MUSTER" show --repo rancher-bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown --repo"* ]]
}

@test "environment overrides the top-level defaults" {
  export PROVIDER=docker INSTANCE=lab EXTERNAL=true
  export RANCHER_REPO=rancher-alpha RANCHER_IMAGE_TAG=2.10.1 OUT=json
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "docker" ]
  [ "$(field instance "$output")" = "lab" ]
  [ "$(field external "$output")" = "true" ]
  [ "$(field repo "$output")" = "rancher-alpha" ]
  [ "$(field version "$output")" = "2.10.1" ]
  [ "$(field out "$output")" = "json" ]
}

@test "flags win over the environment for the top-level vars" {
  export PROVIDER=docker INSTANCE=lab OUT=json
  run "$MUSTER" show --provider existing --instance cli --out cypress
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "existing" ]
  [ "$(field instance "$output")" = "cli" ]
  [ "$(field out "$output")" = "cypress" ]
}

@test "--password is accepted and requires a value" {
  run "$MUSTER" show --password s3cret
  [ "$status" -eq 0 ]
  run "$MUSTER" show --password
  [ "$status" -ne 0 ]
}

@test "explicit --config seeds values" {
  cat > cfg.sh <<'EOF'
PROVIDER="existing"
INSTANCE="seeded"
RANCHER_REPO="rancher-prime"
RANCHER_IMAGE_TAG="2.10.1"
OUT="cypress"
EXTERNAL="true"
EOF
  run "$MUSTER" show --config cfg.sh
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "existing" ]
  [ "$(field instance "$output")" = "seeded" ]
  [ "$(field repo "$output")" = "rancher-prime" ]
  [ "$(field version "$output")" = "2.10.1" ]
  [ "$(field out "$output")" = "cypress" ]
  [ "$(field external "$output")" = "true" ]
}

@test "flags win over config file" {
  cat > cfg.sh <<'EOF'
PROVIDER="existing"
INSTANCE="seeded"
RANCHER_REPO="rancher-prime"
OUT="cypress"
EOF
  run "$MUSTER" show --config cfg.sh --provider k3d --repo rancher-latest --version head --out env
  [ "$status" -eq 0 ]
  [ "$(field provider "$output")" = "k3d" ]
  [ "$(field instance "$output")" = "seeded" ]
  [ "$(field repo "$output")" = "rancher-latest" ]
  [ "$(field version "$output")" = "head" ]
  [ "$(field out "$output")" = "env" ]
}

@test "implicit ./config.sh is discovered" {
  cat > config.sh <<'EOF'
INSTANCE="autoload"
RANCHER_REPO="rancher-alpha"
EOF
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field instance "$output")" = "autoload" ]
  [ "$(field repo "$output")" = "rancher-alpha" ]
  [ "$(field config "$output")" = "./config.sh" ]
}

@test "explicit --config overrides implicit ./config.sh" {
  cat > config.sh <<'EOF'
INSTANCE="implicit"
EOF
  cat > other.sh <<'EOF'
INSTANCE="explicit"
EOF
  run "$MUSTER" show --config other.sh
  [ "$status" -eq 0 ]
  [ "$(field instance "$output")" = "explicit" ]
}

@test "flag order is irrelevant" {
  run "$MUSTER" show --out json --provider existing --instance x
  [ "$(field provider "$output")" = "existing" ]
  [ "$(field out "$output")" = "json" ]
  [ "$(field instance "$output")" = "x" ]
}

@test "missing --config path is a hard error" {
  run "$MUSTER" show --config /no/such/file.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *"config file not readable"* ]]
}

@test "a flag missing its value is rejected" {
  run "$MUSTER" show --provider
  [ "$status" -ne 0 ]
}

@test "--external is idempotent" {
  run "$MUSTER" show --external --external
  [ "$status" -eq 0 ]
  [ "$(field external "$output")" = "true" ]
}

@test "unexpected positional argument is rejected" {
  run "$MUSTER" show stray
  [ "$status" -ne 0 ]
  [[ "$output" == *"unexpected argument"* ]]
}

# --- --ui-offline ------------------------------------------------------------

@test "--ui-offline accepts the four modes" {
  for mode in true false dynamic auto; do
    run "$MUSTER" show --ui-offline "$mode"
    [ "$status" -eq 0 ] || {
      echo "rejected: $mode"
      false
    }
    [ "$(field ui_offline "$output")" = "$mode" ]
  done
}

@test "--ui-offline defaults to dynamic" {
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field ui_offline "$output")" = "<dynamic>" ]
}

@test "--ui-offline rejects an unknown mode" {
  run "$MUSTER" show --ui-offline maybe
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown --ui-offline: maybe (true|false|dynamic|auto)"* ]]
}

@test "--ui-offline tells the env when flags are silent" {
  export MUSTER_UI_OFFLINE=auto
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field ui_offline "$output")" = "auto" ]
}

# --- HA topology flags -------------------------------------------------------

@test "--replicas and --servers default to 1" {
  run "$MUSTER" show
  [ "$status" -eq 0 ]
  [ "$(field replicas "$output")" = "1" ]
  [ "$(field servers "$output")" = "1" ]
}

@test "--replicas and --servers are parsed and shown" {
  run "$MUSTER" show --replicas 3 --servers 3
  [ "$status" -eq 0 ]
  [ "$(field replicas "$output")" = "3" ]
  [ "$(field servers "$output")" = "3" ]
}

@test "a non-positive replica count is rejected" {
  for n in 0 -1 abc 1.5 10x; do
    run "$MUSTER" show --replicas "$n"
    [ "$status" -ne 0 ] || {
      echo "accepted replicas=$n"
      false
    }
    [[ "$output" == *"--replicas must be a positive integer (got '$n')"* ]]
  done
}

@test "a non-positive server count is rejected" {
  for n in 0 -1 abc 1.5 10x; do
    run "$MUSTER" show --servers "$n"
    [ "$status" -ne 0 ] || {
      echo "accepted servers=$n"
      false
    }
    [[ "$output" == *"--servers must be a positive integer (got '$n')"* ]]
  done
}

@test "--external-hostname implies external and records the host" {
  run "$MUSTER" show --external-hostname rancher.example.com
  [ "$status" -eq 0 ]
  [ "$(field external "$output")" = "true" ]
  [ "$(field external_hostname "$output")" = "rancher.example.com" ]
}

@test "--external-hostname strips a scheme and trailing slash" {
  run "$MUSTER" show --external-hostname https://rancher.example.com/
  [ "$status" -eq 0 ]
  [ "$(field external_hostname "$output")" = "rancher.example.com" ]
}

@test "external_hostname is <none> by default" {
  run "$MUSTER" show
  [ "$(field external_hostname "$output")" = "<none>" ]
}
