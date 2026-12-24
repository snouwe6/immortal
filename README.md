# immortal

**NixOS on a USB drive that survives being unplugged.** Pull the system drive out of a running computer, and it waits instead of crashing. Plug the same drive back in, and it carries on where it was, with the same programs and windows open.

> [!WARNING]
> **This sits between your system and its drive. Read this part before you try it.**
>
> - **Make a backup first**, on another drive.
> - **It has been used on one laptop.** There it survived ten real pulls, the longest on record 8.5 seconds. One pull did end in a restart, for reasons that aren't known: the drive never came back into use, and that time left no report. Longer pulls (45 seconds) are only tested in a virtual machine.
> - **Made for accidents.** You can also [move the drive to another port](#moving-the-drive-to-another-port), but shutting down first is still the safest way.
> - **Never use the drive in another computer while this one waits for it.** With btrfs that is noticed and refused. **With any other file system it can't be noticed.** Then it asks you first, and a wrong yes could destroy your data.
> - **If the computer loses power while it waits**, everything that wasn't saved is lost, as with any power cut.
> - **Keep a way back**: a boot entry without it. [How](#a-way-back)

## Why

A system on a USB drive has one weak spot: the plug. If it slips out for half a second, Linux declares the disk dead. The file system turns read-only or fails, programs crash one after the other, and only a hard reset helps. The drive coming back doesn't change that, because it comes back as a *new* disk.

## What you notice

| | |
|---|---|
| The drive drops out | Caps Lock starts blinking, and you hear four seconds of beeps |
| While it is out | Programs already in memory can go on. Whatever needs the drive freezes, often the desktop too |
| It takes longer than 20 seconds (if you switch this on) | [A screen of its own](#the-rescue-screen) takes the place of the frozen desktop, with a small shell that is in memory |
| The same drive returns | Everything carries on, and the light stops |
| Another drive is plugged in | It is ignored |
| Your drive was changed elsewhere (btrfs) | It is refused, and the light keeps blinking: hold the power button |
| It can't tell whether the drive was changed (not btrfs, or pulled in the first moments) | **It asks:** Caps Lock blinks fast. Hold it for 3 seconds if nothing else wrote to the drive |
| Two drives look exactly like yours | Neither is taken, until you unplug one |

## How it works, in short

1. **A waiting layer.** The system isn't mounted from the drive itself but from `dm-multipath`, a part of Linux made for servers with several cables to one disk. If all paths are gone, it can hold every read and write until one returns. Here there is only one path: your USB cable.
2. **A keeper in memory.** The programs that normally notice a new disk may be on the missing one. So a small script with the few tools it needs lives in RAM, and sees nothing of the drive.
3. **Noticing at once.** It watches the USB port, not the disk. On a real enclosure the disk took 11 to 13 seconds to be declared gone; the port knows immediately.
4. **Checking who returns.** Same serial number, same size, and on btrfs also: exactly the number of saves this computer made. One more, and somebody else wrote to it. Without btrfs it asks you instead.
5. **A flight recorder.** It notes which programs got stuck on what, so you can see why your desktop froze.

[docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md) has the details, and [docs/TESTING.md](docs/TESTING.md) what was tested and what wasn't.

## What you need

- **NixOS**, x86_64, with the systemd initrd (the default in current unstable), and a recent kernel.
- **The system on a USB drive that shows up as `/dev/sdX`**, with a serial number of its own.
- **btrfs** for the root file system, if you want the check for changes. Strongly recommended. With anything else you have to answer every time.
- **PipeWire**, for the beeps only.

Not tried: LUKS, LVM, RAID, swap on the drive, suspend and hibernation, and more than one system drive.

## Install

**1. Find your drive's ids.** Replace `sdX` with your system drive (`lsblk` shows which one that is):

```console
$ udevadm info /dev/sdX | sed -n 's/^E: ID_SERIAL=//p'                             # wwid
$ udevadm info -a /dev/sdX | sed -n 's/.*ATTRS{serial}=="\(.*\)"/\1/p' | head -1   # serial
$ lsblk -o NAME,FSTYPE,MOUNTPOINTS /dev/sdX                                       # partition numbers
```

Some cheap enclosures all have the same serial number, such as `0123456789AB`. The size and the btrfs check still help then, and with two that look the same it takes neither, but be extra careful.

**2. Add it to your flake:**

```nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.immortal.url = "github:snouwe6/immortal";

  outputs = { nixpkgs, immortal, ... }: {
    nixosConfigurations.my-computer = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        immortal.nixosModules.default
        ({ lib, ... }: {
          immortal = {
            enable = true;
            wwid = "Maker_Model_0123456789AB-0:0";
            serial = "0123456789AB";
            beepFor = 1000;       # your user number (`id -u`); leave it out for silence
            partitions = {        # every mount point on this drive, and its partition
              "/" = 2;
              "/home" = 2;
              "/nix" = 2;
              "/boot" = 1;
            };
          };
          # The way back: the same system on the plain drive, as its own boot entry.
          specialisation.plain-drive.configuration.immortal.enable = lib.mkForce false;
        })
      ];
    };
  };
}
```

List **every** mount point that is on this drive. One that is left out may find the drive already taken by the layer.

**3. Rebuild with `nixos-rebuild boot` and restart.** The layer goes under the system at startup, so it can't be switched on while running.

**4. Check it:**

```console
$ findmnt /              # should say /dev/mapper/system-part…
$ immortal               # should say it is on
$ immortal beep          # hear the alarm without pulling anything
```

### A way back

If the system doesn't start, choose the `plain-drive` entry in the boot menu. Then set `immortal.enable = false`, rebuild and restart. Nothing on the drive itself is changed: no partition, no label, no file system.

### Options

| Option | Default | Meaning |
|---|---|---|
| `immortal.enable` | `false` | |
| `immortal.wwid` | | The drive's id |
| `immortal.serial` | | The serial number of the USB device |
| `immortal.partitions` | | Mount points, and the partition of each |
| `immortal.beepFor` | `null` | Number of the user through whose speakers it beeps |
| `immortal.sound` | `pkgs.pipewire` | PipeWire; set it if your desktop runs another version |
| `immortal.package` | `pkgs.multipath-tools` | |
| `immortal.rescue.enable` | `false` | [The rescue screen](#the-rescue-screen) |
| `immortal.rescue.user` | | Whose password opens its shell |
| `immortal.rescue.after` | `20` | Seconds until it shows |
| `immortal.rescue.packages` | zsh, Neovim, btop, ssh and more | What the shell has |
| `immortal.rescue.maxSize` | `500` | The most that may be, in MB, unpacked |

## Moving the drive to another port

```console
$ immortal move            # saves everything to the drive, then tells you to go ahead
```

Then move the cable. Caps Lock blinks until the drive is back, and the desktop may freeze meanwhile. Don't wait long: everything new has to fit in memory. Afterwards, `immortal history` says how it went:

```
2026-12-23 15:53:09  out for 6.2 s, moved from port 3-4 to 3-2, 480 Mbit/s, sda -> sda
```

If the speed changed, it says so: `480 -> 10000 Mbit/s`. That is also a quick way to see whether a port or cable is a fast one.

## Changing partitions

**Don't resize partitions of this drive with GNOME Disks while Immortal is on.** It makes the file system smaller first and then fails at the partition, with `Invalid partition path given: '/dev/dm-4'`. Nothing is lost, but the space in between belongs to nobody. The cause is a bug in libblockdev, which reads the partition's number from the device's name; behind the waiting layer that name is `dm-4` instead of `sda4`. Other changes to partitions there, such as deleting, probably fail too.

Without Immortal the drive has its usual names. For a partition that isn't in use, start the `plain-drive` entry and change it there; for the system's own, start another system from a USB stick. Mount points in `immortal.partitions` go by number, so adjust them if the numbers change.

## The rescue screen

```nix
immortal.rescue = {
  enable = true;
  user = "you";   # whose password opens the shell
};
```

If the drive stays away for 20 seconds, or there is something to answer, the frozen desktop makes way for this:

```
   Waiting for your drive. Your work is still in memory.
   Plug it back in, in any port. Everything carries on by itself.

   r  wake the USB ports up
   l  what happened
   s  a small shell, in memory
   d  back to the (frozen) desktop
   o  turn off
```

When the drive is back, so is your desktop, with everything still open. If you are in the shell, it tells you and waits until you leave.

The shell has zsh, Neovim, btop, ssh, and tools for drives, USB and the network: 237 MB, compressed to 77 MB of memory. Choose your own with `immortal.rescue.packages`; `maxSize` (500 MB, unpacked) keeps it from growing unnoticed. It asks for your password, or pulling the drive would be a way past your lock screen. **It has all rights**, so `user` should be somebody who has them anyway.

`immortal screen` shows it without unplugging anything.

## The `immortal` command

```console
$ immortal                 # how is it going, and what happened lately
$ immortal history         # one line for each pull
$ immortal report          # everything about the last pull: each step, the kernel's messages, who had to wait
$ immortal move            # before moving the cable on purpose
$ immortal reports         # all of them; the last 20 are kept
$ immortal screen          # a look at the rescue screen, with the drive in place
```

The reports are in `/var/log/immortal`. They name programs and the files those were waiting for, so read one before you share it. Nothing is sent anywhere.

## Tests

```console
$ nix flake check -L
```

`detector` checks how it decides that the drive is out, against a make-believe `/sys`. `immortal` starts a whole system from a virtual USB drive and pulls it out while a program is writing: for 6 and 45 seconds, six times in a row, with a stranger's drive in its place, and finally with a drive that was changed meanwhile. `ask` does it on ext4, where it has to ask first, and `rescue` with a frozen desktop on the screen.

## Where the idea comes from

- [**replugd**](https://github.com/Indra55/replugd) does the same for Arch Linux, in Rust, and came first. Immortal follows the same idea; the code is its own.
- `dm-multipath` and [multipath-tools](https://github.com/opensvc/multipath-tools) do the holding.

The [timeline](docs/TIMELINE.md) tells how it came to be, and the [roadmap](docs/ROADMAP.md) what comes next. Its sister project is [ram-tender](https://github.com/snouwe6/ram-tender), which makes the same slow USB drive feel fast.

## Licence

[MIT](LICENSE). As it says there: no warranty. Make that backup.
