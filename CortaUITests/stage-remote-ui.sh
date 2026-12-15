#!/bin/sh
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

# Builds the stage `RemoteWorkflowUITests` drives the live app against, at
# the directory given as $1, then writes `ready-$2` so the test can tell
# *this* run's stage from a previous run's leftovers. Run by the app's own shell in the test's first
# launch — the sandboxed UI-test runner can read all of `/` but write only
# its container, which the app cannot read. Everything here is local: the
# "remote" shell is a script named `ssh`, the SFTP peer is the real
# `/usr/libexec/sftp-server`, the "editor" rewrites the file it is handed.
set -eu
umask 077
s="$1"
nonce="$2"
case "$nonce" in *[!a-fA-F0-9-]*|'') exit 2 ;; esac
[ "${#nonce}" = 36 ] && [ "$s" = "/private/tmp/corta-remote-ui-$nonce" ] || exit 2
if [ "${3:-}" = cleanup ]; then
    [ ! -L "$s" ] && [ -d "$s" ] && [ ! -L "$s/ready-$nonce" ] || exit 2
    [ "$(stat -f '%d:%i:%u' "$s")" = "$(cat "$s/ready-$nonce")" ] || exit 2
    [ "$(stat -f '%u' "$s")" = "$(id -u)" ] || exit 2
    /bin/rm -rf "$s"
    exit 0
fi
[ "$#" = 2 ] || exit 2
mkdir -m 700 "$s"
remote_app="$s/remote/srv/app"
mkdir -p "$s/bin" "$remote_app/src" "$s/ApplicationSupport" "$s/downloads-$nonce"
printf 'hello\n' > "$remote_app/README.md"
head -c 300000 /dev/zero > "$remote_app/big.bin"
printf 'fn main() {}\n' > "$remote_app/src/main.rs"

cat > "$s/bin/ssh" <<EOS
#!/bin/sh
echo "Welcome to fakebox (staged remote, args: \$*)"
printf '\\033]7;file://fakebox$remote_app\\007'
export PS1='fakebox:\$ '
exec /bin/sh -i
EOS

cat > "$s/bin/sftp-ssh" <<EOS
#!/bin/sh
echo "argv: \$*" >> '$s/sftp-ssh.log'
exec /usr/libexec/sftp-server -d '$s/remote'
EOS

cat > "$s/bin/editor" <<EOS
#!/bin/sh
echo "editor: \$*" >> '$s/editor.log'
sleep 1
target=\$(/bin/realpath "\$1") || exit 2
[ -f "\$target" ] && [ "\$target" = "\$1" ] || exit 2
# An in-tree hard link can still alias a file outside this fixture.
[ "\$(/usr/bin/stat -f '%l' "\$target")" = 1 ] || exit 2
case "\$target" in '$s/ApplicationSupport/RemoteEdit/'*) ;; *) exit 2 ;; esac
printf 'hello, edited\\n' > "\$1"
EOS

chmod 755 "$s/bin/ssh" "$s/bin/sftp-ssh" "$s/bin/editor"

cat > "$s/config" <<EOS
suggest-applications-folder = false
preset.fakebox.shell = $s/bin/ssh
preset.fakebox.arguments = fakebox
open-file-command = $s/bin/editor {file} {line} {column}
EOS
stat -f '%d:%i:%u' "$s" > "$s/ready-$nonce"
