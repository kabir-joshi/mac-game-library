pids_in_wine() {
  local -a pids=(${@:#})
  (( $#pids )) || return 0
  lsof -a -p ${(j:,:)pids} -d txt -Fpn 2>/dev/null |
    awk -v w="n$WINEDIR/" '/^p/ {p = substr($0, 2)} /^n/ && index($0, w) == 1 {print p}' | sort -un
}

ours_matching() { pids_in_wine ${(f)"$(pgrep -f -- "$1")"}; }

ours_running() { [[ -n "$(ours_matching "$1")" ]]; }

kill_ours() {
  local sig=$1 pat=$2
  local -a pids=(${(f)"$(ours_matching "$pat")"})
  (( $#pids )) && kill -$sig $pids 2>/dev/null
  return 0
}

push_env() {
  local v old=()
  [[ -f $ENVFILE ]] && old=(${${(f)"$(<$ENVFILE)"}%%=*})
  for v in ${old:|ENV_VARS}; do launchctl unsetenv $v; done
  for v in $ENV_VARS; do
    if [[ -n "${(P)v}" ]]; then launchctl setenv $v "${(P)v}"; else launchctl unsetenv $v; fi
  done
}

clear_env() {
  local v old=()
  [[ -f $ENVFILE ]] && old=(${${(f)"$(<$ENVFILE)"}%%=*})
  for v in ${(u)BASE_VARS} $ENV_VARS $old; do launchctl unsetenv $v; done
}
