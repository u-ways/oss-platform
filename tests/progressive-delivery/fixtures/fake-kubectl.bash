# shellcheck shell=bash
# A fake kubectl for the release tests (sourced by fake's body; never run by bats directly). It
# answers like a cluster where the drill is registered, steered by:
#   FAKE_MISSING      component | project | prb | cell: that owner does not exist
#   FAKE_RELEASE      the ComponentRelease JSON file that `get componentreleases <name>` prints
#   FAKE_APPLY_FAIL   a substring: an apply of a file whose path contains it fails
#   FAKE_NO_RELEASE   any value: `get componentreleases` fails (no such release)
case "$*" in
  "config current-context") echo k3d-oss-platform; exit 0 ;;
  "get --raw /readyz"*) echo ok; exit 0 ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0; exit 0 ;;
esac
args=" $* "
case "$args" in
  *" get componentreleases.openchoreo.dev "*)
    [[ -z "${FAKE_NO_RELEASE:-}" ]] || exit 1
    cat "$FAKE_RELEASE"
    ;;
  *" get components.openchoreo.dev "*) [[ "${FAKE_MISSING:-}" != component ]] || exit 1; echo component.openchoreo.dev/x ;;
  *" get projects.openchoreo.dev "*) [[ "${FAKE_MISSING:-}" != project ]] || exit 1; echo project.openchoreo.dev/x ;;
  *" get projectreleasebindings.openchoreo.dev "*)
    if [[ "${FAKE_MISSING:-}" == prb ]]; then
      echo '{"items":[{"spec":{"owner":{"projectName":"rollout-drill"},"environment":"development"}}]}'
    else
      echo '{"items":[{"spec":{"owner":{"projectName":"rollout-drill"},"environment":"production"}}]}'
    fi
    ;;
  *" get namespaces "*) [[ "${FAKE_MISSING:-}" == cell ]] || echo namespace/dp-default-rollout-drill-production-1a2b3c4d ;;
  *" apply "*)
    if [[ -n "${FAKE_APPLY_FAIL:-}" && "$args" == *"$FAKE_APPLY_FAIL"* ]]; then
      echo "admission webhook denied the request" >&2
      exit 1
    fi
    echo applied
    ;;
esac
exit 0
