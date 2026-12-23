# Tests for how tools/immortal.sh decides that the drive is out, against a make-believe
# /sys laid out like the real one. Needs no admin rights and touches no drive:
#   SHELL-TO-USE tests/detector.sh PATH-TO-immortal.sh PATH-TO-one-pull.awk
ONE_PULL=$2; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
sed '/^# Waiting on a pipe/,$d' "$1" >"$T/parts.sh" # the functions, without the loop that uses them
. "$T/parts.sh"
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: wanted '$3', got '$2'"; bad=1; fi; }

# A drive in port 4 of a root hub: the device's folder has a link to its port, which
# belongs to the hub, and the disk is some levels below the device.
plug() {
  rm -rf "$T/sys"; hub=$T/sys/devices/usb3/3-0:1.0; dev=$T/sys/devices/usb3/3-4
  mkdir -p "$hub/usb3-port4" "$dev/3-4:1.0/host0/target0/0:0:0:0" "$T/sys/block/sda"
  echo 152d >"$dev/idVendor"; echo configured >"$hub/usb3-port4/state"
  ln -s ../3-0:1.0/usb3-port4 "$dev/port"
  ln -s "$dev/3-4:1.0/host0/target0/0:0:0:0" "$T/sys/block/sda/device"
  disk=$T/sys/block/sda; find_port
}
seen() { if unplugged; then echo out; else echo "not out"; fi; }

plug
is "finds the hub's port from the disk" "$port" "$hub/usb3-port4"
is "plugged in: not out" "$(seen)" "not out"
echo "not attached" >"$port/state"; is "the kernel's word for an empty port: out" "$(seen)" out
echo "not-attached" >"$port/state"; is "the word as its documentation spells it: out" "$(seen)" out
for word in suspended attached powered reconnecting unauthenticated default addressed; do
  echo "$word" >"$port/state"; is "$word: not out" "$(seen)" "not out"
done
echo "something new" >"$port/state"; is "a word we don't know: not out" "$(seen)" "not out"
: >"$port/state"; is "an empty answer: not out" "$(seen)" "not out"
rm "$port/state"; is "the state can't be read, the drive is still there: not out" "$(seen)" "not out"
plug; rm -r "$hub"; is "only the port's folder is gone: not out" "$(seen)" "not out"
plug; rm -r "$hub" "$dev"; is "the port and the drive are both gone (its hub was pulled): out" "$(seen)" out
plug; rm "$dev/port"; find_port; is "a kernel that doesn't tell: no port, not out" "$port $(seen)" " not out"

# What the layer says. `layer` stands in for dmsetup.
table="0 1000 multipath 1 queue_if_no_path 0 1 1 service-time 0 1 1 8:0 1"
answer() { layer() { case $1 in table) [ "$t" = fail ] && return 1; echo "$t" ;; status) [ "$s" = fail ] && return 1; echo "$s" ;; esac; }; t=$1 s=$2; layer_state system; echo "$path"; }
is "a working path" "$(answer "$table" "0 1000 multipath 2 0 0 0 1 1 A 0 1 2 8:0 A 0 0 1")" online
is "a failed path" "$(answer "$table" "0 1000 multipath 2 0 1 0 1 1 E 0 1 2 8:0 F 1 0 1")" none
is "no path at all" "$(answer "0 1000 multipath 1 queue_if_no_path 0 0 0" "0 1000 multipath 2 0 1 0 0 0")" none
is "the table can't be read" "$(answer fail "0 1000 multipath 2 0 0 0 1 1 A 0 1 2 8:0 A 0 0 1")" unknown
is "the status can't be read" "$(answer "$table" fail)" unknown
is "an empty status" "$(answer "$table" "")" unknown
is "a table that makes no sense" "$(answer "nonsense" "0 1000 multipath 2 0 0 0 1 1 A 0 1 2 8:0 A 0 0 1")" unknown
is "a status that makes no sense" "$(answer "$table" "device-mapper: something went wrong")" unknown

# The course of a pull, for the report.
notes=$T; events=; now() { up=12345; }; out=12000
event "one thing"; event "another"; event "one thing"
is "each event once, with its time" "$(cat "$T/events.txt")" "    3.45 s  one thing
    3.45 s  another"
plug; echo 480 >"$usb/speed"; whereabouts; is "where the drive is, and how fast" "$spot $speed" "3-4 480"
usb=; whereabouts; is "a drive whose port isn't known" "$spot $speed" "unknown unknown"

# Finding the drive again, among the others.
SYS=$T/sys
add() { # name, serial, size, diskseq: a disk on a USB port of its own
  at=$T/sys/devices/usb$1/$1-1; mkdir -p "$at/if/host/target/$1" "$T/sys/block/$1"
  echo 152d >"$at/idVendor"; echo "$2" >"$at/serial"; echo running >"$at/if/host/target/$1/state"
  ln -s "$at/if/host/target/$1" "$T/sys/block/$1/device"
  echo "$3" >"$T/sys/block/$1/size"; echo "$4" >"$T/sys/block/$1/diskseq"; echo 8:0 >"$T/sys/block/$1/dev"
}
search() { if find_drive OURS; then echo "${disk##*/}"; else echo none; fi; }
size=1000 gone_seq=5 events=
rm -rf "$T/sys"; add sda OTHER 1000 7; add sdb OURS 1000 8; is "our drive beside another" "$(search)" sdb
rm -rf "$T/sys"; add sda OURS 1000 5; is "the pulled drive that lingers: not taken" "$(search)" none
rm -rf "$T/sys"; add sda OURS 1000 5; add sdb OURS 1000 8; is "it lingers beside its returned self" "$(search)" sdb
rm -rf "$T/sys"; add sda OURS 2000 8; is "the same serial number, another size" "$(search)" none
rm -rf "$T/sys"; add sda OURS 1000 7; add sdb OURS 1000 8; is "two that look the same: neither" "$(search)" none
is "and the report says why" "$(grep -c "look the same" "$T/events.txt")" 1

# May it carry on by itself?
super() { [ "$drive" != unreadable ] && id=${drive%:*} save=${drive#*:}; }; commits() { done_saves=10; }
verdict() { ours=$1 base=100 drive=$2; unchanged "$3"; case $? in 0) echo same ;; 1) echo changed ;; 2) echo "try again" ;; 3) echo ask ;; esac; }
is "btrfs, the same save" "$(verdict A A:110 2)" same
is "btrfs, one save more" "$(verdict A A:111 2)" changed
is "btrfs, another file system" "$(verdict A B:110 2)" changed
is "btrfs, not readable yet" "$(verdict A unreadable 2)" "try again"
is "btrfs, pulled before its number was noted: ask" "$(verdict "" A:110 2)" ask
is "not btrfs: ask" "$(verdict "" A:110 "")" ask

# Pulls that follow each other closely: each report has only its own messages.
cat >"$T/kernel" <<'LOG'
[    1.000000] kernel: usb 2-1: something from long before
[   10.500000] kernel: usb 2-1: USB disconnect
[   10.600000] immortal: waiting for the drive
[   12.000000] immortal: back on sda after 1.4 s (same port 2-1, 480 Mbit/s)
[   12.900000] kernel: usb 2-1: USB disconnect
[   13.000000] immortal: waiting for the drive
[   15.700000] immortal: back on sda after 2.7 s (moved from port 2-1 to 2-3, 480 Mbit/s)
[   16.000000] kernel: usb 2-3: USB disconnect
LOG
one() { awk -v last="$1" -v took="$2" -f "$ONE_PULL" "$T/kernel" | awk '{ printf "%s ", $1 }'; }
is "the first of two close pulls" "$(one "back on sda after 1.4 s (same port 2-1, 480 Mbit/s)" 1.4)" "-0.10 0.00 1.40 "
is "the second of two close pulls" "$(one "back on sda after 2.7 s (moved from port 2-1 to 2-3, 480 Mbit/s)" 2.7)" "-0.10 0.00 2.70 "
sed -i 's/^\[   15.700000\]/[   15.500000]/' "$T/kernel" # by the kernel's clock it took less
is "two clocks that don't run equally fast" "$(one "back on sda after 2.7 s (moved from port 2-1 to 2-3, 480 Mbit/s)" 2.7)" "-0.11 0.00 2.70 "
sed -i 's/^\[   16.000000.*/[   15.000000] immortal: waiting for the drive/' "$T/kernel"; sort -o "$T/kernel" "$T/kernel"
is "gone again before it could go on: counts from the first time" "$(one "back on sda after 2.7 s (moved from port 2-1 to 2-3, 480 Mbit/s)" 2.7)" "-0.11 0.00 2.16 2.70 "
is "a pull whose end is missing says so" "$(one "back on sdb after 9.9 s" 9.9)" "(the "
exit $bad
