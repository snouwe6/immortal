# Immortal on Arch Linux

The same keeper as the NixOS module, set up by one word on the kernel line, so the same system can
start with it and without it:

| Kernel line | |
|---|---|
| `immortal=ID root=/dev/mapper/system-partN dont_del_part_nodes` | waits when the drive is pulled out |
| `root=LABEL=... nompath` | the plain drive: **the way back** |

`ID` is `udevadm info /dev/sdX | sed -n 's/^E: ID_SERIAL=//p'`, and `N` the partition with the system.

1. `sudo arch/install.sh` (needs `gcc`, `busybox`, `multipath-tools`; `pipewire` for the beeps)
2. `immortal` in `HOOKS` of mkinitcpio, after `block`, with the `systemd` hook. Then `mkinitcpio -P`.
3. Two entries in the boot menu as above. Restart, and ask `immortal`.

Not here yet: the rescue screen. **Being tested in a virtual machine, not proven yet.** What the [first page](../README.md)
says about backups and other computers holds here too.
