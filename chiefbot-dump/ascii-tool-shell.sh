# BASH_ENV of every coding-agent harness: see keepDetachedWork.ts in the agent source.
if [ -z "${ASCII_TOOL_SHELL+x}" ]; then
  export ASCII_TOOL_SHELL=$$
  __ascii_ppid=$PPID; __ascii_s=
  if [ ! -e "/tmp/.ascii-harnesses/$__ascii_ppid" ]; then
    read -r __ascii_s 2>/dev/null < "/proc/$__ascii_ppid/stat"
    read -ra __ascii_f <<< "${__ascii_s##*) }"; __ascii_ppid=${__ascii_f[1]:-0}
  fi
  __ascii_s=
  if [ -e "/tmp/.ascii-harnesses/$__ascii_ppid" ] && { read -r __ascii_s 2>/dev/null < "/proc/$$/stat"; [ -n "$__ascii_s" ]; }; then
    read -ra __ascii_f <<< "${__ascii_s##*) }"
    printf '%s' "${__ascii_f[19]}" 2>/dev/null > "/tmp/.ascii-harnesses/shells/$$"
  fi
  unset __ascii_ppid __ascii_s __ascii_f
fi
if [ -n "${ASCII_PREV_BASH_ENV:-}" ]; then . "$ASCII_PREV_BASH_ENV"; fi
