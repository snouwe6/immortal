// The flight recorder: while the system drive is out, notes which programs get
// stuck, when, and on what. Started by immortal.sh, from memory, and stopped
// with SIGTERM when the drive is back; then it writes its report and exits.
//   immortal-recorder FOLDER   (writes FOLDER/report.txt)
// It never touches the drive: only /proc, and FOLDER, which is in memory too.
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { MAX = 3000, LOOKERS = 6 };

struct stuck {
  int tid, pid, kernel, open, seen;
  double from, to;
  char thread[32], program[32], where[64], doing[24], what[200], stack[700];
};
static struct stuck *all; // shared with the lookers
static int count, lost;
static volatile sig_atomic_t back;
static void on_term(int s) { (void)s; back = 1; }

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_BOOTTIME, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static int slurp(const char *path, char *to, size_t size) {
  int f = open(path, O_RDONLY | O_CLOEXEC);
  if (f < 0) return to[0] = 0, -1;
  ssize_t n = read(f, to, size - 1);
  close(f);
  to[n > 0 ? n : 0] = 0;
  return n;
}

static const char *name_of(long call) {
  switch (call) {
  case 0: case 17: case 19: return "reading";
  case 1: case 18: case 20: return "writing";
  case 74: case 75: case 162: case 306: return "saving";
  case 217: return "listing";
  case 2: case 257: return "opening";
  case 4: case 6: case 21: case 89: case 262: case 267: case 332: case 439: return "looking up";
  case 59: case 322: return "starting";
  case 82: case 264: case 316: case 87: case 263: return "renaming or deleting";
  default: return "in a system call";
  }
}

// Looking into a stuck program can get stuck as well (its memory map may be
// locked), so a child does it: at worst that child waits, not the recorder.
static void look(struct stuck *s) {
  char path[64], line[512];
  long call = -1;
  unsigned long a[6] = {0}, sp, pc = 0;
  snprintf(path, sizeof path, "/proc/%d/syscall", s->tid);
  if (slurp(path, line, sizeof line) <= 0 || line[0] == 'r') return;
  if (line[0] == '-') sscanf(line, "%ld %lx %lx", &call, &sp, &pc);
  else sscanf(line, "%ld %lx %lx %lx %lx %lx %lx %lx %lx", &call, a, a + 1, a + 2, a + 3, a + 4, a + 5, &sp, &pc);
  if (call >= 0) {
    snprintf(s->doing, sizeof s->doing, "%s", name_of(call));
    int by_fd = call == 0 || call == 1 || (call >= 17 && call <= 20) || call == 74 || call == 75 || call == 217;
    int first = call == 2 || call == 4 || call == 6 || call == 21 || call == 59 || call == 82 || call == 87 || call == 89;
    int second = call == 257 || (call >= 262 && call <= 264) || call == 267 || call == 316 || call == 322 || call == 332 || call == 439;
    if (by_fd) {
      char target[200];
      snprintf(path, sizeof path, "/proc/%d/fd/%d", s->tid, (int)a[0]);
      ssize_t n = readlink(path, target, sizeof target - 1);
      if (n > 0) target[n] = 0, memcpy(s->what, target, n + 1);
    } else if (first || second) {
      char text[200] = "";
      struct iovec to = {text, sizeof text - 1}, from = {(void *)a[second], sizeof text - 1};
      // A path near the end of a page: take what is there.
      unsigned long room = 4096 - (a[second] & 4095);
      if (from.iov_len > room) from.iov_len = room;
      if (process_vm_readv(s->pid, &to, 1, &from, 1, 0) > 0) snprintf(s->what, sizeof s->what, "%s", text);
    }
    return;
  }
  // Not in a system call: it needed a part of itself, or of a file it has mapped.
  snprintf(s->doing, sizeof s->doing, "loading");
  snprintf(path, sizeof path, "/proc/%d/maps", s->pid);
  FILE *f = fopen(path, "re");
  if (!f) return;
  while (fgets(line, sizeof line, f)) {
    unsigned long from, to;
    int at = 0;
    if (sscanf(line, "%lx-%lx %*s %*s %*s %*s %n", &from, &to, &at) >= 2 && pc >= from && pc < to) {
      line[strcspn(line, "\n")] = 0;
      if (at && line[at]) snprintf(s->what, sizeof s->what, "code around %.180s", line + at);
      break;
    }
  }
  fclose(f);
}

static void examine(struct stuck *s) {
  char path[64];
  static int lookers;
  snprintf(path, sizeof path, "/proc/%d/wchan", s->tid);
  slurp(path, s->where, sizeof s->where);
  snprintf(path, sizeof path, "/proc/%d/stack", s->tid);
  slurp(path, s->stack, sizeof s->stack);
  if (s->kernel) return;
  while (lookers > 0 && waitpid(-1, NULL, WNOHANG) > 0) lookers--;
  if (lookers >= LOOKERS) return;
  pid_t child = fork();
  if (child == 0) {
    signal(SIGTERM, SIG_DFL);
    look(s);
    _exit(0);
  }
  if (child > 0) lookers++;
}

static struct stuck *find(int tid) {
  for (int i = count - 1; i >= 0; i--)
    if (all[i].tid == tid && all[i].open) return &all[i];
  return NULL;
}

static void check(int pid, int tid, double t) {
  char path[64], line[512];
  snprintf(path, sizeof path, "/proc/%d/task/%d/stat", pid, tid);
  if (slurp(path, line, sizeof line) <= 0) return;
  char *start = strchr(line, '('), *end = strrchr(line, ')');
  if (!start || !end || end[1] != ' ') return;
  int waiting = end[2] == 'D';
  struct stuck *s = find(tid);
  if (!waiting) return; // the sweep closes what it no longer sees
  if (s) {
    s->to = t;
    if (++s->seen == 2) examine(s); // once could be a coincidence
    return;
  }
  if (count == MAX) { lost++; return; }
  s = &all[count];
  memset(s, 0, sizeof *s);
  s->tid = tid, s->pid = pid, s->from = s->to = t, s->open = s->seen = 1;
  *end = 0;
  snprintf(s->thread, sizeof s->thread, "%s", start + 1);
  s->kernel = pid == 2 || strncmp(end + 4, "2 ", 2) == 0; // child of kthreadd
  snprintf(path, sizeof path, "/proc/%d/comm", pid);
  slurp(path, s->program, sizeof s->program);
  s->program[strcspn(s->program, "\n")] = 0;
  count++;
}

static void sweep(double t) {
  DIR *procs = opendir("/proc");
  if (!procs) return;
  for (struct dirent *p; (p = readdir(procs));) {
    if (!isdigit((unsigned char)p->d_name[0])) continue;
    int pid = atoi(p->d_name);
    if (pid == getpid()) continue;
    char path[64];
    snprintf(path, sizeof path, "/proc/%d/task", pid);
    DIR *tasks = opendir(path);
    if (!tasks) continue;
    for (struct dirent *k; (k = readdir(tasks));)
      if (isdigit((unsigned char)k->d_name[0])) check(pid, atoi(k->d_name), t);
    closedir(tasks);
  }
  closedir(procs);
  int kept = 0;
  for (int i = 0; i < count; i++) {
    if (all[i].open && all[i].to < t) all[i].open = 0;
    // Forget what was only seen once: every disk read looks like that.
    // (Not while a looker may still write to a later entry: only drop at the end.)
    if (i >= kept) kept = all[i].open || all[i].seen > 1 ? i + 1 : kept;
  }
  count = kept;
}

static void report(const char *folder, double start, double returned) {
  char tmp[300], path[300];
  snprintf(tmp, sizeof tmp, "%s/report.%d", folder, getpid());
  snprintf(path, sizeof path, "%s/report.txt", folder);
  FILE *f = fopen(tmp, "we");
  if (!f) return;
  time_t began = time(NULL) - (time_t)(now() - start);
  fprintf(f, "Drive out from @%lld, for %.1f s (times below count from when it was noticed)\n\n", (long long)began, returned - start);
  fprintf(f, "%8s  %8s  %-16s %-16s %s\n", "stuck at", "for", "program", "thread", "on");
  int shown = 0;
  for (int i = 0; i < count; i++) { // already in order of time
    struct stuck *s = &all[i];
    if (s->seen < 2 || s->kernel) continue;
    shown++;
    fprintf(f, "%6.1f s  %6.1f s%c %-16s %-16s %s %s%s%s%s\n", s->from - start, s->to - s->from, s->open ? '+' : ' ',
            s->program, s->thread, s->doing[0] ? s->doing : "waiting", s->what, s->what[0] ? "" : "(",
            s->what[0] ? "" : s->where, s->what[0] ? "" : ")");
  }
  if (!shown) fprintf(f, "Nothing got stuck.\n");
  if (lost) fprintf(f, "%d more did not fit.\n", lost);
  fprintf(f, "\n+ still stuck when the recorder stopped\n\nThe kernel's own threads:\n");
  for (int i = 0; i < count; i++)
    if (all[i].kernel && all[i].seen > 1)
      fprintf(f, "%6.1f s  %6.1f s  %-24s %s\n", all[i].from - start, all[i].to - all[i].from, all[i].thread, all[i].where);
  fprintf(f, "\nWhere in the kernel each one waited:\n");
  for (int i = 0; i < count; i++)
    if (all[i].seen > 1 && !all[i].kernel) fprintf(f, "\n%s/%s (%d)\n%s", all[i].program, all[i].thread, all[i].tid, all[i].stack);
  fclose(f);
  rename(tmp, path);
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  all = mmap(NULL, MAX * sizeof *all, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  if (all == MAP_FAILED) return 1;
  struct sigaction act = {.sa_handler = on_term};
  sigaction(SIGTERM, &act, NULL);
  mlockall(MCL_CURRENT);
  double start = now(), returned = 0;
  for (;;) {
    double t = now();
    sweep(t);
    if (back && !returned) returned = t;
    if (returned && t - returned > 2) break; // long enough to see them wake up
    // Closely at first, when the order matters; then easy on the battery.
    double pause = returned || t - start < 20 ? 0.15 : 1;
    struct timespec nap = {(time_t)pause, (long)((pause - (time_t)pause) * 1e9)};
    nanosleep(&nap, NULL);
  }
  report(argv[1], start, returned);
  return 0;
}
