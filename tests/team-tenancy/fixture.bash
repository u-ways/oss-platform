# shellcheck shell=bash
# Shared set-up of the team-tenancy bats tests (load ../helpers first).
#
#   tt_setup               common_setup, the pinned yq on PATH, a kubeconfig file where kube.sh
#                          expects it, and a scratch team folder $TEAMS (exported as TEAMS_DIR)
#   tt_team <name> [yaml…] write $TEAMS/<name>.yaml: the given lines, or a minimal valid team
#   tt_fake_kubectl <body> a fake kubectl: a healthy oss-platform cluster for require_cluster,
#                          then the given bash body for every other call

tt_setup() {
  common_setup
  export PATH="$BATS_TEST_TMPDIR/bin:$REPO_ROOT/.tools/bin:$PATH"
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export TEAMS="$BATS_TEST_TMPDIR/teams"
  export TEAMS_DIR="$TEAMS"
  mkdir -p "$TEAMS"
  export KUBE_POLL_INTERVAL=0
}

tt_team() {
  local name=$1
  shift
  if (($# > 0)); then
    printf '%s\n' "$@" >"$TEAMS/$name.yaml"
  else
    printf 'name: %s\ndisplayName: %s\ncodeowners: [u-ways]\n' "$name" "${name^}" >"$TEAMS/$name.yaml"
  fi
}

tt_fake_kubectl() {
  fake kubectl "
case \"\$*\" in
  'config current-context') echo k3d-oss-platform; exit 0 ;;
  'get --raw /readyz'*) echo ok; exit 0 ;;
  'get nodes -o name'*) echo node/k3d-oss-platform-server-0; exit 0 ;;
esac
$1"
}
