# tincan

**Two cans and a string — except the string is TCP and the cans talk back.**

A netcat chat link that *speaks* whatever the other side sends. Text typed on one machine is read
aloud on the other by `espeak`, wrapped in a `cowsay` bubble, with one randomly chosen pet per
session so you can tell your conversations apart.

```
 ____________________________________
< i can hear you from the other room >
 ------------------------------------
      \                    / \  //\
       \    |\___/|      /   \//  \\
            /0  0  \__  /    //  | \ \
           /     /  \/_/    //   |  \  \
           @_^_@'/   \/_   //    |   \   \
           //_^_/     \/_ //     |    \    \
        ( //) |        \///      |     \     \
      ( / /) _|_ /   )  //       |      \     _\
    ( // /) '/,_ _ _/  ( ; -.    |    _ _\.-~        .-~~~^-.
  (( / / )) ,-{        _      `-.|.-~-.           .~         `.
 (( // / ))  '/\      /                 ~-. _ .-~      .-~^-.  \
 (( /// ))      `.   {            }                   /      \  \
  (( / ))     .----~-.\        \-'                 .~         \  `. \^-.
             ///.----..>        \             _ -~             `.  ^-`  ^-_
               ///-._ _ _ _ _ _ _}^ - - - - ~                     ~-- ,.-~
                                                                  /.-~
```

## Why

This is a toy. It was written for fun, and it is not trying to be Signal, or `talk`, or anything
you'd put in a runbook. If you need a serious channel, you already know where to find one.

That said, it does a real thing: a terminal on the other side of the house should be able to get
your attention without you looking at it. Long build finishing, a box coming back up, someone in the lab wanting a hand —
`tincan` turns a spare TCP port into an intercom.

It is 400-odd lines of `bash` and one `nc` process. Nothing to install, nothing listening on a
socket it shouldn't be, nothing you can't read in five minutes.

## Quickstart

```sh
# on the machine that listens
./tincan.sh server

# on the machine that connects
./tincan.sh client 192.168.1.50
```

Type a line, press Enter, hear it on the far end. `/exit` or `Ctrl-C` closes the session cleanly
on both sides.

Default port is **6711**.

## What a session looks like

```
[*] tincan.sh 2.1.0 starting up
[+] netcat found (/usr/bin/nc)
[+] speech engine found (espeak)
[+] cowsay found (/usr/games/cowsay)
[+] listening on port 6711
[*] pet: tux   voice: male   tts: espeak   width: 96
[*] type a line + Enter to send;  /exit or Ctrl-C to quit
>
 _______________________________________________
< the deploy finished, you can stop watching it >
 -----------------------------------------------
   \
    \
        .--.
       |o_o |
       |:_/ |
      //   \ \
     (|     | )
    /'\_   _/`\
    \___)=(___/

> on my way
```

Status markers follow the Metasploit convention: `[+]` ok, `[-]` error, `[*]` info, `[!]` warning.

## Install

```sh
git clone https://github.com/<you>/tincan.git
cd tincan
chmod +x tincan.sh
```

Optionally put it on your `$PATH`:

```sh
sudo install -m755 tincan.sh /usr/local/bin/tincan
```

### Dependencies

| Package  | Required | Without it                                        |
|----------|----------|---------------------------------------------------|
| `netcat` | **yes**  | won't run — OpenBSD, Ncat and traditional flavors are autodetected |
| `espeak` | no       | text displays but is not spoken                   |
| `cowsay` | no       | text prints plainly, no pets                      |

`tincan` checks these at startup and prints the correct install command for your package manager
(apt / dnf / pacman / zypper / apk / brew). To check without starting a session:

```sh
./tincan.sh --check
```

```
[*] tincan.sh 2.1.0 dependency check
[+] netcat found (/usr/bin/nc)
[+] speech engine found (espeak)
[+] cowsay found (/usr/games/cowsay)
[+] all required dependencies present
```

## Options

```
-h, --help               show help and exit
    --version            show version and exit
-l, --list-pets          list available cowsay characters and exit
-c, --cow NAME           pin a pet for the whole session (default: random)
-v, --voice male|female  select TTS voice gender (default: male)
-W, --width COLS         cowsay bubble wrap width (default: terminal width)
-p, --port PORT          port to use (default: 6711)
    --no-color           disable colored status output
    --check              run dependency check and exit
```

### Environment

| Variable      | Example                  | Effect                              |
|---------------|--------------------------|-------------------------------------|
| `NC`          | `ncat`                   | force a specific netcat binary      |
| `COW`         | `tux`                    | same as `--cow`                     |
| `ESPEAK_OPTS` | `-s 160 -v en`           | raw TTS options — overrides `--voice` |
| `NO_COLOR`    | `1`                      | disable colored output              |

### Examples

```sh
./tincan.sh --cow dragon --voice female server 7000
./tincan.sh client 10.0.0.1 --voice female --port 9000
./tincan.sh --width 40 server        # uConsole / other small screens
./tincan.sh --list-pets              # 47 pets on a stock cowsay
```

Pets are picked at random per session and held for the whole run, so the shape in the bubble is a
free identifier for *which* link you're looking at when you have two open.

## How it works

Two FIFOs sit between your keyboard and `nc`:

```
keyboard ──► SEND_FIFO ──► nc ──► remote
                            │
remote ────────────────────►┴──► RECV_FIFO ──► speak_loop ──► cowsay + espeak
```

Splitting send from receive means `nc`'s PID is tracked independently of the render loop — that is
what makes `Ctrl-C` teardown reliable, which the single-FIFO v1 got wrong. A watcher polls `kill -0`
on that PID so a remote hangup is reported instead of silently wedging the session.

`SEND_FIFO` is opened `O_RDWR` on fd 3, so `nc`'s read-open succeeds immediately rather than
blocking for a writer, and the pipe stays open for the life of the chat.

## Security

**Traffic is plaintext.** It's `nc` — no encryption, no authentication, no framing. Anyone on the
path reads every line, and anyone who can reach the port can talk to your speakers.

Keep it to a network you trust, or tunnel it:

```sh
ssh -L 6711:localhost:6711 user@remote
./tincan.sh client localhost
```

Incoming lines are passed to `cowsay` and the TTS engine as arguments, never evaluated by the
shell — a remote peer can't inject commands. What they *can* do is make noise in your room, so
don't leave a listener up on an untrusted segment and walk away.

## Changelog

### 2.1.0

- `Ctrl-C` works reliably — two-FIFO model, `nc` PID tracked directly
- `/exit` at the prompt quits gracefully
- `-v` / `--voice male|female` selects TTS gender
- one random pet chosen at startup, kept for the whole session
- `-c` / `--cow` and `-l` / `--list-pets` refined
- remote disconnect is detected and reported
- `-W` / `--width` sets bubble wrap width, for small screens

### 1.x

Single-FIFO prototype. Worked, but wouldn't die.

## License

MIT — see [LICENSE](LICENSE).

