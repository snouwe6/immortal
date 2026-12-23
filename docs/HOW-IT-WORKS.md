# How it works

- [The layer](#the-layer)
- [The keeper](#the-keeper)
- [The drive drops out](#the-drive-drops-out)
- [A drive comes back](#a-drive-comes-back)
- [Was it changed?](#was-it-changed)
- [The drive's own cache](#the-drives-own-cache)
- [The rescue screen](#the-rescue-screen)
- [Keeping the system patient](#keeping-the-system-patient)
- [The alarm](#the-alarm)
- [The flight recorder](#the-flight-recorder)

## The layer

[`modules/immortal.nix`](../modules/immortal.nix) sets up `dm-multipath` in the initrd, before anything is mounted. The drive becomes `/dev/mapper/system`, and its partitions `system-part1`, `system-part2` and so on.

- `no_path_retry queue`: with no drive there, reads and writes wait, however long it takes. Programs see a slow disk, not an error.
- `flush_on_last_del never`: the layer stays when its only drive is gone.
- Only the drive with your `wwid` gets the layer. All others are left alone.
- Partitions are mounted by the layer's own name. By label or UUID, the bare drive could win the race.

`multipathd` only sets this up. It lives on the drive it would have to rescue, so it can't be relied on once that is gone.

## The keeper

[`tools/immortal.sh`](../tools/immortal.sh) is what brings the drive back. A program in memory can still freeze: if the kernel dropped a part of it, or it opens a file on the drive, it waits like everything else. So:

- Everything it needs is copied to `/run/immortal`, which is in memory: a static busybox, `dmsetup` with its libraries, and the script.
- That folder is its whole world (`chroot`). A path on the drive simply doesn't exist there.
- It uses shell built-ins and `/sys` where it can, and avoids starting programs.
- It never writes to the system log, which is on the drive. It writes to the kernel's log instead.
- It can't be swapped out, and the kernel won't pick it when memory runs out.

It looks twice a second. That is a glance at a few files in `/sys`; only every ten seconds does it ask the layer itself.

## The drive drops out

It watches the state of the USB port, `…/usb3/3-4/port/state` for example: a link from the device to its port, which belongs to the hub. The kernel prints `not attached` there. (Its documentation spells it `not-attached`; both count.)

Not being able to tell is not a pull. If the port can't be read or says something unknown, it asks the layer whether its path still works. If the layer can't be asked either, it does nothing but try again. When a whole hub is pulled, the port and the device disappear together, and that does count.

The kernel log says which of the two noticed: `noticed by the USB port` or `noticed by the layer`. Then:

1. Caps Lock goes on, and the recorder and the alarm start.
2. The layer is told that the path is dead, so nothing new goes to the old disk.
3. The layer lets go of the old disk. Otherwise the kernel keeps its name taken, and the drive would return as `sdb` instead of `sda`. This step can wait for reads and writes that were already on their way, so it runs beside the rest.

The layer is swapped without flushing and without freezing the file system (`--noflush --nolockfs`), because both would wait for the missing drive.

## A drive comes back

It looks for a disk that

- is running, and isn't the one that was pulled, which can linger for a while (each disk has its own `diskseq` number),
- has exactly the same size,
- is on a USB device with your serial number,
- and wasn't changed (below).

Then the layer gets the new disk, and everything that waited goes on.

## Was it changed?

This is the most important check. The kernel still has the file system in memory. If another computer wrote to the drive meanwhile, that picture is wrong, and carrying on would destroy data.

btrfs gives every save a number (the *generation*), kept in its superblock. The kernel counts the saves it finished itself. The keeper compares the two once at the start, and knows from then on exactly which number must be on the drive. **Even one save by another computer shows.** It reads the superblock directly, past the cache.

If the numbers don't match, it refuses, for as long as it takes. There is no switch to force it: hold the power button and start again, and btrfs reads the drive afresh.

Limits of this check:
- A drive that is only read elsewhere doesn't change, so that isn't noticed, and doesn't matter.
- It covers the root file system. A change to only the boot partition isn't seen.
- Tools that write to the raw drive without btrfs saving anything aren't seen either.

**With other file systems there is no such check**, so it asks. The same goes for btrfs if the drive was pulled before the first number was noted, moments after the start.

### How it asks

By then windows, password checks and new programs are all stuck. So Caps Lock blinks fast, the alarm sounds again, and **holding Caps Lock for three seconds** means: nothing else wrote to the drive, carry on. A short press does nothing. The answer counts for that one return: pull the drive again, and the question starts over. No answer means it keeps waiting.

A small program in memory ([`tools/immortal-ask.c`](../tools/immortal-ask.c)) asks the kernel whether that one key is down. It doesn't read what is typed, and it runs only while there is a question.

### Two that look the same

Some enclosures share a serial number. If two running drives both match, it takes neither and waits until one is unplugged.

## The drive's own cache

Many USB enclosures say "written" while the data is still in the drive's cache. Normally that is fine. Here, a pull takes the power away as well, and the file system would trust data that never arrived.

So a device rule switches that cache to write-through, for the system drive only, at startup and after each return: "written" then means written. This makes some writes slower. It also relies on the enclosure telling the truth, which can't be verified from here.

## The rescue screen

Optional: `immortal.rescue.enable`.

**What is in memory.** The screen itself is one small program without any libraries. The shell's tools and everything they need are in one compressed read-only file (squashfs) that is copied to memory a minute after the start. Only what is used gets unpacked.

**Taking the screen.** A Wayland desktop holds on to the graphics card, and a frozen one can't let go. Normally `logind` arbitrates: asked for another console, it takes the card away from the desktop, frozen or not. If `logind` is stuck as well, the rescue screen does it itself: it borrows the desktop's own handle on the card (`pidfd_getfd`), gives up its hold through that, and answers the kernel's question whether the switch is all right.

**Giving it back.** The desktop has to notice that the screen was gone, or it never draws itself again. So after the drive's return there is a pause of three seconds first.

**The password.** Only its scrambled form is kept in memory, readable by root alone, as in `/etc/shadow`. It follows when you change your password.

**What the shell sees:** the devices, `/run/immortal`, and its own tools. No file of the drive, since touching one would freeze it too.

## Keeping the system patient

systemd restarts a service that gives no sign of life for three minutes. During a long pull that would kill `logind`, and your session with it. The module turns that timer off for the services that matter: journald, logind, machined, oomd, timesyncd and udevd.

## The alarm

[`tools/immortal-beep.c`](../tools/immortal-beep.c) beeps through PipeWire. It is copied to memory with the parts of PipeWire it loads, all in one folder. It may fail or hang without holding anything up.

## The flight recorder

[`tools/immortal-recorder.c`](../tools/immortal-recorder.c) runs only while the drive is out. It is one static program that reads `/proc`: which threads are stuck, since when, and in which file or piece of code. Its report starts out in memory and is saved to `/var/log/immortal` when the drive is back.

While the drive is out, `/run/immortal/status` says how it is going, in one line: `on`, `waiting`, `asking` or `refused`, for how long, and how much memory is left. It is in memory, so a terminal that was already open can read it without any program: `echo "$(</run/immortal/status)"` in bash or zsh.

The keeper adds its own steps, each with its time: which signal noticed the pull, when the old disk was let go, every candidate and why it was taken or refused, the save number, the write cache, and the port and speed before and after. Then come the kernel's messages about USB, on the same time scale (from the kernel's own memory, since the log service is stuck during a pull too), where failed attempts to recognise the drive show up, and the number of reads and writes that were cut off. Serial numbers are left out.

**If the drive never comes back, there is no report:** it is in memory, and there is nowhere to save it.

It is there to answer the next question: what would have to be kept in memory for the desktop to stay usable?
