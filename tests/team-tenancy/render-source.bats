#!/usr/bin/env bats
# Tests for scripts/team-tenancy/render-source.sh (task 2.4): the canonical snapshot of a valid
# folder, and refusal of a name that does not match its file, a second file with the same name, a
# *.yml file, YAML in a subfolder, a file with two documents and an empty folder (which --validate
# accepts).
# covers: scripts/team-tenancy/render-source.sh
# covers: scripts/team-tenancy/lib.sh

load ../helpers
load fixture

setup() {
  tt_setup
}

@test "a valid folder renders the hash, then the canonical snapshot" {
  tt_team payments 'name: payments' 'displayName: Payments' 'codeowners: [u-ways]' 'members: [b@example.org, a@example.org]' 'quota: {cpu: "4"}'
  tt_team catalogue
  run scripts/team-tenancy/render-source.sh
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" =~ ^[0-9a-f]{64}$ ]]
  [[ "${lines[1]}" == '{"schemaVersion":1,"teams":[{"codeowners":["u-ways"],"description":"","displayName":"Catalogue",'* ]]
  [[ "${lines[1]}" == *'"members":["a@example.org","b@example.org"],"name":"payments"'* ]]
  [ "$(printf '%s' "${lines[1]}" | sha256sum | cut -d' ' -f1)" = "${lines[0]}" ]
}

@test "--validate lists every valid team" {
  tt_team payments
  tt_team catalogue
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 0 ]
  [ "$output" = $'valid: catalogue\nvalid: payments' ]
}

@test "a name that does not match its file names the file, the field and the expected value" {
  tt_team payments 'name: billing' 'displayName: Billing' 'codeowners: [u-ways]'
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 1 ]
  [[ "$output" == *'payments.yaml: name: "billing" must equal the file name: expected payments'* ]]
}

@test "a second file that declares the same name is refused" {
  tt_team payments
  tt_team payments-copy 'name: payments' 'displayName: Payments' 'codeowners: [u-ways]'
  run scripts/team-tenancy/render-source.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *'payments-copy.yaml: name: "payments" must equal the file name'* ]]
}

@test "a .yml file is not ignored" {
  tt_team payments
  printf 'name: billing\n' >"$TEAMS/billing.yml"
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"billing.yml: team files must end in .yaml"* ]]
}

@test "YAML in a subfolder is refused" {
  tt_team payments
  mkdir -p "$TEAMS/old"
  cp "$TEAMS/payments.yaml" "$TEAMS/old/payments.yaml"
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"old/payments.yaml: team files live directly in teams/"* ]]
}

@test "a file with two documents is refused" {
  printf 'name: a\n---\nname: b\n' >"$TEAMS/two.yaml"
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"two.yaml: a team file must hold one YAML document"* ]]
}

@test "an empty folder is refused for publishing and valid for checking" {
  printf '# Teams\n' >"$TEAMS/README.md"
  run scripts/team-tenancy/render-source.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"publishing an empty set is refused"* ]]
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 0 ]
  [ "$output" = "no teams" ]
}

@test "the repository's teams/ renders the three seeded teams, and any added team" {
  unset TEAMS_DIR
  run scripts/team-tenancy/render-source.sh --validate
  [ "$status" -eq 0 ]
  for team in catalogue payments platform; do
    grep -qx "valid: $team" <<<"$output"
  done
  run ! grep -v '^valid: [a-z0-9-]*$' <<<"$output"
}
