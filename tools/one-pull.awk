# From the kernel's messages (dmesg), only those of one pull:
# from two seconds before it, but after the end of the pull before that, up to its own last line. Their times
# become seconds since the pull was noticed. last=... is that last line, took=... when
# the keeper said it, by its own clock. The kernel's messages have another clock, which can
# be a bit faster or slower; the keeper says "waiting" at 0, so both ends are known.
BEGIN { n = 0; waiting = -1 }
{ time[n] = $0; sub(/^\[ */, "", time[n]); time[n] += 0; text[n] = $0; sub(/^\[[^]]*\] /, "", text[n]) }
/ immortal: waiting / && waiting < 0 { waiting = n } # it says so again if the drive leaves before it could go on
{ n++ }
/ immortal: back on / {
  if (index($0, last)) {
    speed = 1
    if (waiting >= 0 && time[n - 1] > time[waiting]) speed = took / (time[n - 1] - time[waiting])
    if (speed < 0.9 || speed > 1.1) speed = 1 # then "waiting" was said at another moment
    for (i = 0; i < n; i++) {
      at = (time[i] - time[n - 1]) * speed + took
      if (at > -2) printf "%8.2f s  %s\n", at, text[i] # just before it can show why, long before can't
    }
    found = 1; exit
  }
  n = 0; waiting = -1
}
END { if (!found) { print "(the end of this pull isn't in the kernel's messages)"; for (i = 0; i < n; i++) print text[i] } }
