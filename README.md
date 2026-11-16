# session

Persistent terminal sessions without the keybindings: tmux/screen minus the prefix key.

<!-- platforms: macos linux windows -->

Close the window and the session keeps running. Reattach from any terminal and the screen and
scrollback are all there. `session` intercepts no keys: to detach, close the window.

- One small binary for macOS, Linux and Windows. A per-user daemon starts automatically the first time you attach.
- Each session runs in a pty with a full terminal emulator (screen + 2000 lines of scrollback), so a
  reattach redraws exactly what was there.
- Several terminals can attach to one session at once. They share input and output.
- `session -d <name>` prints the live working directory of the session's shell.
- Sessions can have a password, so other programs running as you can't attach to them.

## Install

macOS and Linux:

```bash
curl -fsSL https://v57.dev/install/session | bash
```

Windows (PowerShell):

```powershell
powershell -c "irm v57.dev/install/session.ps1|iex"
```

The scripts ([`install/session.sh`](install/session.sh), [`install/session.ps1`](install/session.ps1)) download
the latest [release](https://github.com/v57/session/releases), verify its SHA-256 checksum, and install to
`~/.local/bin` (Windows: `%LOCALAPPDATA%\Programs\session\bin`). If that folder isn't on your `PATH`, they print how
to add it. Set `SESSION_VERSION=v0.1.0` to install a specific release or `SESSION_INSTALL_DIR` to install somewhere
else.

Releases have builds for macOS (Apple silicon and Intel), Linux (x86_64 and arm64, statically linked) and Windows
(x64 and arm64). You can also download an archive from the releases page or [build from source](#build).

Check the install:

```bash
session --version
```

```text
session 0.1.0
```

## Getting started

Start a session named `work` running your shell:

```bash
session work
```

Work as usual, then close the terminal window. Later, from any terminal:

```bash
session work
```

The screen comes back as you left it, with its scrollback, and whatever was running kept running. The same
command creates the session when it doesn't exist and attaches when it does, so it's the only one you need day to
day.

To run a program instead of your shell, put it after the name:

```bash
session build cargo watch -x test
```

The command runs only when the session is new; if `build` is already running, `session build …` attaches to it
and ignores the command. When the program in a session exits, the session ends and every attached terminal returns
to its prompt.

## Commands

```text
session <name> [cmd...]     attach to <name>, or create it (running cmd or your shell)
session -p <name> [cmd...]  the same, but a new session gets a password
session attach <name>       attach to an existing session only
session list                list sessions as JSON
session -d <name>           print the session's current working directory
session rename <from> <to>  rename a session
session kill <name>         end a session
session kill-all            end every session without a password
session --version           print the version (also -V)
session --help              print the usage (also -h, help)
```

### Attach or create: `session <name> [cmd...]`

Attaches to `<name>`, starting the daemon first if it isn't running. A new session runs `cmd`, or your shell when
there is none (`$SHELL` on macOS and Linux, `%ComSpec%` on Windows). The words of `cmd` are joined and split again
on spaces, so quotes inside it aren't kept: for a command line with quotes or pipes, start the session with your
shell and type it there.

A name can't start with `-`, and `create` is reserved (`session create` is a usage error, so a typo doesn't make a
session called "create").

### Attach only: `session attach <name>`

Like `session <name>`, but never creates a session: with no session of that name it fails.

### List: `session list`

Prints a JSON array, one object per session:

```bash
session list
```

```json
[
  {
    "id": "work",
    "title": "/bin/zsh",
    "attached": 1,
    "protected": false
  }
]
```

| Field | |
|---|---|
| `id` | the session's name |
| `title` | the command it was started with (your shell's path for a plain `session <name>`) |
| `attached` | how many terminals are attached right now |
| `protected` | whether it has a password |

When no daemon is running, `list` prints `[]` and doesn't start one.

### Working directory: `session -d <name>`

Prints the current working directory of the session's process, following every `cd`:

```bash
session -d work
```

```text
/Users/me/Projects/app
```

### Rename: `session rename <from> <to>`

Renames a session, also while terminals are attached to it. The new name must be free.

```text
session: renamed work to api
```

### End sessions: `session kill <name>`, `session kill-all`

`kill` ends one session and the program running in it:

```text
session: killed work
```

`kill-all` ends every session without a password. Protected sessions keep running; kill those by name:

```text
session: killed all sessions except 1 password-protected (kill those by name)
```

`list`, `kill`, `kill-all`, `rename` and `-d` act on running sessions only, so they never start the daemon. With no
daemon, `kill`, `rename` and `-d` print `session: no session daemon is running`.

### Exit codes

`0` on success, `1` when the command failed (no such session, a wrong password, the daemon unreachable), `2` for a
usage error.

## Passwords

`session -p work` asks for a new password (twice) and creates `work` with it. After that, attaching, `kill`,
`rename` and `-d` on `work` ask for the password. `list` still shows the session, marked `"protected": true`.
`kill-all` leaves protected sessions running. `-p` on a protected session that already exists asks for its
password and attaches; on one without a password it fails, as a password can't be added later.

The password is asked for on the terminal with echo off, up to three times. For scripts, set `SESSION_PASSWORD` instead. Other
processes running as you can read that variable, so the prompt is the safer choice. Without a terminal and without
the variable, a command on a protected session fails.

The daemon keeps only a salted hash of the password, in memory, and answers at most one wrong guess per second per
session. This keeps out other programs running as your user. It does not protect against your administrator (root),
who can read any process's memory.

## Configuration

Nothing needs setting. An optional JSON file changes how much scrollback each session keeps (default `2000` lines):

```json
{ "scrollback_cap": 5000 }
```

The file is `session/config.json` in your config folder: `~/Library/Application Support/session/config.json` on
macOS, `~/.config/session/config.json` on Linux (or under `$XDG_CONFIG_HOME`), `%APPDATA%\session\config.json` on
Windows. The daemon reads it when it starts; a file that doesn't parse is ignored.

## How it works

The first `session <name>` starts a daemon in the background (`session --daemon`), one per user. It owns the
sessions: each one is a pty with a terminal emulator that keeps the screen and the scrollback. `session` itself is
a thin client that passes your keystrokes and the session's output through untouched; closing the window just
disconnects it.

Clients talk to the daemon over a local socket in a per-user folder: `$XDG_RUNTIME_DIR/session` when that's set,
otherwise `~/Library/Application Support/session` on macOS, `~/.local/share/session` on Linux, and a named pipe on
Windows. Sessions live as long as the daemon, so they don't survive a restart.

[Shell](https://github.com/v57/Shell) uses `session` for its persistent tabs: it runs `session <name>` and reads
`session list`.

## Build

```bash
cargo build --release   # target/release/session
cargo test
```

## License

MIT
