load ../helpers

setup() {
  common_setup
  fake kubectl
  script="$REPO_ROOT/scripts/queue/queue.sh"
}

@test "the offline preview needs no cluster and has no credential output" {
  run just plan-queue
  [ "$status" -eq 0 ]
  [[ "$output" == *"Offline preview"* && "$output" == *"services platform-development/receipt-queue"* ]]
  [[ "$output" == *"team-payments/receipt-worker-workload"* && "$output" == *"TCP 4222"* ]]
  [[ "$output" != *'PRIVATE KEY'* && "$output" != *'production'* ]]
  [ -z "$(calls)" ]
}

@test "the operator rejects unsafe requests before reading a cluster" {
  for args in 'runner-install' 'runner-remove --delete-storage' 'runner-verify --apply' 'remove' 'install --force' 'install --apply --delete-storage' 'remove --delete-storage' \
              'remove --dry-run --apply' 'verify --apply' 'run publish real-id' 'run work --interrupt' 'run'; do
    # shellcheck disable=SC2086
    run "$script" $args
    [ "$status" -ne 0 ]
    [[ "$output" == *"usage:"* ]]
  done
  [ -z "$(calls)" ]
}

@test "each server operation shares the dedicated cluster guard" {
  for args in 'runner-install --dry-run' 'runner-install --apply' 'runner-remove --apply' 'runner-verify' \
              'install --dry-run' 'install --apply' 'verify' 'verify --broker-only' 'run publish' 'run work' 'run prove' \
              'remove --apply' 'remove --dry-run --delete-storage'; do
    # shellcheck disable=SC2086
    run "$script" $args
    [ "$status" -ne 0 ]
    [[ "$output" == *"no kubeconfig"* ]]
  done
  [ -z "$(calls)" ]
}
