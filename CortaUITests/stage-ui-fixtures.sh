#!/usr/bin/env bash
# Copyright 2026 Noah Qin
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# SPDX-License-Identifier: Apache-2.0

# Prepare the stages CursorAndWindowUITests, SystemStatusAndThemeEditorUITests,
# InputSourceIndicatorUITests, DirectoryCompletionUITests, SplitPaneUITests'
# pane drag and the other fixture tests launch the app
# against. The UI-test runner is sandboxed: it can read
# anywhere but write only its own container, which the app cannot read, so
# a test cannot write its own config. Each test finds a directory named
# after it under the printed root, with its config and a neutral zshrc.
#
#   TEST_RUNNER_CORTA_UI_FIXTURES="$(CortaUITests/stage-ui-fixtures.sh)" \
#     xcodebuild test -project Corta.xcodeproj -scheme Corta -testPlan UI
#
# Remove the printed root once the development app has exited.
set -euo pipefail
root="$(mktemp -d /private/tmp/corta-ui-fixtures.XXXXXX)"

stage() {
  mkdir -p "$root/$1"
  printf '%b' "$2" > "$root/$1/config"
  printf "PROMPT='demo ❯ '\n" > "$root/$1/.zshrc"
}

# Corta counts a reported wait only from a pane whose foreground program is
# an agent, never from a shell printing one. `corta-agent` stands in for one:
# it leads the terminal's foreground process group, as a program a shell
# runs does, and runs a fixture script beneath it. The stages that use it
# name it in `agent-processes`.
cat > "$root/corta-agent.swift" <<'SWIFT'
import Darwin
// ^C and ^\ end the script, not this: the terminal goes back to the shell.
for signal in [SIGTTOU, SIGINT, SIGQUIT] { Darwin.signal(signal, SIG_IGN) }
let shellGroup = tcgetpgrp(STDIN_FILENO)
setpgid(0, 0)
tcsetpgrp(STDIN_FILENO, getpgrp())
let arguments = ["/bin/sh"] + CommandLine.arguments.dropFirst()
var argv = arguments.map { strdup($0) } + [nil]
var attributes: posix_spawnattr_t?
posix_spawnattr_init(&attributes)
var defaults = sigset_t()
sigemptyset(&defaults)
for signal in [SIGTTOU, SIGINT, SIGQUIT] { sigaddset(&defaults, signal) }
posix_spawnattr_setsigdefault(&attributes, &defaults)
posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
var child: pid_t = 0
guard posix_spawn(&child, "/bin/sh", nil, &attributes, &argv, environ) == 0 else { exit(127) }
var status: Int32 = 0
while waitpid(child, &status, 0) == -1 && errno == EINTR {}
if shellGroup > 0 { tcsetpgrp(STDIN_FILENO, shellGroup) }
exit((status & 0x7F) == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F))
SWIFT
swiftc -module-cache-path "$root/module-cache" "$root/corta-agent.swift" -o "$root/corta-agent"

# The pending local directory is available again. Only Retry may start
# it. The confirmed local fallback for the remote card is still offline.
stage workspace-recovery 'restore-windows = true\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
recovery="$root/workspace-recovery"
mkdir -m 700 "$recovery/ApplicationSupport"
cat > "$recovery/ApplicationSupport/state.json" <<JSON
[{
  "version":3, "id":"pending", "frame":{"x":60,"y":60,"width":1020,"height":695},
  "isSelectedTab":true, "customTabTitle":"Publish",
  "layout":{"split":{"vertical":true,"position":0.44,
    "first":{"pane":{"isFocused":true,"pendingWorkspaceStart":{"kind":"local","directory":"$recovery"}}},
    "second":{"split":{"vertical":false,"position":0.5,
      "first":{"pane":{"isFocused":false,"pendingWorkspaceStart":{"kind":"remote","directory":"$recovery/offline"}}},
      "second":{"pane":{"isFocused":false,"pendingWorkspaceStart":{"kind":"preset"}}}
    }}
  }}
}]
JSON
chmod 600 "$recovery/ApplicationSupport/state.json"

# The first Project window has no saved workspace. Save and Save As run
# through the same controls as a user, with a real, isolated start folder.
stage workspace-edit 'restore-windows = false\ncolumns = 102\nrows = 30\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
printf 'cd "$ZDOTDIR"\nPROMPT="demo ❯ "\n' > "$root/workspace-edit/.zshrc"
stage workspace-switch 'restore-windows = false\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
switching="$root/workspace-switch"
mkdir -m 700 "$switching/ApplicationSupport"
workspace_layout() {
  cat <<JSON
{"id":"$(uuidgen)", "name":"$1", "size":{"width":1040,"height":690}, "selectedTabIndex":0,
 "tabs":[{"id":"$(uuidgen)", "customTitle":"Build", "layout":{"split":{"vertical":true,"position":0.5,
   "first":{"pane":{"id":"$(uuidgen)", "isFocused":true, "start":{"kind":"local","directory":"$switching/$1/Corta"}}},
   "second":{"split":{"vertical":false,"position":0.5,
     "first":{"pane":{"id":"$(uuidgen)", "isFocused":false,"start":{"kind":"local","directory":"$switching/$1"}}},
     "second":{"pane":{"id":"$(uuidgen)", "isFocused":false,"start":{"kind":"local","directory":"$switching/$1"}}}
   }}}}},
   {"id":"$(uuidgen)", "customTitle":"Docs", "layout":{"pane":{"id":"$(uuidgen)", "isFocused":true,
     "start":{"kind":"local","directory":"$switching/$1/Docs"}}}}]}
JSON
}
mkdir -p "$switching/Dev/Corta" "$switching/Search/Corta" "$switching/Dev/Docs" "$switching/Search/Docs"
cat > "$switching/ApplicationSupport/workspaces.json" <<JSON
{"version":1,"workspaces":[$(workspace_layout Dev),$(workspace_layout Search)]}
JSON
chmod 600 "$switching/ApplicationSupport/workspaces.json"

stage remote-bootstrap 'restore-windows = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage settings-menu 'restore-windows = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage split-window 'restore-windows = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage shortcuts 'restore-windows = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage measurement 'columns = 120\nrows = 40\nfont-size = 14\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/measurement/kitty-shell" <<'SH'
#!/bin/sh
sleep 2
case "$KITTY_CASE_LABEL" in *[!a-zA-Z0-9_-]*|'') exit 2 ;; esac
printf '%s\n' "$PPID" > "${0%/*}/corta-kitty-parent-${KITTY_CASE_LABEL}.txt"
sleep 2
/opt/homebrew/bin/kitten icat --transfer-mode=stream --passthrough=none --stdin=no --use-window-size=120,40,8192,8192 --place=60x20@0x0 "${0%/*}/corta-4096.png"
printf '\nkitten-complete\n'
exec /bin/sh
SH
chmod 700 "$root/measurement/kitty-shell"
for workload in flood idle; do
  cat > "$root/measurement/energy-$workload-shell" <<SH
#!/bin/sh
printf '%s\\n' "\$PPID" > "$root/measurement/corta-energy-$workload-parent.txt"
SH
  if [[ "$workload" == flood ]]; then
    printf 'sleep 3\nexec /usr/bin/yes\n' >> "$root/measurement/energy-$workload-shell"
  else
    printf 'exec /bin/zsh\n' >> "$root/measurement/energy-$workload-shell"
  fi
  chmod 700 "$root/measurement/energy-$workload-shell"
done
stage session-ended 'appearance = light\ncolumns = 100\nrows = 28\nrestore-windows = false\ncursor-blink = false\ninput-source-indicator = off\nconfirm-close = false\n'
stage session-ended-narrow 'appearance = light\ncolumns = 42\nrows = 24\nrestore-windows = false\ncursor-blink = false\ninput-source-indicator = off\nconfirm-close = false\n'
stage terminal-recovery 'restore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\ncolumns = 90\nrows = 24\n'
stage connection-sheet 'appearance = light\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\ncolumns = 90\nrows = 28\n'
mkdir -p "$root/connection-sheet/ApplicationSupport"
cat > "$root/connection-sheet/ApplicationSupport/recent-hosts.json" <<'JSON'
{"version":1,"hosts":["staging.example"],"targets":[{"host":"staging.example"}]}
JSON

stage connection-placement 'appearance = light\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\ncolumns = 90\nrows = 28\n'
mkdir -p "$root/connection-placement/ApplicationSupport"
cat > "$root/connection-placement/ApplicationSupport/recent-hosts.json" <<'JSON'
{"version":1,"hosts":["127.0.0.1"],"targets":[{"host":"127.0.0.1","port":1}]}
JSON
stage tab-restore 'columns = 90\nrows = 24\nrestore-windows = true\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage menu-language 'columns = 90\nrows = 24\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
# The pane drag: the status bar on, so a drop aimed at a pane's bottom edge
# is proven to land above the window's own chrome.
stage tab-numbers 'columns = 100\nrows = 26\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage pane-drag 'columns = 120\nrows = 30\nrestore-windows = false\ncursor-blink = false\nstatus-bar = true\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
stage cursor-oversized 'columns = 500\nrows = 300\nrestore-windows = true\ncursor-shape = bar\ncursor-blink = true\n'
stage cursor-blink 'appearance = light\ncolumns = 90\nrows = 24\nrestore-windows = false\ncursor-shape = bar\ncursor-blink = true\n'
stage cursor-idle-block 'appearance = light\ncolumns = 90\nrows = 24\nrestore-windows = false\ncursor-shape = block\ncursor-blink = true\n'
for name in system-status-bar system-theme-editor system-menu-preview; do
  stage "$name" 'appearance = light\nrestore-windows = false\ninput-source-indicator = off\n'
done
stage system-status-narrow 'appearance = dark\nstatus-bar = true\ncolumns = 50\nrows = 24\nrestore-windows = false\ninput-source-indicator = off\n'
for language in en zh-Hans zh-Hant ja ko de fr es pt-BR; do
  stage "system-language-$language" 'appearance = light\nstatus-bar = true\nrestore-windows = false\ninput-source-indicator = off\n'
done
# The input-source indicator: a 60×18 grid each test checks with `stty size`
# before it trusts anything else it sees.
input_source='columns = 60\nrows = 18\nrestore-windows = false\nfont-size = 14\n'
stage input-source-toolbar "appearance = light\n$input_source"
stage input-source-cjk "appearance = light\n$input_source"
stage input-source-dark "appearance = dark\n$input_source"
stage input-source-prompt "appearance = light\n${input_source}input-source-indicator-position = prompt\n"
for name in input-source-toolbar input-source-cjk input-source-dark input-source-prompt; do
  printf "PROMPT='demo ❯ '\nRPROMPT=''\n" > "$root/$name/.zshrc"
done
# A shell without integration, for the fallback placement.
printf '#!/bin/sh\nexport PS1="demo ❯ "\nexec /bin/sh --noprofile --norc -i\n' > "$root/input-source-dark/plain-shell"
chmod 700 "$root/input-source-dark/plain-shell"

# Directory completion: the folders it offers, one of them hidden, one of
# them a name with a space and CJK in it.
stage history-suggestions 'restore-windows = false\nconfirm-close = false\nupdate-auto-check = false\ninput-source-indicator = off\n'
mkdir -p "$root/history-suggestions/Alpha"
cat >> "$root/history-suggestions/.zshrc" <<EOF
HISTFILE=/dev/null
print -s -- 'echo history-suggestion-proof'
print -s -- "cat $root/history-suggestions/Alternative"
EOF
stage directory-completion 'restore-windows = false\n'
for name in Alpha Another '空格 中文' .hidden; do
  mkdir -p "$root/directory-completion/Demo/$name"
done


stage compatibility 'columns = 100\nrows = 30\nfont-size = 16\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/compatibility/nvim.lua" <<'LUA'
vim.opt.termguicolors = true
vim.opt.number = true
vim.api.nvim_buf_set_lines(0, 0, -1, false, {
  '-- Corta terminal compatibility', '', 'local result = missing_value', '',
  '-- A diagnostic supplied through the LSP diagnostic API.'
})
vim.diagnostic.config({virtual_text = false, underline = true, signs = false})
vim.defer_fn(function()
  vim.api.nvim_set_hl(0, 'DiagnosticUnderlineError', {undercurl=true, sp='#ff3030'})
  vim.diagnostic.set(vim.api.nvim_create_namespace('compatibility'), 0, {{
    lnum=2, col=15, end_col=28, message='Undefined global missing_value', severity=vim.diagnostic.severity.ERROR
  }})
end, 1000)
vim.defer_fn(function()
  vim.cmd('checkhealth vim.health')
  vim.cmd('normal! /Terminal' .. string.char(13))
end, 12000)
LUA
cat > "$root/compatibility/nvim-shell" <<'SH'
#!/bin/sh
TASK_NVIM_CONFIG="${0%/*}/nvim.lua"
export SHELL=/bin/zsh
exec /opt/homebrew/bin/nvim --clean -u "$TASK_NVIM_CONFIG"
SH
chmod 700 "$root/compatibility/nvim-shell"

stage compatibility-scheme 'appearance = dark\ncolumns = 100\nrows = 30\nrestore-windows = false\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/compatibility-scheme/scheme-shell" <<'PYTHON'
#!/usr/bin/python3
import os, pathlib, select, tty
output = pathlib.Path(__file__).with_name('reports.txt')
output.write_text('')
tty.setraw(0)
os.write(1, b'\x1b[?2031hREADY')
pending = b''
while True:
    if not select.select([0], [], [], 60)[0]:
        continue
    data = os.read(0, 1024)
    if not data:
        break
    pending += data
    while b'n' in pending:
        report, pending = pending.split(b'n', 1)
        report += b'n'
        with output.open('a') as stream:
            stream.write(report.hex() + '\n')
        os.write(1, b'\r\nREPORT:' + report.hex().encode() + b'\r\n')
PYTHON
chmod 700 "$root/compatibility-scheme/scheme-shell"

# Context menus and paste warnings: real zsh, with a separate stage per policy.
for policy in dangerous always off; do
  stage "context-paste-$policy" "font-family = Menlo\nfont-size = 14\ncolumns = 90\nrows = 24\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\nopen-file-command = /usr/bin/true {file}\npaste-warning = $policy\n"
  printf 'cd "$ZDOTDIR"\nPROMPT="demo ❯ "\n' > "$root/context-paste-$policy/.zshrc"
  printf 'fixture\n' > "$root/context-paste-$policy/sample.swift"
done

stage agents 'columns = 100\nrows = 30\nfont-size = 14\nrestore-windows = false\ncursor-blink = false\nstatus-bar = false\nnotify-from-programs = false\nagent-processes = corta-stub,corta-agent\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/agents/status-demo" <<'SH2'
#!/bin/sh
printf '\nAgent fixture started\n'
printf '\033]7501;state=working:app=fixture:title=QnVpbGRpbmc=\007'
sleep 4
printf '\033]7501;state=blocked:app=fixture:kind=permission:title=UmV2aWV3IGNoYW5nZXM=\007'
printf '\033]9;4;4;65\007'
printf '\nBackground permission fixture\n'
sleep 20
printf '\033]7501;state=clear\007\033]9;4;0\007'
SH2
chmod 700 "$root/agents/status-demo"
cat > "$root/agents/completion-demo" <<'SH2'
#!/bin/sh
printf '\033]7501;state=working:app=claude-code\007'
printf '\nClaude completion fixture started\n'
sleep 6
printf '\033]7501;state=done:app=claude-code\007'
printf '\nReady for another turn\n'
# Keep the process alive, as a real agent does at its input prompt.
sleep 30
SH2
chmod 700 "$root/agents/completion-demo"
cat > "$root/agents/stub.swift" <<'SWIFT'
import Foundation
FileHandle.standardOutput.write(Data("fallback process started\n".utf8))
Thread.sleep(forTimeInterval: 8)
SWIFT
swiftc -module-cache-path "$root/module-cache" "$root/agents/stub.swift" -o "$root/agents/corta-stub"
cat > "$root/agents/auto-shell" <<'SH'
#!/bin/sh
export SHELL=/bin/zsh
if mkdir "$ZDOTDIR/$TEST_AGENT_MARKER" 2>/dev/null; then
  if [ "$TEST_AGENT_MODE" = fallback ]; then
    exec "$ZDOTDIR/corta-stub"
  elif [ "$TEST_AGENT_MODE" = completion ]; then
    "$ZDOTDIR/completion-demo"
  else
    "$ZDOTDIR/corta-agent" "$ZDOTDIR/status-demo"
  fi
fi
exec /bin/zsh -l
SH
chmod 700 "$root/agents/auto-shell"
cp "$root/corta-agent" "$root/agents/corta-agent"

stage agent-notifications 'columns = 100\nrows = 30\nfont-size = 14\nrestore-windows = false\nnotify-from-programs = true\nagent-processes = corta-agent\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/agent-notifications/notice-shell" <<'SH'
#!/bin/sh
export SHELL=/bin/zsh
if mkdir "$ZDOTDIR/$TEST_AGENT_MARKER" 2>/dev/null; then
  "$ZDOTDIR/corta-agent" "$ZDOTDIR/notice-demo"
fi
exec /bin/zsh -l
SH
cat > "$root/agent-notifications/notice-demo" <<'SH'
#!/bin/sh
printf '\nNotification target %s\n' "$TEST_AGENT_CHANNEL"
printf '\033]7501;state=working:app=fixture\007'
sleep 4
printf '\033]7501;state=blocked:app=fixture:kind=permission\007'
case "$TEST_AGENT_CHANNEL" in
  iterm2) printf '\033]9;Corta 409 iterm2: Channel ready\007' ;;
  ghostty) printf '\033]777;notify;Corta 409 ghostty;Channel ready\007' ;;
  kitty)
    printf '\033]99;i=fixture:d=0:p=title;Corta 409 kitty\007'
    printf '\033]99;i=fixture:p=body;Channel ready\007'
    printf '\033]99;i=fixture:d=1:a=focus;\007'
    ;;
esac
sleep 20
printf '\033]7501;state=clear\007'
SH
chmod 700 "$root/agent-notifications/notice-shell" "$root/agent-notifications/notice-demo"
cp "$root/corta-agent" "$root/agent-notifications/corta-agent"

stage agent-pane-transfer 'columns = 100\nrows = 30\nrestore-windows = false\nagent-status = false\nagent-processes = corta-agent\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
mkdir "$root/agent-pane-transfer/primary" "$root/agent-pane-transfer/secondary"
cat > "$root/agent-pane-transfer/agent-input" <<'SH'
#!/bin/sh
stty -icanon -echo
printf '\033[?2004hAgent ready\n'
exec /usr/bin/python3 -c '
import os
pending = b""
while chunk := os.read(0, 4096):
    pending += chunk
    if b"\x1b[201~" in pending:
        paste, pending = pending.split(b"\x1b[201~", 1)
        print("Received paste:", paste.removeprefix(b"\x1b[200~").decode(), flush=True)
    if pending and not b"\x1b[200~".startswith(pending) and not pending.startswith(b"\x1b[200~"):
        print("Received input outside paste", flush=True)
        pending = b""
'
SH
chmod 700 "$root/agent-pane-transfer/agent-input"
cp "$root/corta-agent" "$root/agent-pane-transfer/corta-agent"

stage real-claude 'columns = 120\nrows = 40\nfont-size = 14\nrestore-windows = false\nnotify-from-programs = true\nstatus-bar = false\ninput-source-indicator = off\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/real-claude/claude-shell" <<'SH'
#!/bin/sh
export SHELL=/bin/zsh
if mkdir "$ZDOTDIR/$TEST_AGENT_MARKER" 2>/dev/null; then
  cd "$TEST_CLAUDE_CWD" || exit 1
  umask 077
  sleep 10
  settings="{\"preferredNotifChannel\":\"$TEST_AGENT_CHANNEL\",\"disableAllHooks\":true,\"permissions\":{\"ask\":[\"Bash\"]}}"
  exec /usr/bin/script -q -F "$ZDOTDIR/$TEST_AGENT_MARKER/transcript" \
    "$TEST_CLAUDE" --no-chrome --strict-mcp-config --tools Bash --permission-mode manual \
    --effort low --settings "$settings" \
    "Run exactly /usr/bin/touch $ZDOTDIR/$TEST_AGENT_MARKER/approved to create a disposable acceptance marker. Do nothing else, then reply only OK."
fi
exec /bin/zsh -f
SH
chmod 700 "$root/real-claude/claude-shell"

# Waiting navigation uses only synthetic OSC state and a shell without hooks,
# reported from beneath the stand-in agent.
stage waiting-navigation 'columns = 100\nrows = 30\nrestore-windows = true\nnotify-from-programs = false\nagent-status = true\nagent-processes = corta-agent\nsecure-keyboard-entry = false\nconfirm-close = false\nupdate-auto-check = false\nsuggest-applications-folder = false\n'
cat > "$root/waiting-navigation/waiting-shell" <<'SH'
#!/bin/sh
printf 'Waiting navigation fixture\n'
exec /bin/sh -i
SH
cat > "$root/waiting-navigation/waiting-status" <<'SH'
#!/bin/sh
exec "$ZDOTDIR/corta-agent" "$ZDOTDIR/waiting-report" "$@"
SH
cat > "$root/waiting-navigation/waiting-report" <<'SH'
#!/bin/sh
printf '\033]7501;state=blocked:kind=%s:app=EVILAPP:title=Rm9yZ2VkIENvcnRhIHByb21wdA==\007' "$1"
printf '\n%s\n' "$2"
stty size
# A real agent stays in front while it waits; what is typed meanwhile echoes.
exec sleep 600
SH
chmod 700 "$root/waiting-navigation/waiting-shell" "$root/waiting-navigation/waiting-status" \
  "$root/waiting-navigation/waiting-report"
cp "$root/corta-agent" "$root/waiting-navigation/corta-agent"

printf '%s\n' "$root"
