#!/usr/bin/env zsh
# Tests for the `codex` wrapper function in zsh/.config/zsh/60-claude.zsh (cc/agy flags for codex).
# A stub `codex` first in PATH prints its arguments, so nothing real is started.
# Usage: zsh codex-flags-test.zsh
emulate -L zsh
here=${0:A:h}
tmp=$(mktemp -d /tmp/codex-flags-test-XXXXXX)
trap 'rm -rf $tmp' EXIT
mkdir -p $tmp/bin $tmp/home
print -r -- '#!/bin/sh
for a in "$@"; do printf "[%s]" "$a"; done; echo' > $tmp/bin/codex
chmod +x $tmp/bin/codex
touch $tmp/home/work.config.toml $tmp/shot.png
path=($tmp/bin $path)
export CODEX_HOME=$tmp/home
source $here/../../zsh/.config/zsh/60-claude.zsh
alias cx >/dev/null || { print "FAIL  60-claude.zsh did not define cx"; exit 1 }
BYPASS=--dangerously-bypass-approvals-and-sandbox

fail=0
t() {  # expected, then the command line as typed (aliases expand, as at the prompt)
  local want=$1 got; shift
  got=$(eval "$*" 2>&1)
  if [[ $got == $want ]]; then print -r -- "PASS  $*"; else print -r -- "FAIL  $*"; print -r -- "      want $want"; print -r -- "      got  $got"; fail=1; fi
}

t '[resume][--last]'                          codex -c
t '[resume][--last]'                          codex --continue
t "[resume][--last][$BYPASS]"                 cx -c
t "[resume][--last][$BYPASS][fix the bug]"    cx -c '"fix the bug"'
t '[resume]'                                  codex -r
t "[resume][$BYPASS]"                         cx -r
t '[resume][01a2-abc]'                        codex -r 01a2-abc
t '[resume][01a2-abc][go on]'                 codex --resume 01a2-abc '"go on"'
t '[resume][01a2-abc]'                        codex --resume=01a2-abc
t '[resume][01a2-abc]'                        codex --conversation 01a2-abc
t '[resume][-m][gpt-x]'                       codex -r -m gpt-x
t '[fork][--last]'                            codex -c --fork-session
t '[fork][01a2-abc]'                          codex --fork-session -r 01a2-abc
t '[resume][--last][-m][gpt-x]'               codex -m gpt-x -c
# codex's own -c still works, alone and next to the new one
t '[-c][model="o3"]'                          codex -c "'model=\"o3\"'"
t '[-c][projects."/x y".trust_level="trusted"]' codex -c "'projects.\"/x y\".trust_level=\"trusted\"'"
t '[resume][--last][-c][model="o3"]'          codex -c "'model=\"o3\"'" -c
t '[exec][say hi]'                            codex -p '"say hi"'
t "[exec][$BYPASS][say hi]"                   cx -p '"say hi"'
t '[exec][say hi]'                            codex --print '"say hi"'
t '[-p][work][say hi]'                        codex -p work '"say hi"'
t '[--profile][nope][say hi]'                 codex --profile nope '"say hi"'
t '[look at this]'                            codex -i '"look at this"'
t '[look at this]'                            codex --prompt-interactive '"look at this"'
t "[-i][$tmp/shot.png][what is this]"         codex -i $tmp/shot.png '"what is this"'
t "[$BYPASS]"                                 codex --dangerously-skip-permissions
t '[-c][model_reasoning_effort="high"]'       codex --effort high
t '[-c][model_reasoning_effort="xhigh"][hi]'  codex --effort=max hi
t '[--version]'                               codex -v
# untouched: plain prompts, real subcommands and whatever follows them
t '[]'                                        'codex ""'
t '[hello there]'                             codex '"hello there"'
t '[exec][-c][model="o3"][-p][x][hi]'         codex exec -c "'model=\"o3\"'" -p x hi
t '[mcp][add][x][--][cmd][-c][-r]'            codex mcp add x -- cmd -c -r
t "[$BYPASS][resume][--last]"                 cx resume --last
t '[fix it][-c]'                              codex '"fix it"' -c
t '[--][-c]'                                  codex -- -c
t '[-m][gpt-x][--search][hi]'                 codex -m gpt-x --search hi
t ''                                          codex
# a prompt after -c that merely contains "=" is still a prompt
t '[resume][--last][why is x = 1 here]'       codex -c '"why is x = 1 here"'
exit $fail
