# Immortal: puts the system drive back under its waiting layer after a pull. The programs
# that normally notice a new disk may be on the missing one, so this runs from
# memory (/run/immortal), using shell built-ins, /sys and the few programs
# beside it. That folder is also its whole world (a chroot): a program that looks
# for a file on the drive finds nothing, instead of waiting for it forever. It never
# writes to the log, which is on the drive too (the kernel's own log is fine).
# Same idea as github.com/Indra55/replugd.
# $1: name of the layer, $2: serial number, $3: number of the btrfs partition,
# $4: where the user's sound server listens, $5: seconds until the rescue screen, if any.
K=/run/immortal
SYS=/sys
load() { LC_ALL=C "$K/ld.so" --library-path "$@"; }
layer() { load "$K/lib" "$K/dmsetup" "$@"; }
say() { [ "$*" = "$said" ] || echo "<4>immortal: $*" >/dev/kmsg; said=$*; }
# How it is going, for whoever can still read a file. Renamed into place: never half there.
tell() {
  [ "$*" != "$told" ] || return 0
  echo "$*" >"$K/status.new" && "$K/busybox" mv -f "$K/status.new" "$K/status" && told=$*
}
memory_left() { # in MB: everything that is new has to fit in it while the drive is out
  while read -r what free _; do [ "$what" != MemAvailable: ] || { free=$((free / 1024)); return; }; done </proc/meminfo
  free=unknown
}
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

# The course of one pull, in memory: seconds since it was noticed, and what happened.
# The same line isn't written twice, since most of this runs ten times a second.
event() {
  case $events in *"|$*|"*) return ;; esac
  events="$events|$*|"
  now
  printf '%5d.%02d s  %s\n' $(((up - out) / 100)) $(((up - out) % 100)) "$*" >>"$notes/events.txt"
}
whereabouts() { # of $disk: sets $spot and $speed, for the report
  spot=${usb##*/} speed=
  [ -z "$usb" ] || read -r speed <"$usb/speed"
  spot=${spot:-unknown} speed=${speed:-unknown}
} 2>/dev/null

record() { # note who gets stuck, and on what; like the alarm, it holds nothing up
  [ -x "$K/immortal-recorder" ] || return
  "$K/immortal-recorder" "$notes" &
  recorder=$!
}

find_drive() { # the disk with our serial number and size, but not the one that was pulled
  found=
  for disk in "$SYS"/block/sd*; do
    # A pulled drive can linger, not running, beside its returned self.
    [ -r "$disk/device/state" ] && read -r state <"$disk/device/state" && [ "$state" = running ] || continue
    [ -z "$gone_seq" ] || { read -r seq <"$disk/diskseq" && [ "$seq" != "$gone_seq" ]; } || continue
    read -r sectors <"$disk/size"
    [ "$sectors" = "$size" ] || { event "${disk##*/}: another drive, its size is different"; continue; }
    at=$(cd -P "$disk/device" && pwd -P)
    while [ "$at" != /sys ] && [ -n "$at" ]; do
      if [ -r "$at/idVendor" ]; then # the USB device itself
        read -r serial <"$at/serial"
        if [ "$serial" != "$1" ]; then
          event "${disk##*/}: another drive, its serial number is different"
        elif [ -n "$found" ]; then # cheap enclosures can share a serial number
          event "${found##*/} and ${disk##*/} look the same: unplug the one that isn't yours"
          return 1
        else
          found=$disk
        fi
        break
      fi
      at=${at%/*}
    done
  done
  disk=$found
  [ -n "$disk" ] && read -r number <"$disk/dev"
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

unchanged() { # partition number; 1 is changed, 2 can't be read yet, 3 can't be known
  [ -n "$1" ] || { why="that needs btrfs"; return 3; }
  [ -n "$ours" ] || { why="it was pulled before its save number was noted"; return 3; }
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

# When it can't be known whether the drive was changed, somebody has to say so. Windows,
# passwords and new programs are all stuck by now; a key held down always works. The
# answer is for this disk only: pulled again, and the question starts over.
ask() { # "$@" as given to this script; succeeds once the answer is yes
  read -r seq <"$disk/diskseq" || return 1
  if [ "$seq" != "$asked" ]; then
    stop_asking
    asked=$seq
    event "${disk##*/} can't be checked for changes: $why. Asking"
    "$K/immortal-ask" "$K/answer" &
    asker=$!
    alarm "$@"
  fi
  say "the drive is back, but can't be checked for changes ($why). If nothing else wrote to it, hold Caps Lock for 3 seconds"
  [ -s "$K/answer" ] || return 1
  event "Caps Lock was held: somebody says it's all right"
}
stop_asking() {
  [ -z "$asker" ] || kill "$asker" 2>/dev/null
  asker= asked=
  : >"$K/answer"
}

# A screen of its own when it takes long, or when there is something to answer.
rescue() { # seconds; once for each pull
  [ -z "$rescued" ] && [ -n "$1" ] && [ -x "$K/immortal-rescue" ] || return 0
  case $state in waiting) [ $((up - out)) -ge $(($1 * 100)) ] || return 0 ;; esac
  rescued=yes
  : >"$K/rescue-events"
  "$K/immortal-rescue" &
}
rescue_events() { # what was done there, for the report
  [ -s "$K/rescue-events" ] || return 0
  while read -r line; do event "$line"; done <"$K/rescue-events"
}

# Waiting on a pipe nobody writes to, since `sleep` would be a program each time.
[ -p "$K/tick" ] || "$K/busybox" mkfifo "$K/tick"
exec 9<>"$K/tick"
"$K/busybox" mkdir -p "$K/landed"

notes= events= spot= speed= name= out= ours= disk= port= usb= beep= recorder= leaving= gone_seq= our_seq= quiet=0 told= ticked= rescued= asker= asked= state=waiting
tell "starting"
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
      whereabouts
      name=${disk##*/}
      [ -z "$3" ] || [ -n "$ours" ] || note_save "$3" || continue
      read -r our_seq <"$disk/diskseq" && quiet=20
      tell "on - the drive is in port $spot, $speed Mbit/s"
      continue
    fi
    now
    out=$up leaving=1 state=waiting events= from=$spot was=$speed old_name=$name
    light 1
    # A folder for each pull: the next one may come before this one is saved.
    notes=$K/flight/$out
    "$K/busybox" mkdir -p "$notes"
    "$K/busybox" date +%s >"$notes/began"
    echo "$out" >"$K/now"
    rescued=
    : >"$K/rescue-events"
    event "noticed by $noticed: $old_name in port $from is gone"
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
    # Half a second on, half off, like the beeps; quickly while it waits for an answer.
    if [ "$state" = asking ]; then light $(((up - out) / 10 % 2 == 0)); else light $(((up - out) / 50 % 2 == 0)); fi
  fi
  case $state in
    waiting) doing="for the drive" ;;
    asking) doing="- hold Caps Lock for 3 seconds if nothing else wrote to the drive" ;;
    refused) doing="- the drive was changed elsewhere. Hold the power button to stop" ;;
  esac
  [ "$state $(((up - out) / 100))" = "$ticked" ] || { ticked="$state $(((up - out) / 100))"; memory_left; tell "$state $doing. Out for $(((up - out) / 100)) s, $free MB of memory free"; }
  rescue "$5"
  rescue_events
  if [ -n "$leaving" ]; then
    # The pulled disk can look healthy for a while: never go back to that one. (One
    # that only failed, still plugged in, is picked up again below.)
    unplugged && gone_seq=$our_seq port=
    [ -s "$K/let-go" ] || continue
    leaving=
    event "let go of the old disk; everything waits in the layer"
  elif unplugged; then
    gone_seq=$our_seq port=
  fi
  find_drive "$2" || { state=waiting; [ -z "$asker" ] || { event "gone again before there was an answer"; stop_asking; }; say "$waiting"; continue; }
  event "${disk##*/}: the same serial number and size"
  unchanged "$3"
  case $? in
    0) event "not changed meanwhile: save $theirs, as expected" ;;
    1) state=refused
      event "REFUSED: changed elsewhere (save $theirs, expected $expected)"
      say "NOT reconnecting: the drive was changed elsewhere (save $theirs, expected $expected)"; continue ;;
    2) event "its save number can't be read yet"; continue ;;
    *) state=asking; ask "$@" || continue ;;
  esac
  for cache in "$disk"/device/scsi_disk/*/cache_type; do echo "write through" >"$cache"; done
  for cache in "$disk"/device/scsi_disk/*/cache_type; do read -r mode <"$cache" && event "write cache: $mode"; done
  swap_table "$1" "1 1 service-time 0 1 1 $number 1" || { event "the layer didn't take the disk; trying again"; continue; }
  event "the layer carries on with ${disk##*/}"
  find_port
  whereabouts
  name=${disk##*/}
  now
  took=$(((up - out) / 100)).$(((up - out) % 100 / 10))
  if [ "$from" = "$spot" ]; then moved="same port $spot"; else moved="moved from port $from to $spot"; fi
  if [ "$was" = "$speed" ]; then moved="$moved, $speed Mbit/s"; else moved="$moved, $was -> $speed Mbit/s"; fi
  back="back on $name after $took s ($moved)"
  echo "$back" >"$notes/back.txt"
  echo "out for $took s, $moved, $old_name -> $name" >"$notes/summary.txt"
  : >"$K/landed/${notes##*/}" # ready to be saved: systemd watches this folder
  say "$back"
  [ -z "$beep" ] || kill "$beep" 2>/dev/null
  [ -z "$recorder" ] || kill "$recorder" 2>/dev/null # it writes its report now
  light 0
  [ -z "$asker" ] || stop_asking
  tell "on - the drive is in port $spot, $speed Mbit/s"
  out= beep= recorder= gone_seq= quiet=0
done
