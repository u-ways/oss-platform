# shellcheck shell=bash
# Helpers of the team layer (OpenSpec change add-team-tenancy). Source it after common.sh.
#
#   TT_NS                      the layer's namespace, oss-platform-teams
#   TT_SOURCE, TT_STATUS       the ConfigMaps teams-source and teams-status
#   TT_HASH_ANNOTATION         oss-platform.dev/source-sha256 (on teams-source)
#   TT_APPROVAL_ANNOTATION     oss-platform.dev/approve-mass-removal (on teams-source)
#   TT_CONTROLLER_DIR          platform/team-tenancy/controller (the teams_controller package)
#   TT_TEAMS_DIR               the team files: TEAMS_DIR, else teams/
#   tt_python <args…>          python3 -B with the controller package importable
#   tt_render [--validate] [dir]
#                              read every <dir>/*.yaml with the pinned yq and print, with
#                              --validate, one "valid: <name>" line per team ("no teams" for none),
#                              else the snapshot's SHA-256 and then the canonical snapshot; refuse
#                              *.yml files, YAML in subfolders and (without --validate) an empty set
#   tt_published_hash          the hash annotation of the published teams-source ("" when none)

# shellcheck disable=SC2034 # used by the scripts that source this file
{
  TT_NS=oss-platform-teams
  TT_SOURCE=teams-source
  TT_STATUS=teams-status
  TT_KEY=teams.json
  TT_HASH_ANNOTATION=oss-platform.dev/source-sha256
  TT_APPROVAL_ANNOTATION=oss-platform.dev/approve-mass-removal
  TT_CONTROLLER_DIR="$ROOT/platform/team-tenancy/controller"
  TT_TEAMS_DIR="${TEAMS_DIR:-$ROOT/teams}"
}

tt_python() {
  PYTHONPATH="$TT_CONTROLLER_DIR${PYTHONPATH:+:$PYTHONPATH}" python3 -B "$@"
}

tt_render() {
  local mode=render-source dir file out lines="" problems=() files=()
  if [[ "${1:-}" == --validate ]]; then
    mode=validate
    shift
  fi
  dir="${1:-$TT_TEAMS_DIR}"
  [[ -d "$dir" ]] || die "team folder not found: $dir"
  require_cmd yq python3
  while IFS= read -r -d '' file; do
    case "$file" in
      "$dir"/*/*) problems+=("${file#"$dir"/}: team files live directly in teams/; YAML in a subfolder is not allowed") ;;
      *.yml) problems+=("${file#"$dir"/}: team files must end in .yaml") ;;
      *) files+=("$file") ;;
    esac
  done < <(find "$dir" \( -name '*.yaml' -o -name '*.yml' \) -type f -print0 | LC_ALL=C sort -z)
  for file in "${files[@]}"; do
    # yq's filename is the path it was given; the model wants the file name
    if ! out="$(yq -o=json -I=0 '{"file": (filename | sub(".*/", "")), "document": .}' "$file" 2>&1)"; then
      problems+=("${file##*/}: not readable YAML: ${out%%$'\n'*}")
    elif [[ "$out" == *$'\n'* ]]; then
      problems+=("${file##*/}: a team file must hold one YAML document")
    else
      lines+="$out"$'\n'
    fi
  done
  if ((${#problems[@]} > 0)); then
    printf 'error: %s\n' "${problems[@]}" >&2
    return 1
  fi
  printf '%s' "$lines" | tt_python -m teams_controller "$mode" --input -
}

tt_published_hash() {
  kubectl -n "$TT_NS" get configmap "$TT_SOURCE" \
    -o "go-template={{with .metadata.annotations}}{{index . \"$TT_HASH_ANNOTATION\"}}{{end}}" 2>/dev/null || true
}
