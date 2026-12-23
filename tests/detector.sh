# Tests for how tools/immortal.sh decides that the drive is out, against a make-believe
# /sys laid out like the real one. Needs no admin rights and touches no drive:
#   SHELL-TO-USE tests/detector.sh PATH-TO-immortal.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; bad=0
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
exit $bad
