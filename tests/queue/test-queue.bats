#!/usr/bin/env bats
# The disposable broker run is separate from the offline checks.

load ../helpers

setup() {
  common_setup
  script="$REPO_ROOT/scripts/queue/test-queue.sh"
}

@test "the isolated proof accepts no target" {
  fake curl
  run "$script" --host example.invalid
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: just test-queue"* ]]
  [ -z "$(calls)" ]
}

@test "the proof loads pinned dependencies and leaves out workstation settings" {
  cd "$BATS_TEST_TMPDIR"
  mkdir -p scripts/{lib,queue} bin
  cp "$script" scripts/queue/test-queue.sh
  cp "$REPO_ROOT/scripts/lib/common.sh" scripts/lib/
  printf '#!/bin/bash\n[[ "$*" == "--quiet nats-server" ]] && touch installed\n' > scripts/install-tools.sh
  printf '#!/bin/bash\n[[ -e installed ]] && touch client\n' > scripts/queue/install-client.sh
  chmod +x scripts/install-tools.sh scripts/queue/install-client.sh
  printf '#!/bin/bash\n[[ -e client && "$*" == "-B tests/queue/proof.py" && -z "$KUBECONFIG" && "$PYTHONPATH" == "$PWD/.tools/queue/nats.whl:"* ]]\n' > bin/python3
  chmod +x bin/python3
  export KUBECONFIG=unrelated
  run scripts/queue/test-queue.sh
  [ "$status" -eq 0 ]
}
