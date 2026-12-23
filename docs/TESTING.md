# What was tested

## Deciding that the drive is out

[`tests/detector.sh`](../tests/detector.sh) runs the keeper's own functions against a make-believe `/sys`, and sorts the kernel's messages by pull: 45 checks. It also looks for the drive among others: a stranger, the pulled one that lingers, two that look the same. Only a confirmed empty port, or a hub that is gone with the drive, counts as a pull. Suspended, unknown, empty or unreadable does not. The same goes for the layer: a question it doesn't answer is "unknown", not "gone".

## In a virtual machine

The test in [`tests/immortal.nix`](../tests/immortal.nix) builds a complete NixOS on a virtual USB drive, with a FAT boot partition and btrfs. A program writes blocks of random data all the time and notes a checksum of each. Then:

| Test | What must happen |
|---|---|
| Somebody else's USB drive is there from the start | It gets no layer |
| Pulled for 6 seconds, and for 45 | Nothing is written while it is out, Caps Lock blinks, writing goes on after |
| New programs after a pull | They start |
| Noticing the pull | Within a second, and by the USB port |
| The recorder | Names the program that was writing |
| The reports | One for each pull, saved right after it, with only its own messages, the right times, the ports and the speeds |
| The name | The drive is `sda` again |
| Six pulls in a row, seconds apart | It carries on |
| A stranger's drive of the same size, while waiting | It is ignored |
| At the end | Every block matches its checksum; `btrfs scrub` and the kernel log show no errors |
| A drive with a changed btrfs generation | It is refused |
| The write cache | Switched to write-through for the system drive; the other drive keeps its own |

[`tests/immortal-ask.nix`](../tests/immortal-ask.nix) runs the same system on **ext4**, where changes can't be seen:

| Test | What must happen |
|---|---|
| The drive returns and nobody answers | Nothing is written |
| Caps Lock for one second | That is no answer |
| Pulled again while it asks | The question starts over |
| Caps Lock held while there is no drive | It counts for nothing |
| Caps Lock held for longer than three seconds | It carries on, and every block matches its checksum |

The last run, on 23 December 2026, after it learned to ask: everything passed. The two pulls that were timed were noticed by the USB port after 0.42 and 0.43 seconds, nothing was written while the drive was out, and all 175 blocks (108 on ext4) were intact afterwards. Runs before that: 0.04 to 0.5 seconds. An earlier version was also left without its drive for 4 minutes, and carried on.

[`tests/immortal-rescue.nix`](../tests/immortal-rescue.nix) has a real Wayland compositor on the screen, started through `logind`, and reads the screen like a person would:

| Test | What must happen |
|---|---|
| `immortal screen` with the drive in place | It shows, and the desktop returns after `d` |
| Pulled, with the desktop frozen | The rescue screen takes over |
| A wrong password, then the right one | No shell, then a shell |
| Neovim, `lsusb` and more, without the drive | They work, and `/home` isn't there |
| The drive returns | The shell says so, and after `exit` the desktop is back |
| Pulled with `logind` frozen as well | The rescue screen takes over all the same, and leaves by itself |
| A pull of two seconds | It never shows |
| A changed password | The new one counts |

## On a real laptop

One laptop, with an SSD in a USB enclosure (uas, 480 Mbit/s):

- **Ten real pulls that worked**, eight of them with versions from before the detector was made stricter. The last two were a loose contact, 0.3 and 0.5 seconds. Before this existed, the same thing crashed the system.
- **One that didn't**, on 23 December 2026: after a pull with a failing cable the drive never came back into use, and the laptop had to be restarted. There is no report of it, so the cause isn't known. Afterwards every file matched its checksum (`btrfs scrub`).
- The first took about 6 seconds: the drive was back in use half a second after Linux saw it.
- With the first version it took **11 to 13 seconds** before the pull was noticed. That is why it now watches the port.
- Five were recorded in detail: **7.4, 2.2, 8.5, 6.2 and 7.6 seconds**. The recorder named a chat program waiting for its cache, and a scheduler service waiting for its own code.
- **8.5 seconds, by accident, in the middle of a backup.** The kernel needed several tries to recognise the drive. The backup went on with the file it was reading.
- **6.2 seconds, on purpose, to another port** (3-4 to 3-2). Noticed after 0.06 seconds, back as `sda`, no btrfs errors.
- **7.6 seconds, during a backup again**, in the same port. The kernel reported USB transfer errors just before (`status -71`). Afterwards the finished backup was compared with the laptop by checksum: only files that had been changed since were different.

## Not tested

- The stricter detector noticing a real pull by the USB port. The two dropouts since were so short that the port was in use again already, and the layer told instead.
- The rescue screen during a real pull.
- A real pull of more than 10 seconds. Early on, the drive came back as `sdb` instead of `sda` twice, which did no harm; since the last change to that, it was `sda` both times.
- Other enclosures, hubs and USB controllers. A virtual drive disappears cleanly; a real one can take its time.
- An enclosure that loses writes it had confirmed.
- Suspend, hibernation, LUKS, LVM, and swap on the drive.
- Weeks of use.
