// Trampoline for posix_spawn: on Darwin, opening the PTY replica in a posix_spawn file
// action (even with POSIX_SPAWN_SETSID) does NOT make it the controlling terminal, so the
// kernel never sends SIGWINCH and /dev/tty is unavailable. posix_spawn has no TIOCSCTTY
// action, so this 10-line helper does it and execs the real program (fd 0 is the replica).
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) return 127;
    if (ioctl(STDIN_FILENO, TIOCSCTTY, 0) == -1) { perror("pty-exec: TIOCSCTTY"); return 126; }
    execv(argv[1], argv + 1);
    perror("pty-exec: execv");
    return 127;
}
