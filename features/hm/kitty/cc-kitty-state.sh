# Claude Code hook: map the hook event to a session state and hand it to
# cc_title.py inside the kitty that runs this session. Reads the hook JSON on
# stdin. Always exits 0: a title must never block or fail a Claude turn.
#
# Environment from the Nix wrapper: CC_TITLE_PY (the kitten file), JQ.
# Environment from kitty, inherited through claude: KITTY_WINDOW_ID,
# KITTY_LISTEN_ON. Outside kitty there is nothing to do.
[ -n "${KITTY_WINDOW_ID:-}" ] && [ -n "${KITTY_LISTEN_ON:-}" ] || exit 0
command -v kitten >/dev/null 2>&1 || exit 0

# "-" stands in for empty fields: read with a tab IFS merges empty fields.
IFS=$'\t' read -r ev transcript tool ntype intr agent atype < <(
  "$JQ" -r '[.hook_event_name // "-", .transcript_path // "-", .tool_name // "-",
             .notification_type // "-", (.is_interrupt // false | tostring),
             (.agent_id // "" | if . == "" then "-" else . end),
             (.agent_type // "" | if . == "" then "-" else . end)] | @tsv' \
    2>/dev/null
) || exit 0
[ "$transcript" = "-" ] && transcript=

# The claude process that runs this hook: the nearest ancestor whose argv[0]
# is claude. KITTY_WINDOW_ID alone is not proof: anything started from a
# kitty window inherits it (Claude Desktop, the background-session daemon),
# and their sessions must not retitle that window. cc_title.py acts only if
# this pid is in the target window's foreground processes.
pid=$PPID
claude_pid=
for _ in 1 2 3 4 5 6 7 8; do
  [ "$pid" -gt 1 ] 2>/dev/null || break
  IFS= read -r -d '' argv0 <"/proc/$pid/cmdline" 2>/dev/null
  case ${argv0##*/} in
  claude | .claude-wrapped)
    claude_pid=$pid
    break
    ;;
  esac
  # stat is "pid (comm) state ppid ..."; comm may hold spaces, so cut at ")".
  stat=$(<"/proc/$pid/stat") 2>/dev/null || break
  read -r _ pid _ <<<"${stat##*) }"
done
[ -n "$claude_pid" ] || exit 0

kitty_call() {
  kitten @ --to "$KITTY_LISTEN_ON" kitten --match "id:$KITTY_WINDOW_ID" \
    "$CC_TITLE_PY" "$@" >/dev/null 2>&1
}

# Subagents: cc_title.py keeps the set of running agent ids and shows its
# size next to the state glyph. A set, not a counter: SubagentStop fires
# twice per agent (when it finishes and again after its hand-back), and also
# for internal helper agents that had no SubagentStart (empty agent_type).
case $ev in
SubagentStart)
  [ "$agent" != - ] && [ "$atype" != - ] && kitty_call agent+ "$claude_pid" "$agent"
  exit 0
  ;;
SubagentStop)
  [ "$agent" != - ] && kitty_call agent- "$claude_pid" "$agent"
  exit 0
  ;;
esac

# Per-window cache of the last state sent. Key on the kitty socket too, since
# window ids restart at 1 in each kitty instance. Side files:
#   <key>.pre    agent id ("-" = main session) of the latest PreToolUse
#   <key>.owner  agent id that the current "question" waits on
#   <key>.prev   state from before the current "question"
dir=${XDG_RUNTIME_DIR:-/tmp}/cc-kitty
key=$dir/$(printf '%s-%s' "$KITTY_LISTEN_ON" "$KITTY_WINDOW_ID" | tr -c 'A-Za-z0-9_-' '_')
cached=$(cat "$key" 2>/dev/null)
mkdir -p "$dir" || exit 0
# A permission Notification does not say whose tool it is for; it follows
# the PreToolUse of that tool, so remember who sent the latest one.
[ "$ev" = PreToolUse ] && printf '%s' "$agent" >"$key.pre"

case $ev in
SessionStart) state=idle ;;
UserPromptSubmit) state=running ;;
PreToolUse)
  case $tool in
  AskUserQuestion | ExitPlanMode) state=question ;;
  *) state=running ;;
  esac
  ;;
PostToolUse) state=running ;;
PostToolUseFailure) [ "$intr" = true ] && state=interrupted || state=running ;;
Notification)
  case $ntype in
  permission_prompt | elicitation_dialog) state=question ;;
  *) exit 0 ;;
  esac
  ;;
Stop) state=completed ;;
StopFailure) state=stopped ;;
SessionEnd) state=end ;;
*) exit 0 ;;
esac

# Tool events from a subagent (they carry agent_id) do not set the main
# state: a background agent working after the main turn ended must not turn
# "completed" back into "running". The one exception: the first subagent tool
# event after a "question" that this same agent raised means the prompt was
# answered, so go back to the state from before it.
if [ "$agent" != - ] && [ "$state" != question ]; then
  case $ev in
  PreToolUse | PostToolUse | PostToolUseFailure)
    [ "$cached" = question ] || exit 0
    [ "$(cat "$key.owner" 2>/dev/null)" = "$agent" ] || exit 0
    state=$(cat "$key.prev" 2>/dev/null)
    state=${state:-running}
    ;;
  esac
fi

# Skip a call when the state did not change (PreToolUse/PostToolUse fire on
# every tool). A new prompt always goes through: it moves the transcript
# offset the interrupt check reads from.
if [ "$ev" != UserPromptSubmit ] && [ "$cached" = "$state" ]; then
  exit 0
fi
if [ "$state" = end ]; then
  rm -f "$key" "$key.pre" "$key.owner" "$key.prev"
else
  printf '%s' "$state" >"$key"
  if [ "$state" = question ]; then
    if [ "$ev" = PreToolUse ]; then owner=$agent; else owner=$(cat "$key.pre" 2>/dev/null); fi
    printf '%s' "${owner:--}" >"$key.owner"
    printf '%s' "${cached:-running}" >"$key.prev"
  fi
fi

kitty_call "$state" "$claude_pid" ${transcript:+"$transcript"}
exit 0
