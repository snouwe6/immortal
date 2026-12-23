# What was tested

## In a virtual machine

The test in [`tests/immortal.nix`](../tests/immortal.nix) builds a complete NixOS on a virtual USB drive, with a FAT boot partition and btrfs. A program writes blocks of random data all the time and notes a checksum of each. Then:

| Test | What must happen |
|---|---|
| Somebody else's USB drive is there from the start | It gets no layer |
| Pulled for 6 seconds, and for 45 | Nothing is written while it is out, Caps Lock blinks, writing goes on after |
| New programs after a pull | They start |
| Noticing the pull | Within a second |
| The recorder | Names the program that was writing |
| The name | The drive is `sda` again |
| Six pulls in a row, seconds apart | It carries on |
| A stranger's drive of the same size, while waiting | It is ignored |
| At the end | Every block matches its checksum; `btrfs scrub` and the kernel log show no errors |
| A drive with a changed btrfs generation | It is refused |

The run before publishing, on 23 December 2026: everything passed. The two pulls that were timed were noticed after 0.5 and 0.1 seconds, nothing was written while the drive was out, and all 179 blocks were intact afterwards. An earlier version was also left without its drive for 4 minutes, and carried on.

## On a real laptop

One laptop, with an SSD in a USB enclosure (uas, 480 Mbit/s):

- **Five real pulls.** The system carried on each time. Before this existed, the same thing crashed it.
- The first took about 6 seconds: the drive was back in use half a second after Linux saw it.
- With the first version it took **11 to 13 seconds** before the pull was noticed. That is why it now watches the port.
- The last two were recorded in detail, at **7.4 and 2.2 seconds**. The recorder named a chat program waiting for its cache, and a scheduler service waiting for its own code.

## Not tested

- A real pull of more than a few seconds with the current version. In two of the five the drive came back as `sdb` instead of `sda`, which did no harm. That was changed afterwards; the last change is only confirmed in the virtual machine.
- Other enclosures, hubs and USB controllers. A virtual drive disappears cleanly; a real one can take its time.
- An enclosure that loses writes it had confirmed.
- Suspend, hibernation, LUKS, LVM, and swap on the drive.
- Weeks of use.
