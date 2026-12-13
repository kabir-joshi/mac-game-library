#!/bin/zsh
HERE=${0:A:h}
USAGE="usage: steam.sh [open] | play [APPID|epic-APP] [--record] [--rescue=N] | steam | get APPID | epic | kill | check APPID | install FILE | others | env [APPID] | renderer | reset-env | debug"
if [[ $1 == (help|-h|--help) ]]; then print -r -- "$USAGE"; exit 0; fi
if ! CFG_OUT=$(/usr/bin/python3 -I "$HERE/gamecfg.py" shell 2>&1); then
  print -r -- "steam.sh: $CFG_OUT" >&2; exit 2
fi
eval "$CFG_OUT"; unset CFG_OUT
W=$CFG_WRAPPER
WEXE=$CFG_WRAPPER_EXE
STEAMDIR=$CFG_STEAM_DIR
STEAM_EXE=$CFG_STEAM_EXE_WIN
LOG="$CFG_LOGS/launcher.log"
PROFILECTL="$HERE/profilectl.py"
SNAPCTL="$HERE/snapctl.py"
ENVFILE="$CFG_LOGS/.steam-env"
if [[ -z $W || -z $WEXE || ! -d $W ]]; then
  print -r -- "steam.sh: no Wine wrapper: ${(j:; :)CFG_PROBLEMS} (config: $CFG_CONFIG)" >&2; exit 2
fi
INFO="$W/Contents/Info.plist"
WANT_MODE=d3dmetal; WANT_LAYER=d3dmetal
BASE_VARS=(D3DM_SUPPORT_DXR D3DM_MAX_FPS D3DM_MTL4 D3DM_ENABLE_METALFX MTL_HUD_ENABLED)
ENV_VARS=($BASE_VARS)

ts() { date '+%F %T'; }
profilectl() { /usr/bin/python3 -I "$PROFILECTL" "$@"; }
snapctl() { /usr/bin/python3 -I "$SNAPCTL" "$@"; }

load_env() {
  local out line k v
  if ! out=$(profilectl env "$1" 2>&1); then
    print "$(ts) profilectl env $1 failed ($out); using built-in defaults"
    out=$'D3DM_SUPPORT_DXR=0\nD3DM_MAX_FPS=120\nD3DM_MTL4=\nD3DM_ENABLE_METALFX='
  fi
  [[ -z $STEAMSH_ENV_OVERRIDE ]] && unset $BASE_VARS
  ENV_VARS=($BASE_VARS)
  for line in ${(f)out}; do
    if [[ $line == '# '* ]]; then print "$(ts) smart: ${line#\# }"; continue; fi
    k=${line%%=*}; v=${line#*=}
    [[ $k =~ '^(D3DM_|MTL_|WINE|MVK_|DXVK_|ROSETTA_)[A-Z0-9_]*$' ]] || { print "$(ts) ignoring env $k"; continue; }
    ENV_VARS+=($k)
    [[ -n $STEAMSH_ENV_OVERRIDE && -v $k ]] && continue
    typeset -g "$k=$v"
  done
  ENV_VARS=(${(u)ENV_VARS})
}
load_layer() {
  local out
  if ! out=$(profilectl layer "$1" 2>&1) || [[ ! $out =~ '^(d3dmetal|dxvk|dxmt) [a-z0-9]+$' ]]; then
    print "$(ts) profilectl layer $1 failed ($out); using D3DMetal"
    out="d3dmetal d3dmetal"
  fi
  WANT_MODE=${out%% *}; WANT_LAYER=${out#* }
}
plist_on() { local v=$(plutil -extract $1 raw -o - "$INFO" 2>/dev/null); [[ $v == 1 || $v == true ]]; }
wrapper_mode() { if plist_on D3DMETAL; then print d3dmetal; elif plist_on DXVK; then print dxvk; else print dxmt; fi; }
set_wrapper_mode() {
  local want=$1 cur=$(wrapper_mode) tmp="$INFO.tmp.$$" bdir="$CFG_BACKUP/wrapper" d=0 x=0 old
  [[ $cur == $want ]] && return 0
  case $want in d3dmetal) d=1 ;; dxvk) x=1 ;; dxmt) ;; *) print "$(ts) renderer: unknown mode $want"; return 1 ;; esac
  if wrapper_running; then print "$(ts) renderer: can't switch $cur -> $want while the wrapper runs"; return 1; fi
  local bak="$bdir/Info.plist.$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$bdir" && { [[ -e $bak ]] || cp -p "$INFO" "$bak"; } || { print "$(ts) renderer: backup failed, not switching"; return 1; }
  if cp -p "$INFO" "$tmp" && plutil -replace D3DMETAL -integer $d "$tmp" && plutil -replace DXVK -integer $x "$tmp" \
     && plutil -lint -s "$tmp" && mv -f "$tmp" "$INFO"; then
    print "$(ts) renderer: wrapper switched $cur -> $(wrapper_mode)"
  else
    rm -f "$tmp"; print "$(ts) renderer: switching $cur -> $want FAILED, wrapper unchanged"; return 1
  fi
  old=("$bdir"/Info.plist.<->-<->(Nom[11,-1]))
  (( $#old )) && rm -f -- $old
  return 0
}
env_lines() { local v; for v in $ENV_VARS; do print -r -- "$v=${(P)v}"; done; }
envfile_text() { [[ -f $ENVFILE ]] && print -r -- "$(<$ENVFILE)"; }

push_env() {
  local v old=()
  [[ -f $ENVFILE ]] && old=(${${(f)"$(<$ENVFILE)"}%%=*})
  for v in ${old:|ENV_VARS}; do launchctl unsetenv $v; done
  for v in $ENV_VARS; do
    if [[ -n "${(P)v}" ]]; then launchctl setenv $v "${(P)v}"; else launchctl unsetenv $v; fi
  done
}

steam_running() { pgrep -f 'Steam\\steam.exe' >/dev/null; }
wrapper_running() { pgrep -f "$WEXE" >/dev/null; }
STAMP="$CFG_LOGS/.steam-via-wrapper.pid"
steam_pid() { pgrep -f 'Steam\\steam.exe' | head -1; }
steam_is_ours() { [[ -f "$STAMP" && -n "$(steam_pid)" && "$(steam_pid)" == "$(<"$STAMP")" ]] && wrapper_running && pgrep -f steamwebhelper >/dev/null; }
any_game_running() {
  local procs=$(ps -axww -o command=)
  [[ "$procs" == *'steamapps\common\'* || "$procs" == *'steamapps/common/'* ]]
}

PREFIX=$CFG_PREFIX
INSTALLING="$CFG_LOGS/.installing"
WINEDIR="$W/Contents/SharedSupport/wine"
OTHERS_BG='(conhost|EpicWebHelper|EpicOnlineServices*|EOSOverlayRenderer*|CrashReportClient|UnrealCEFSubProcess)'
other_programs() {
  setopt local_options extended_glob
  local pid cmd name
  local -A cand
  ps -axww -o pid=,command= | while read -r pid cmd; do
    [[ $cmd == [A-Za-z]:[\\/]* ]] || continue
    [[ $cmd == ?:[\\/](#i)windows[\\/]* || $cmd == *[\\/](#i)steam[\\/]* || $cmd == *(#i)steamapps[\\/]common[\\/]* ]] && continue
    name=${${cmd%%(#i).exe*}##*[\\/]}
    [[ $name == ${~OTHERS_BG} ]] && continue
    [[ $name == EpicGamesLauncher ]] && name="Epic Games Launcher"
    cand[$pid]=$name
  done
  if (( $#cand )); then
    for pid in ${(f)"$(lsof -a -p ${(j:,:)${(k)cand}} -d txt -Fpn 2>/dev/null |
        awk -v w="n$WINEDIR/" '/^p/ {p = substr($0, 2)} /^n/ && index($0, w) == 1 {print p}' | sort -u)"}; do
      [[ -n ${cand[$pid]} ]] && print -r -- "${cand[$pid]}"
    done | sort -u
  fi
  [[ -f $INSTALLING ]] && kill -0 "$(<$INSTALLING)" 2>/dev/null && print "an installer"
}
our_windows_pids() {
  local pid cmd
  local -a cand
  ps -axww -o pid=,command= | while read -r pid cmd; do [[ $cmd == [A-Za-z]:[\\/]* ]] && cand+=($pid); done
  (( $#cand )) || return 0
  lsof -a -p ${(j:,:)cand} -d txt -Fpn 2>/dev/null |
    awk -v w="n$WINEDIR/" '/^p/ {p = substr($0, 2)} /^n/ && index($0, w) == 1 {print p}' | sort -u
}
others_text() { local n=$#; print -r -- "${(j:, :)@} $( (( n > 1 )) && print are || print is) open in this Wine"; }
EPIC_DIR='C:\Program Files\Epic Games\Launcher\Portal\Binaries\Win64'
EPIC_EXE="$CFG_DRIVE_C/Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe"
epic_running() { pgrep -f 'Binaries.Win64.EpicGamesLauncher\.exe' >/dev/null; }

EPICCTL="$HERE/epicctl.py"
EPIC_ID_RE='^epic-[A-Za-z0-9_.-]{1,80}$'
epicctl() { /usr/bin/python3 -I "$EPICCTL" "$@"; }
RESCUE=0
RESCUECTL="$HERE/rescuectl.py"
rescuectl() { /usr/bin/python3 -I "$RESCUECTL" "$@"; }
rescue_check() {
  local id=$1 frag=$2 rc
  rescuectl watch $id "$frag" >>"$LOG" 2>&1; rc=$?
  (( rc == 10 )) || return 0
  rescuectl step $id --try $(( RESCUE + 1 )) >>"$LOG" 2>&1; rc=$?
  if (( rc != 0 )); then
    print "$(ts) rescue: gave up. The game looks hung and there is nothing more to change automatically. Close it, then open the launcher log or send a report."
    return 0
  fi
  print "$(ts) rescue: restarting $id (try $(( RESCUE + 1 )))"
  rescuectl kill "$frag" >>"$LOG" 2>&1
  sleep 3
  exec "$HERE/steam.sh" play $id --rescue=$(( RESCUE + 1 ))
}
record_run() {
  local out
  launchctl unsetenv MTL_HUD_ENABLED
  out=$(/usr/bin/python3 -I "$HERE/libraryctl.py" run "$@" 2>&1) || { print "$(ts) run record failed: ${out[1,200]}"; return; }
  [[ $out == *'"quick": true'* ]] && print "$(ts) game closed quickly ($2 s after it started); the lines above show what happened"
}
typeset -A MODE_NAME=(d3dmetal D3DMetal dxvk DXVK dxmt DXMT)
path_running() {
  local l
  for l in ${(f)"$(ps -axww -o command=)"}; do
    l=${(L)l//\//\\}
    [[ $l == [a-z]:\\* && $l == *"$1"* ]] && return 0
  done
  return 1
}
export_env() { local v; for v in $ENV_VARS; do if [[ -n ${(P)v} ]]; then export $v; else unset $v; fi; done; }

wrapper_wine() {
  WINEPREFIX="$PREFIX" WINEDEBUG=-all WINEMSYNC=1 WINEESYNC=1 \
  DYLD_FALLBACK_LIBRARY_PATH="$W/Contents/Frameworks" \
    "$W/Contents/SharedSupport/wine/bin/wine" "$@"
}

stop_all() {
  "$WEXE" WSS-wineserverkill >/dev/null 2>&1
  pkill -f "$WEXE"
}

ensure_steam() {
  local restart= mode
  if steam_is_ours; then
    mode=$(wrapper_mode)
    [[ "$(envfile_text)" == "$(env_lines)" && $mode == $WANT_MODE ]] && return 0
    if any_game_running; then
      print "$(ts) Steam env or renderer ($mode, wanted $WANT_MODE) differs from this profile, but a game is running: keeping Steam (not applied)"
      return 0
    fi
    restart=1
  fi
  local others=(${(f)"$(other_programs)"})
  if (( $#others )); then
    print "$(ts) NOT starting Steam: $(others_text $others). Starting Steam restarts Wine, which would close it. Quit it first, then try again."
    return 1
  fi
  if [[ -n $restart ]]; then
    if [[ $mode != $WANT_MODE ]]; then
      print "$(ts) Steam runs on $mode, this game needs $WANT_MODE: restarting Steam"
    else
      print "$(ts) Steam env differs from this profile: restarting Steam"
      print "$(ts)   was: ${$(envfile_text)//$'\n'/ }"
      print "$(ts)   now: ${$(env_lines)//$'\n'/ }"
    fi
    wrapper_wine "$STEAM_EXE" -shutdown
    for i in {1..20}; do steam_running || break; sleep 2; done
  fi
  stop_all
  for i in {1..15}; do wrapper_running || steam_running || break; sleep 1; done
  set_wrapper_mode $WANT_MODE
  print "$(ts) engine: $(snapctl engine-check 2>&1)"
  push_env
  local CONN="$STEAMDIR/logs/connection_log.txt" start=$(date +%s)
  open "$W"
  for i in {1..90}; do
    sleep 2
    if steam_running && [[ -f "$CONN" ]] && (( $(stat -f %m "$CONN") >= start )) && \
       tail -5 "$CONN" | grep -q 'Logged On'; then
      break
    fi
  done
  sleep 5
  steam_pid > "$STAMP"
  env_lines > "$ENVFILE"
  print "$(ts) Steam up via wrapper on $(wrapper_mode), pid $(<"$STAMP"), env: ${$(env_lines)//$'\n'/ }"
}

apply_reg() {
  local reg="$CFG_LOGS/.profile-$1.reg" hash
  hash=$(profilectl reg "$1" "$reg" 2>&1)
  case $? in
    0) wrapper_wine regedit /S "Z:${reg//\//\\}" && print "$(ts) profile registry imported ($hash)" \
         || print "$(ts) regedit import FAILED for $reg" ;;
    3) print "$(ts) profile has no registry settings" ;;
    *) print "$(ts) profilectl reg $1 failed: $hash" ;;
  esac
}

game_check() {
  local out rc
  print "$(ts) game files: $(profilectl autoprofile $1 2>&1)"
  out=$(profilectl precheck $1 2>&1); rc=$?
  if (( rc == 4 )); then print "$(ts) NOT launching: $out"; return 1; fi
  (( rc != 0 )) && print "$(ts) precheck failed (exit $rc), launching anyway: $out" && return 0
  [[ -n $out ]] && print "$(ts) check: ${out//$'\n'/ | }"
  return 0
}

first_run_redists() { local r; r=$(/usr/bin/python3 -I "$HERE/runtimectl.py" first-run $1 2>&1) && [[ -n $r ]] && print "$(ts) runtimes: ${r[1,300]}"; }
save_backup() { print "$(ts) saves: $(/usr/bin/python3 -I "$HERE/savectl.py" backup $1 2>&1 | tail -c 300)"; }
winpath() { local p=${1:A}; print -r -- "Z:${p//\//\\}"; }
program_dirs() {
  local d c=$CFG_DRIVE_C
  for d in "$c/Program Files" "$c/Program Files (x86)" "$CFG_USER_DIR/AppData/Local/Programs" "$c/ProgramData"; do
    [[ -d $d ]] && print -l -- "$d"/*(N/)
  done | sed "s|^$c/||" | sort
}
run_bat() { nohup "$WEXE" "$1" >>"$LOG" 2>&1 & }

installdir_of() {
  sed -nE 's/^[[:space:]]*"installdir"[[:space:]]*"(.*)"[[:space:]]*$/\1/p' \
    "$STEAMDIR/steamapps/appmanifest_$1.acf" 2>/dev/null | head -1
}
game_running() {
  local procs=$(ps -axww -o command=)
  [[ "$procs" == *"steamapps\\common\\$1\\"* || "$procs" == *"steamapps/common/$1/"* ]]
}

start_overlay() {
  local helper="$CFG_LIBRARY_FOLDER/$CFG_LIBRARY_NAME.app/Contents/Helpers/Performance Overlay.app/Contents/MacOS/PerfOverlay"
  [[ $HERE == *.app/Contents/Resources/scripts ]] && helper="${HERE:h:h}/Helpers/Performance Overlay.app/Contents/MacOS/PerfOverlay"
  if [[ ! -x $helper ]]; then print "$(ts) overlay: helper not built ($helper)"; return; fi
  pkill -f "$helper" 2>/dev/null
  nohup "$helper" "$1" >/dev/null 2>&1 &
  print "$(ts) overlay: helper started (pid $!; it shows while the Performance overlay setting is on)"
}

play_epic() {
  local app=${APPID#epic-} info gfrag out rc regline start secs mode exe
  local -a others
  EBAT="$CFG_LOGS/.play-$APPID.bat"; EGBAT="$CFG_LOGS/.play-$APPID.game.bat"
  print "$(ts) [pid $$, parent: $(ps -o command= -p $PPID | cut -c1-80)]"
  print "$(ts) play $APPID requested (wrapper=$(wrapper_running && echo up || echo down) steam=$(steam_running && echo up || echo down))"
  if ! info=$(epicctl info "$app" 2>&1); then
    print "$(ts) NOT launching: ${info##*$'\n'}"; return
  fi
  gfrag=$(plutil -extract match raw -o - - <<<"$info")
  [[ $gfrag == ?:\\*\\ ]] || { print "$(ts) NOT launching: couldn't read where $APPID is installed"; return; }
  game_check $APPID || return
  if path_running "$gfrag"; then
    print "$(ts) $APPID is already running; nothing to do"; return
  fi
  save_backup $APPID
  profilectl config $APPID | sed "s/^/$(ts) config: /"
  load_env $APPID
  load_layer $APPID
  print "$(ts) graphics layer: $WANT_LAYER (wrapper mode $WANT_MODE)"
  if wrapper_running; then
    mode=$(wrapper_mode)
    if [[ $mode != $WANT_MODE ]]; then
      print "$(ts) NOT launching: Wine is already running on ${MODE_NAME[$mode]} (for Steam or another program), and this game is set to ${MODE_NAME[$WANT_MODE]}. Quit Steam and other Windows programs, then try again."
      return
    fi
    print "$(ts) Wine already running on ${MODE_NAME[$mode]}; starting the game alongside"
  else
    set_wrapper_mode $WANT_MODE || { print "$(ts) NOT launching: couldn't switch the wrapper to ${MODE_NAME[$WANT_MODE]}"; return; }
    print "$(ts) engine: $(snapctl engine-check 2>&1)"
  fi
  rm -f "$EBAT" "$EGBAT"
  first_run_redists $APPID
  local -a over=()
  if exe=$(profilectl launch-exe $APPID 2>/dev/null); then
    over=(--override-exe "$exe"); print "$(ts) skipping the Unreal starter: launching $exe"
  fi
  if ! out=$(epicctl launch-bat "$app" "$EGBAT" $over 2>&1); then
    print "$(ts) NOT launching: ${out##*$'\n'}"; return
  fi
  out=$(profilectl reg $APPID "$CFG_LOGS/.profile-$APPID.reg" 2>&1); rc=$?
  case $rc in
    0) regline="start \"\" /wait regedit /S \"$(winpath "$CFG_LOGS/.profile-$APPID.reg")\""
       print "$(ts) profile registry: imported by the launch .bat ($out)" ;;
    3) print "$(ts) profile has no registry settings" ;;
    *) print "$(ts) profilectl reg $APPID failed: $out" ;;
  esac
  ( umask 077; printf '@echo off\r\n%s\r\ncall "%s"\r\n' "$regline" "$(winpath "$EGBAT")" > "$EBAT" )
  push_env
  export_env
  print "$(ts) launching $APPID through the wrapper"
  run_bat "$EBAT"
  rmdir "$LOCK" 2>/dev/null
  for i in {1..90}; do path_running "$gfrag" && break; sleep 2; done
  sleep 3; rm -f "$EBAT" "$EGBAT"
  if ! path_running "$gfrag"; then
    print "$(ts) game did not start within 3 min"; record_run $APPID 0 --no-start; return
  fi
  start=$(date +%s)
  print "$(ts) game running; will close Wine when it exits (unless Steam or another program is open)"
  start_overlay $APPID
  rescue_check $APPID "$gfrag"
  if [[ -n $RECORD ]]; then
    nohup /usr/bin/python3 -I "$HERE/perfrec.py" record $APPID "$gfrag" \
      >>"$CFG_LOGS/perfrec.log" 2>&1 &
    print "$(ts) performance recording started (perfrec pid $!)"
  fi
  local last=$start now
  secs=0
  while true; do
    while path_running "$gfrag"; do
      sleep 3
      now=$(date +%s); (( now - last < 60 )) && (( secs += now - last )); last=$now
    done
    sleep 5
    path_running "$gfrag" || break
    now=$(date +%s); last=$now
  done
  print "$(ts) game exited after $(( secs / 60 )) min; play time: $(epicctl played "$app" $secs 2>&1)"
  record_run $APPID $secs
  if steam_running; then
    print "$(ts) Steam is open; Wine left running"
    return
  fi
  others=(${(f)"$(other_programs)"})
  if (( $#others )); then
    print "$(ts) Wine left running because $(others_text $others)"
  else
    stop_all
    print "$(ts) all closed"
  fi
}

take_lock() {
  mkdir -p "${LOG:h}"
  LOCK="$CFG_LOGS/.play.lock"
  if ! mkdir "$LOCK" 2>/dev/null; then
    if (( $(date +%s) - $(stat -f %m "$LOCK") < 240 )); then
      print "$(ts) $1 already in progress, ignoring (parent: $(ps -o command= -p $PPID | cut -c1-80))" >>"$LOG"; exit 0
    fi
    rmdir "$LOCK"; mkdir "$LOCK"
  fi
}

case "$1" in
  kill)
    {
      rec=$(plutil -extract pid raw -o - "$CFG_PERF/.recording.json" 2>/dev/null)
      if [[ $rec == <-> ]] && kill -0 $rec 2>/dev/null; then
        kill -TERM $rec && print "$(ts) kill: performance recording (pid $rec) stopped; it saves what it has"
      fi
      pkill -f 'Performance Overlay.app/Contents/MacOS/PerfOverlay' 2>/dev/null
      waiting=(${(f)"$(pgrep -f 'steam\.sh (play|epic|steam|get)( |$)')"})
      waiting=(${waiting:#$$})
      if (( $#waiting )); then
        kill -TERM $waiting 2>/dev/null
        print "$(ts) kill: stopped ${#waiting} waiting launch script(s)"
      fi
      rmdir "$CFG_LOGS/.play.lock" 2>/dev/null && print "$(ts) kill: cleared the launch lock"
      stop_all
      left=()
      for i in {1..10}; do
        left=(${(f)"$(our_windows_pids)"})
        wrapper_running || steam_running || (( $#left )) || break
        sleep 1
      done
      if wrapper_running || steam_running || (( $#left )); then
        (( $#left )) && kill -9 $left 2>/dev/null
        pkill -9 -f "$WEXE"; pkill -9 -f 'Steam\\steam.exe'
        print "$(ts) kill: forced the remaining wrapper processes (${#left} Windows programs)"
      fi
      print "$(ts) kill requested: all wrapper processes stopped"
    } >>"$LOG" 2>&1 ;;
  debug)     exec "$WEXE" debug ;;
  env)       load_env ${2:-default}; env_lines; exit 0 ;;
  check)
    [[ $2 == <-> || $2 =~ $EPIC_ID_RE ]] || { print "usage: steam.sh check APPID|epic-APP" >&2; exit 2; }
    game_check $2 && exit 0 || exit 4 ;;
  install)
    FILE=${2:A}
    [[ -f $FILE && ${FILE:e:l} == (exe|msi) ]] || { print "usage: steam.sh install INSTALLER.exe|.msi (got: $2)" >&2; exit 2; }
    if any_game_running; then print "a game is running; install after it has closed" >&2; exit 3; fi
    take_lock install; trap 'rmdir "$LOCK" 2>/dev/null; rm -f "$INSTALLING"' EXIT
    STAMPF="$CFG_LOGS/.install-$(date +%Y%m%d-%H%M%S)"
    {
      print "$(ts) install ${FILE:t} requested (sha256 $(shasum -a 256 "$FILE" | cut -c1-16)…)"
      print "$(ts) snapshot: $(snapctl take --reason "Before installing ${FILE:t}" 2>&1 | tr -d '\n' | cut -c1-200)"
      program_dirs > "$STAMPF.before"
      if [[ ${FILE:e:l} == msi ]]; then cmdline="msiexec /i \"$(winpath "$FILE")\" /l*v \"$(winpath "$STAMPF.msi.log")\""; else cmdline="\"$(winpath "$FILE")\""; fi
      printf '@echo off\r\nstart "" /wait %s\r\n>"%s" echo %%ERRORLEVEL%%\r\n' "$cmdline" "$(winpath "$STAMPF.done")" > "$STAMPF.bat"
      print -r -- "$(ts) running through the wrapper: $cmdline"
      print $$ > "$INSTALLING"
      run_bat "$STAMPF.bat"
    } >>"$LOG" 2>&1
    rmdir "$LOCK" 2>/dev/null
    print "Installer started: ${FILE:t}. Finish it in its window; waiting for it to close…"
    for i in {1..2400}; do [[ -s "$STAMPF.done" ]] && break; sleep 3; done
    if [[ ! -s "$STAMPF.done" ]]; then print "$(ts) install ${FILE:t}: still running after 2 h" | tee -a "$LOG"; exit 1; fi
    rc=$(tr -dc '0-9-' < "$STAMPF.done")
    new=$(comm -13 "$STAMPF.before" <(program_dirs))
    print "$(ts) install ${FILE:t} finished (exit ${rc:-?}); new program folders: ${${new:-none}//$'\n'/, }" | tee -a "$LOG"
    exit 0 ;;
  others)    other_programs; exit 0 ;;
  epic)
    [[ -f $EPIC_EXE ]] || { print "The Epic Games Launcher isn't installed in this Wine" >&2; exit 2; }
    take_lock epic; trap 'rmdir "$LOCK" 2>/dev/null' EXIT
    {
      print "$(ts) open-epic requested (wrapper=$(wrapper_running && echo up || echo down) steam=$(steam_running && echo up || echo down) epic=$(epic_running && echo up || echo down))"
      if ! wrapper_running; then
        load_layer default
        set_wrapper_mode $WANT_MODE
        print "$(ts) engine: $(snapctl engine-check 2>&1)"
      fi
      bat="$CFG_LOGS/.epic.bat"
      printf '@echo off\r\ncd /d "%s"\r\nstart "" EpicGamesLauncher.exe\r\n' "$EPIC_DIR" > "$bat"
      print "$(ts) starting the Epic Games Launcher through the wrapper"
      run_bat "$bat"
    } >>"$LOG" 2>&1 ;;
  renderer)
    if [[ -z $2 ]]; then wrapper_mode; exit 0; fi
    set_wrapper_mode $2 | tee -a "$LOG"; exit ${pipestatus[1]} ;;
  reset-env)
    old=(); [[ -f $ENVFILE ]] && old=(${${(f)"$(<$ENVFILE)"}%%=*})
    for v in ${(u)BASE_VARS} $old; do launchctl unsetenv $v; done
    rm -f "$ENVFILE"; echo "profile env vars cleared"; exit 0 ;;
  get)
    [[ $2 == <-> ]] || { print "usage: steam.sh get APPID" >&2; exit 2; }
    take_lock steam; trap 'rmdir "$LOCK" 2>/dev/null' EXIT
    {
      print "$(ts) install $2 requested from the library (ours=$(steam_is_ours && echo yes || echo no))"
      if ! steam_is_ours; then
        load_env default
        load_layer default
        ensure_steam || exit 0
      fi
      wrapper_wine "$STEAM_EXE" steam://install/$2
      print "$(ts) asked Steam to install $2; Steam shows the install dialog"
    } >>"$LOG" 2>&1 ;;
  steam)
    take_lock steam; trap 'rmdir "$LOCK" 2>/dev/null' EXIT
    {
      print "$(ts) open-steam requested (ours=$(steam_is_ours && echo yes || echo no))"
      if steam_is_ours; then
        wrapper_wine "$STEAM_EXE" steam://open/games
      else
        load_env default
        load_layer default
        ensure_steam || exit 0
      fi
    } >>"$LOG" 2>&1 ;;
  play)
    APPID=$CFG_DEFAULT_GAME; RECORD=
    for a in ${@:2}; do
      if [[ $a == --record ]]; then RECORD=1
      elif [[ $a == --rescue=<-> ]]; then RESCUE=${a#--rescue=}
      elif [[ $a == <-> || $a =~ $EPIC_ID_RE ]]; then APPID=$a
      else print "usage: steam.sh play [APPID|epic-APP] [--record]" >&2; exit 2; fi
    done
    if [[ -z $APPID ]]; then
      print "steam.sh play: no game given, and no defaultGame in $CFG_CONFIG" >&2; exit 2
    fi
    if [[ $APPID == epic-* ]]; then
      take_lock play; trap 'rmdir "$LOCK" 2>/dev/null; rm -f "$EBAT" "$EGBAT"' EXIT
      play_epic >>"$LOG" 2>&1
      exit 0
    fi
    DIR=$(installdir_of $APPID)
    take_lock play; trap 'rmdir "$LOCK" 2>/dev/null' EXIT
    {
      print "$(ts) [pid $$, parent: $(ps -o command= -p $PPID | cut -c1-80)]"
      print "$(ts) play $APPID ($DIR) requested (steam=$(steam_running && echo up || echo down) wrapper=$(wrapper_running && echo up || echo down) ours=$(steam_is_ours && echo yes || echo no))"
      game_check $APPID || exit 0
      if [[ -n "$DIR" ]] && game_running "$DIR"; then
        print "$(ts) game already running; not touching its config files"
      else
        save_backup $APPID
        profilectl config $APPID | sed "s/^/$(ts) config: /"
      fi
      load_env $APPID
      load_layer $APPID
      print "$(ts) graphics layer: $WANT_LAYER (wrapper mode $WANT_MODE)"
      ensure_steam || exit 0
      apply_reg $APPID
      first_run_redists $APPID
      if exe=$(profilectl launch-exe $APPID 2>/dev/null) && [[ -n "$DIR" && -f "$STEAMDIR/steamapps/common/$DIR/$exe" ]]; then
        exe="$STEAMDIR/steamapps/common/$DIR/$exe"
        local wexe="C:${${exe#$PREFIX/drive_c}//\//\\}"
        print "$(ts) skipping the Unreal starter: starting $wexe with Steam running"
        ( cd "${exe:h}" && export SteamAppId=$APPID SteamGameId=$APPID && wrapper_wine "$wexe" >>"$LOG" 2>&1 & )
      else
        print "$(ts) sending -applaunch $APPID"
        wrapper_wine "$STEAM_EXE" -applaunch $APPID
      fi
      rmdir "$LOCK" 2>/dev/null

      if [[ -z "$DIR" ]]; then
        print "$(ts) no installdir for $APPID; not watching for exit"; exit 0
      fi
      for i in {1..90}; do game_running "$DIR" && break; sleep 2; done
      if game_running "$DIR"; then
        print "$(ts) game running; will close Steam/Wine when it exits"
        start_overlay $APPID
        rescue_check $APPID "steamapps\\common\\$DIR\\"
        if [[ -n $RECORD ]]; then
          nohup /usr/bin/python3 -I "$HERE/perfrec.py" record $APPID "$DIR" \
            >>"$CFG_LOGS/perfrec.log" 2>&1 &
          print "$(ts) performance recording started (perfrec pid $!)"
        fi
        started=$(date +%s)
        while game_running "$DIR"; do sleep 3; done
        ran=$(( $(date +%s) - started ))
        sleep 5
        if game_running "$DIR"; then
          print "$(ts) game restarted; leaving Steam running"
        else
          record_run $APPID $ran
          if steam_running; then
            print "$(ts) game exited; shutting down Steam"
            wrapper_wine "$STEAM_EXE" -shutdown
            for i in {1..20}; do steam_running || break; sleep 2; done
          else
            print "$(ts) game exited; Steam already closed"
          fi
          others=(${(f)"$(other_programs)"})
          if (( $#others )); then
            print "$(ts) Steam closed; Wine left running because $(others_text $others)"
          else
            stop_all
            print "$(ts) all closed (steam=$(steam_running && echo up || echo down))"
          fi
        fi
      else
        print "$(ts) game did not start within 3 min; leaving Steam open"
        record_run $APPID 0 --no-start
      fi
    } >>"$LOG" 2>&1
    ;;
  ''|open)
    if ! wrapper_running; then
      { load_layer default; set_wrapper_mode $WANT_MODE; print "$(ts) open (plain): engine: $(snapctl engine-check 2>&1)"; } >>"$LOG" 2>&1
    fi
    load_env default
    push_env
    exec open "$W" ;;
  *)
    print -r -- "steam.sh: unknown command \"$1\"" >&2
    print -r -- "$USAGE" >&2
    exit 2 ;;
esac
