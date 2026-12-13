// termio-pty: `termio-pty <program> [args...]` makes fd 0 (the PTY replica the parent opened in a
// posix_spawn file action, after POSIX_SPAWN_SETSID) the controlling terminal, then execs the
// program. posix_spawn has no TIOCSCTTY action; without it ssh never gets SIGWINCH and /dev/tty
// is missing (docs/spikes.md S4). No dependencies beyond Darwin.
import Darwin

let args = CommandLine.arguments
guard args.count >= 2 else { exit(127) }
if ioctl(STDIN_FILENO, TIOCSCTTY, 0) == -1 {
    perror("termio-pty: TIOCSCTTY")
    exit(126)
}
let argv: [UnsafeMutablePointer<CChar>?] = args.dropFirst().map { strdup($0) } + [nil]
execv(args[1], argv)
perror("termio-pty: execv")
exit(127)
