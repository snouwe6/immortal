// The rescue screen: takes over the display when the system drive stays away, shows how
// it is going, and offers a small shell that lives in memory. Goes back to the desktop
// by itself when the drive is back.
//   immortal-rescue [show]     show: only a look, with the drive in place. (Runs in the keeper's little world: / is /run/immortal)
// Everything it touches is in memory. The desktop may be frozen and can't let go of the
// screen; normally logind makes it, and if that is frozen too, this does it itself.
#define _GNU_SOURCE
#include <crypt.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/klog.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define SCREEN 11                         // a console nobody uses: logins are on 1 to 6
#define HOME "/run/immortal-rescue"       // the password's hash, and the shell's world:
#define ROOT HOME "/root"
#define DRM_SET_MASTER _IO('d', 0x1e)
#define DRM_DROP_MASTER _IO('d', 0x1f)

static int show, vt, tty, from, forced, cards[16], ncards;

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}
static void nap(double s) {
  struct timespec t = {(time_t)s, (long)((s - (time_t)s) * 1e9)};
  nanosleep(&t, NULL);
}
static size_t slurp(const char *path, char *to, size_t max) {
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  ssize_t n = fd < 0 ? 0 : read(fd, to, max - 1);
  if (fd >= 0) close(fd);
  to[n < 0 ? 0 : n] = 0;
  return n < 0 ? 0 : (size_t)n;
}
static void event(const char *what) { // the keeper puts it in the report
  if (show) return;
  int fd = open("/rescue-events", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
  if (fd >= 0) { dprintf(fd, "%s\n", what); close(fd); }
}
static int drive_is_back(void) {
  char s[256];
  if (show) return 0;
  slurp("/status", s, sizeof s);
  return !strncmp(s, "on ", 3);
}

// ── The screen ──
static int active(void) {
  struct vt_stat s = {0};
  ioctl(vt, VT_GETSTATE, &s);
  return s.v_active;
}
static int switch_to(int n, double patience) {
  ioctl(vt, VT_ACTIVATE, n);
  for (double end = now() + patience; now() < end; nap(0.05))
    if (active() == n) return 1;
  return active() == n;
}
// Borrow the desktop's own handles on the graphics card, and give up its hold through them.
static void take_cards(void) {
  DIR *procs = opendir("/proc");
  struct dirent *p;
  while (procs && (p = readdir(procs))) {
    int pid = atoi(p->d_name), pidfd = -1;
    if (pid <= 0) continue;
    char dir[64];
    snprintf(dir, sizeof dir, "/proc/%d/fd", pid);
    DIR *fds = opendir(dir);
    struct dirent *f;
    while (fds && (f = readdir(fds))) {
      char path[128], to[128];
      snprintf(path, sizeof path, "%s/%.20s", dir, f->d_name);
      ssize_t n = readlink(path, to, sizeof to - 1);
      if (n < 0) continue;
      to[n] = 0;
      if (strncmp(to, "/dev/dri/card", 13)) continue;
      if (pidfd < 0) pidfd = (int)syscall(SYS_pidfd_open, pid, 0);
      int fd = (int)syscall(SYS_pidfd_getfd, pidfd, atoi(f->d_name), 0);
      if (fd < 0) continue;
      if (ncards < 16 && ioctl(fd, DRM_DROP_MASTER, 0) == 0) cards[ncards++] = fd; // it had the hold
      else close(fd);
    }
    if (fds) closedir(fds);
    if (pidfd >= 0) close(pidfd);
  }
  if (procs) closedir(procs);
}
static int take_screen(void) {
  from = active();
  if (from == SCREEN || switch_to(SCREEN, 2)) return 1;
  // Whoever has to say yes to the switch doesn't answer.
  forced = 1;
  event("the desktop's login service was stuck: took the screen without it");
  char path[16];
  snprintf(path, sizeof path, "/dev/tty%d", from);
  int fd = open(path, O_RDWR | O_NOCTTY | O_CLOEXEC);
  take_cards();
  // Say yes in its place. It finds out by itself when it wakes up, as after any switch.
  ioctl(vt, VT_ACTIVATE, SCREEN);
  nap(0.1);
  if (fd >= 0) ioctl(fd, VT_RELDISP, 1);
  int ok = switch_to(SCREEN, 2);
  if (fd >= 0) close(fd);
  return ok;
}
static void leave_screen(int back) {
  // The desktop, and the login service that tells it, wake up now. They have to notice that
  // the screen was gone before it returns, or the desktop never draws itself again.
  if (back) {
    dprintf(tty, "\n\n   \033[1;32mYour drive is back.\033[0m One moment.\n");
    nap(3);
  }
  if (forced)
    for (int i = 0; i < ncards; i++) ioctl(cards[i], DRM_SET_MASTER, 0);
  if (active() == SCREEN) switch_to(from, 5);
}

// ── What it shows ──
static struct termios cooked;
static void raw(int on) {
  struct termios t = cooked;
  if (on) t.c_lflag &= ~(tcflag_t)(ICANON | ECHO | ISIG);
  tcsetattr(tty, TCSANOW, &t);
}
static int shell_ready(void) {
  struct stat s;
  return stat(ROOT "/env/bin/zsh", &s) == 0 || lstat(ROOT "/env", &s) == 0;
}
static void draw(const char *note) {
  char s[256], word[16] = "";
  slurp("/status", s, sizeof s);
  s[strcspn(s, "\n")] = 0;
  sscanf(s, "%15s", word);
  const char *title = show                       ? "\033[1mThis is only a look: your drive is fine."
                      : !strcmp(word, "asking")    ? "\033[1;33mYour drive is back. Is it safe to go on?"
                      : !strcmp(word, "refused") ? "\033[1;31mThis drive was changed by another computer."
                                                 : "\033[1mWaiting for your drive. Your work is still in memory.";
  const char *advice = show ? "You would see this when the drive stays away. Press d to go back."
                       : !strcmp(word, "asking")
                           ? "If nothing else wrote to it: hold Caps Lock for 3 seconds."
                       : !strcmp(word, "refused")
                           ? "Going on would destroy data. Turn off and start again."
                           : "Plug it back in, in any port. Everything carries on by itself.";
  dprintf(tty, "\033[H\033[2J\033[?25l\n\n   \033[1;36mimmortal\033[0m\n\n   %s\033[0m\n   %s\n\n   \033[90m%s\033[0m\n\n", title, advice, s);
  dprintf(tty, "   \033[1;35mr\033[0m  wake the USB ports up\n   \033[1;35ml\033[0m  what happened\n");
  if (shell_ready()) dprintf(tty, "   \033[1;35ms\033[0m  a small shell, in memory\n");
  dprintf(tty, "   \033[1;35md\033[0m  back to the%s desktop\n   \033[1;35mo\033[0m  turn off\n\n   %s\n", show ? "" : " (frozen)", note);
}
static int key(double patience) { // 0 if none came
  struct pollfd p = {tty, POLLIN, 0};
  char c = 0;
  if (poll(&p, 1, (int)(patience * 1000)) > 0 && read(tty, &c, 1) == 1) return c;
  return 0;
}
static void what_happened(void) {
  static char log[1 << 17];
  char now_at[64], path[96], events[8192];
  slurp("/now", now_at, sizeof now_at);
  now_at[strcspn(now_at, "\n")] = 0;
  snprintf(path, sizeof path, "/flight/%.40s/events.txt", now_at);
  slurp(path, events, sizeof events);
  dprintf(tty, "\033[H\033[2J\n\033[1mSince it was noticed\033[0m\n%s\n\033[1mThe kernel, about USB and the drive\033[0m\n", events);
  int n = klogctl(3, log, sizeof log - 1);
  log[n < 0 ? 0 : n] = 0;
  char *lines[16];
  int k = 0;
  for (char *l = strtok(log, "\n"); l; l = strtok(NULL, "\n"))
    if ((strstr(l, " usb ") || strstr(l, "[sd") || strstr(l, "xhci")) && !strstr(l, "tag#") && !strstr(l, "SerialNumber:"))
      lines[k++ % 16] = l;
  for (int i = k > 16 ? k - 16 : 0; i < k; i++) {
    char *l = strchr(lines[i % 16], '>');
    dprintf(tty, "%.110s\n", l ? l + 1 : lines[i % 16]);
  }
  dprintf(tty, "\n   any key: back\n");
  while (!key(1) && !drive_is_back()) {}
}

// ── What it can do ──
static void wake_ports(void) { // off and on again, every port without a working device
  if (fork()) return;
  glob_t g;
  if (glob("/sys/bus/usb/devices/usb*/*-0:1.0/usb*-port*/disable", 0, NULL, &g) == 0)
    for (size_t i = 0; i < g.gl_pathc; i++) {
      char path[256], state[32];
      snprintf(path, sizeof path, "%.*sstate", (int)(strlen(g.gl_pathv[i]) - 7), g.gl_pathv[i]);
      slurp(path, state, sizeof state);
      if (!strncmp(state, "configured", 10) || !strncmp(state, "suspended", 9)) continue;
      int fd = open(g.gl_pathv[i], O_WRONLY | O_CLOEXEC);
      if (fd < 0) continue;
      if (write(fd, "1", 1) == 1) nap(0.3);
      if (write(fd, "0", 1) != 1) {}
      close(fd);
    }
  _exit(0);
}
static int password(void) { // or pulling the drive would be a way past the lock screen
  char hash[256], typed[256];
  size_t n = 0;
  slurp(HOME "/hash", hash, sizeof hash);
  hash[strcspn(hash, "\n")] = 0;
  if (hash[0] != '$') return dprintf(tty, "\n   There is no password to check, so no shell either.\n"), nap(2), 0;
  dprintf(tty, "\n   Your password: \033[?25h");
  for (;;) {
    int c = key(60);
    if (!c || c == 27 || c == 3) return 0;
    if (c == '\r' || c == '\n') break;
    if (c == 127 || c == 8) { if (n) n--; }
    else if (n < sizeof typed - 1) typed[n++] = (char)c;
  }
  typed[n] = 0;
  struct crypt_data *d = calloc(1, sizeof *d);
  char *got = d ? crypt_r(typed, hash, d) : NULL;
  int ok = got && !strcmp(got, hash);
  explicit_bzero(typed, sizeof typed);
  if (d) explicit_bzero(d, sizeof *d);
  free(d);
  if (!ok) { dprintf(tty, "\n   That isn't it.\n"); nap(2); tcflush(tty, TCIFLUSH); }
  return ok;
}
static void shell(void) {
  if (!password()) return;
  event("somebody opened the shell");
  raw(0);
  dprintf(tty, "\033[H\033[2J\033[?25h");
  pid_t child = fork();
  if (!child) {
    // Its own view: the devices and the keeper's notes, and none of the drive.
    if (unshare(CLONE_NEWNS) || mount(NULL, "/", NULL, MS_REC | MS_SLAVE, NULL)) {}
    if (mount("/dev", ROOT "/dev", NULL, MS_BIND | MS_REC, NULL) ||
        mount("/sys", ROOT "/sys", NULL, MS_BIND | MS_REC, NULL) ||
        mount("proc", ROOT "/proc", "proc", 0, NULL) ||
        mount("tmpfs", ROOT "/run", "tmpfs", 0, "size=16m") ||
        mount("tmpfs", ROOT "/tmp", "tmpfs", 0, "size=64m") ||
        mount("tmpfs", ROOT "/root", "tmpfs", 0, "size=16m,mode=700") ||
        mkdir(ROOT "/run/immortal", 0700) ||
        mount("/run/immortal", ROOT "/run/immortal", NULL, MS_BIND, NULL) || chroot(ROOT) || chdir("/root")) {
      dprintf(tty, "The shell can't start: %s\n", strerror(errno));
      nap(3);
      _exit(1);
    }
    setsid();
    ioctl(tty, TIOCSCTTY, 1);
    dup2(tty, 0); dup2(tty, 1); dup2(tty, 2);
    signal(SIGINT, SIG_DFL); signal(SIGHUP, SIG_DFL);
    char *env[] = {"HOME=/root", "USER=root", "TERM=linux", "LANG=C.UTF-8", "PATH=/env/bin", "SHELL=/env/bin/zsh",
                   "ZDOTDIR=/etc/rescue", "EDITOR=nvim", NULL};
    execve("/env/bin/zsh", (char *[]){"zsh", "-i", NULL}, env);
    _exit(127);
  }
  int told = 0;
  while (waitpid(child, NULL, WNOHANG) == 0) {
    if (!told && drive_is_back()) { // don't take it away from under somebody's hands
      dprintf(tty, "\r\n\033[1;32mYour drive is back. Type exit to return to your desktop.\033[0m\r\n");
      told = 1;
    }
    nap(0.3);
  }
  raw(1);
  tcflush(tty, TCIFLUSH);
}

int main(int argc, char **argv) {
  show = argc > 1 && !strcmp(argv[1], "show");
  int lock = open("/rescue.lock", O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) return 0; // already on the screen
  mlockall(MCL_CURRENT);
  signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN); signal(SIGPIPE, SIG_IGN); signal(SIGTTOU, SIG_IGN);
  char path[16];
  snprintf(path, sizeof path, "/dev/tty%d", SCREEN);
  vt = open("/dev/tty0", O_RDWR | O_NOCTTY | O_CLOEXEC);
  tty = open(path, O_RDWR | O_NOCTTY);
  if (vt < 0 || tty < 0 || tcgetattr(tty, &cooked)) return 1;
  if (!take_screen()) { event("the rescue screen couldn't be shown"); return 1; }
  event("the rescue screen is shown");
  raw(1);
  const char *note = "";
  double drawn = -10;
  int c = 0, off = 0;
  while (!drive_is_back()) {
    if (c || now() - drawn >= 1) { draw(note); drawn = now(); }
    c = key(0.5);
    if (c != 'o' && c) off = 0;
    if (c) note = "";
    if (c == 'r' && show) { note = "Not now: this is only a look."; continue; }
    if (c == 'r') { event("woke the USB ports up"); wake_ports(); note = "The ports go off and on again. Give it a few seconds."; }
    if (c == 'l') what_happened();
    if (c == 's' && shell_ready()) shell();
    if (c == 'd') break;
    if (c == 'o' && show) { note = "Not now: this is only a look."; continue; }
    if (c == 'o' && off) reboot(RB_POWER_OFF);
    if (c == 'o') { off = 1; note = "\033[1;33mWhat wasn't saved will be lost. Press o once more to turn off.\033[0m"; }
    waitpid(-1, NULL, WNOHANG);
  }
  raw(0);
  dprintf(tty, "\033[H\033[2J\033[?25h");
  leave_screen(drive_is_back());
  return 0;
}
