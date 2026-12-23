# Immortal: puts the system drive back under its waiting layer after a pull. The programs
# that normally notice a new disk may be on the missing one, so this runs from
# memory (/run/immortal), using shell built-ins, /sys and the few programs
# beside it. That folder is also its whole world (a chroot): a program that looks
# for a file on the drive finds nothing, instead of waiting for it forever. It never
# writes to the log, which is on the drive too (the kernel's own log is fine).
# Same idea as github.com/Indra55/replugd.
# $1: name of the layer, $2: serial number, $3: number of the btrfs partition,
# $4: where the user's sound server listens.
K=/run/immortal
load() { LC_ALL=C "$K/ld.so" --library-path "$@"; }
layer() { load "$K/lib" "$K/dmsetup" "$@"; }
say() { [ "$*" = "$said" ] || echo "<4>immortal: $*" >/dev/kmsg; said=$*; }
light() { for led in /sys/class/leds/*::capslock/brightness; do [ -w "$led" ] && echo "$1" >"$led"; done; }

# Does the layer have a disk that works? (Its status says "8:0 A", or F.) Sets $path to
# online or none, or to unknown when it can't be asked: that is no reason to act.
layer_state() {
  path=unknown
  table=$(layer table "$1") && status=$(layer status "$1") || return
  case $table in "0 "[0-9]*" multipath "*) ;; *) return ;; esac
  case $status in "0 "[0-9]*" multipath "*) ;; *) return ;; esac
  size=${table#* } size=${size%% *}
  path=none last=
  for word in $status; do
    case $last in [0-9]*:[0-9]*) [ "$word" != A ] || path=online ;; esac
    last=$word
  done
}

# The USB port knows at once that the drive is out. The disk only follows when its
# driver has cleaned up, which took 11 to 13 seconds with a real enclosure.
find_port() { # $disk's port: sets $port, empty if the kernel doesn't tell, and $usb, the device in it
  port= usb= at=$(cd -P "$disk/device" && pwd -P)
  while [ "$at" != /sys ] && [ -n "$at" ]; do
    if [ -r "$at/idVendor" ]; then
      usb=$at
      [ -r "$at/port/state" ] && port=$(cd -P "$at/port" && pwd -P)
      return
    fi
    at=${at%/*}
  done
}
unplugged() { # only when the kernel says so; not being able to tell is not a pull
  [ -n "$port" ] || return 1
  if read -r link <"$port/state"; then
    # The kernel prints a space; its documentation has a hyphen.
    [ "$link" = "not attached" ] || [ "$link" = "not-attached" ]
  else # its hub was pulled: then the port and the device are both gone
    [ ! -e "$port" ] && [ ! -e "$usb" ]
  fi
} 2>/dev/null

lingers() { # is the pulled disk still there, not yet given up by its driver?
  read -r state <"$disk/device/state" && [ "$state" = running ] &&
    read -r seq <"$disk/diskseq" && [ "$seq" = "$our_seq" ]
} 2>/dev/null

record() { # note who gets stuck, and on what; like the alarm, it holds nothing up
  [ -x "$K/immortal-recorder" ] || return
  "$K/busybox" mkdir -p "$K/flight"
  "$K/immortal-recorder" "$K/flight" &
  recorder=$!
}

find_drive() { # the disk with our serial number and size, but not the one that was pulled
  for disk in /sys/block/sd*; do
    # A pulled drive can linger, not running, beside its returned self.
    [ -r "$disk/device/state" ] && read -r state <"$disk/device/state" && [ "$state" = running ] || continue
    [ -z "$gone_seq" ] || { read -r seq <"$disk/diskseq" && [ "$seq" != "$gone_seq" ]; } || continue
    read -r sectors <"$disk/size"
    [ "$sectors" = "$size" ] || continue
    at=$(cd -P "$disk/device" && pwd -P)
    while [ "$at" != /sys ] && [ -n "$at" ]; do
      if [ -r "$at/idVendor" ]; then # the USB device itself
        read -r serial <"$at/serial"
        [ "$serial" = "$1" ] && read -r number <"$disk/dev" && return 0
        break
      fi
      at=${at%/*}
    done
  done
  return 1
}

# Has anything else written to it meanwhile? btrfs numbers its saves. The number
# on the drive is noted once; after that the kernel's count of finished saves says
# exactly what it must be. Even one save by another computer would show.
super() { # partition: sets $id and $save, read past the cache
  set -- $("$K/busybox" dd if="$1" bs=4096 skip=16 count=1 iflag=direct 2>/dev/null |
    "$K/busybox" od -An -v -tx1 -j32 -N48)
  [ $# = 48 ] || return 1
  id=$1$2$3$4-$5$6-$7$8-$9${10}-${11}${12}${13}${14}${15}${16}
  save=$((0x${48}${47}${46}${45}${44}${43}${42}${41}))
}
commits() { read -r _ done_saves <"/sys/fs/btrfs/$id/commit_stats"; }

the_disk() { # the disk under the layer
  for word in $(layer table "$1"); do
    case $word in [0-9]*:[0-9]*) disk=$(cd -P "/sys/dev/block/$word" && pwd -P) ;; esac
  done
}

note_save() { # partition number
  super "/dev/${disk##*/}$1" && commits || return 1
  before=$done_saves
  super "/dev/${disk##*/}$1" && commits && [ "$before" = "$done_saves" ] || return 1
  base=$((save - done_saves)) ours=$id
}

unchanged() { # partition number
  [ -n "$1" ] || return 0
  super "/dev/${disk##*/}$1" || return 2
  theirs=$save
  [ "$id" = "$ours" ] && commits || return 1
  expected=$((base + done_saves))
  [ "$theirs" = "$expected" ]
}

swap_table() { # layer, the disk part of its new table
  layer reload "$1" --table "0 $size multipath 1 queue_if_no_path 0 $2" &&
    layer suspend --noflush --nolockfs --noudevsync "$1" &&
    layer resume --noflush --nolockfs --noudevsync "$1"
}

now() { read -r up _ </proc/uptime; up=${up%.*}${up#*.}; } # hundredths of a second

alarm() { # "$@" as given to this script: four seconds of beeps; it can fail, or hang, without holding anything up
  [ -x "$K/beep/immortal-beep" ] || return
  PIPEWIRE_MODULE_DIR=$K/beep SPA_PLUGIN_DIR=$K/beep PIPEWIRE_CONFIG_DIR=$K/beep \
    PIPEWIRE_RUNTIME_DIR=$4 load "$K/beep" "$K/beep/immortal-beep" &
  beep=$!
}

# Waiting on a pipe nobody writes to, since `sleep` would be a program each time.
[ -p "$K/tick" ] || "$K/busybox" mkfifo "$K/tick"
exec 9<>"$K/tick"

out= ours= disk= port= usb= beep= recorder= leaving= gone_seq= our_seq= quiet=0
while :; do
  if [ -z "$out" ]; then
    read -r -t 0.5 -u 9 _
    # Mostly a glance in /sys is enough; ask the layer itself every ten seconds.
    if [ "$quiet" -gt 0 ] && ! unplugged && lingers; then # still there, not swapped under the same name
      quiet=$((quiet - 1))
      continue
    fi
    quiet=0
    if unplugged; then
      noticed="the USB port"
    else
      layer_state "$1"
      [ "$path" != unknown ] || { say "can't ask the layer how the drive is; trying again"; continue; }
      noticed="the layer"
    fi
    if [ "$noticed" = "the layer" ] && [ "$path" = online ]; then
      the_disk "$1"
      find_port
      [ -z "$3" ] || [ -n "$ours" ] || note_save "$3" || continue
      read -r our_seq <"$disk/diskseq" && quiet=20
      continue
    fi
    now
    out=$up leaving=1
    light 1
    record
    alarm "$@"
    waiting="waiting for the drive (noticed by $noticed)"
    say "$waiting"
    # Nothing new goes to the dead disk; it waits in the layer instead.
    [ -z "$disk" ] || { read -r old <"$disk/dev" && layer message "$1" 0 "fail_path $old"; } 2>/dev/null
    # Let go of it at once, or the drive can't have its name (sda) back: its driver
    # may be cleaning up until the very moment it returns. This waits for what was
    # on its way to the disk, so it runs beside us.
    : >"$K/let-go"
    { swap_table "$1" "0 0"; echo done >"$K/let-go"; } &
  else
    read -r -t 0.1 -u 9 _
    now
    light $(((up - out) / 50 % 2 == 0)) # half a second on, half off, like the beeps
  fi
  if [ -n "$leaving" ]; then
    # The pulled disk can look healthy for a while: never go back to that one. (One
    # that only failed, still plugged in, is picked up again below.)
    unplugged && gone_seq=$our_seq port=
    [ -s "$K/let-go" ] || continue
    leaving=
  elif unplugged; then
    gone_seq=$our_seq port=
  fi
  find_drive "$2" || { say "$waiting"; continue; }
  unchanged "$3"
  case $? in
    1) say "NOT reconnecting: the drive was changed elsewhere (save $theirs, expected $expected)"; continue ;;
    2) continue ;;
  esac
  for cache in "$disk"/device/scsi_disk/*/cache_type; do echo "write through" >"$cache"; done
  swap_table "$1" "1 1 service-time 0 1 1 $number 1" || continue
  now
  say "back on ${disk##*/} after $(((up - out) / 100)) s"
  [ -z "$beep" ] || kill "$beep" 2>/dev/null
  [ -z "$recorder" ] || kill "$recorder" 2>/dev/null # it writes its report now
  light 0
  out= beep= recorder= gone_seq= quiet=0
done
