// Waits until somebody holds Caps Lock for three seconds, then writes "yes" to a file.
//   immortal-ask FILE
// For when the system drive is out and nothing else can ask: no window, no password
// check and no new program works then, but this is in memory already. Holding a key also
// shows that somebody is at the computer. It asks the kernel whether the key is down
// instead of reading what is typed, so it never sees any other key, and it works while
// a keyboard remapper keeps the keyboard to itself.
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define KEYBOARDS 256
#define HOLD 3.0

static int fds[KEYBOARDS];

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static int has(const unsigned char *bits, int key) { return bits[key / 8] >> (key % 8) & 1; }

// One may be plugged in while we wait.
static void find_keyboards(void) {
  for (int i = 0; i < KEYBOARDS; i++) {
    if (fds[i] >= 0) continue;
    char path[32];
    snprintf(path, sizeof path, "/dev/input/event%d", i);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) continue;
    unsigned char keys[KEY_MAX / 8 + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys) >= 0 && has(keys, KEY_CAPSLOCK))
      fds[i] = fd;
    else
      close(fd);
  }
}

static int held(void) {
  int down = 0;
  for (int i = 0; i < KEYBOARDS; i++) {
    if (fds[i] < 0) continue;
    unsigned char keys[KEY_MAX / 8 + 1] = {0};
    if (ioctl(fds[i], EVIOCGKEY(sizeof keys), keys) < 0) { // unplugged
      close(fds[i]);
      fds[i] = -1;
    } else if (has(keys, KEY_CAPSLOCK)) {
      down = 1;
    }
  }
  return down;
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  memset(fds, -1, sizeof fds);
  mlockall(MCL_CURRENT | MCL_FUTURE);
  double since = -1, looked = -10; // since: when it went down; -1: it was up, -2: not seen up yet
  since = -2;
  for (;;) {
    double t = now();
    if (t - looked > 1) {
      find_keyboards();
      looked = t;
    }
    if (!held())
      since = -1; // a key that is stuck, or was down before the question, is no answer
    else if (since == -1)
      since = t;
    else if (since >= 0 && t - since >= HOLD)
      break;
    nanosleep(&(struct timespec){.tv_nsec = 50 * 1000 * 1000}, NULL);
  }
  int fd = open(argv[1], O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  return fd < 0 || write(fd, "yes\n", 4) != 4;
}
