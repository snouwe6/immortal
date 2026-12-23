# Timeline

How this came to be. It grew inside a private NixOS configuration; the times are those of its commits there. The first commit here starts from the finished version.

## 22 December 2026

| Time | What happened |
|---|---|
| Morning | The drive slips out, and the system crashes. The reason for all this |
| 12:50 | The first real pull with it, about 6 seconds: the system carries on |
| 13:25 | **First version** committed, called "unplug". The system waits, blinks and beeps, and carries on. A drive that was changed elsewhere is refused. Two more real pulls worked, but took 11 to 13 seconds to be noticed |
| 22:04 | It watches the USB port, so it notices within a second. **The flight recorder** |
| 22:09 | A real pull of 7.4 seconds, recorded |
| 23:03 | The name **Immortal**, and the `immortal` command. It lets go of a pulled disk at once, so the drive can come back as `sda` |
| 23:34 | A real pull of 2.2 seconds, recorded |

## 23 December 2026

| Time | What happened |
|---|---|
| 13:35 | A mistake found and fixed: it had put its layer on *every* USB drive that was plugged in at startup. Now only on the system drive, and a test for it |
| Afternoon | Published here |

## Next

- A longer real pull with the current version.
- Keeping the desktop usable while the drive is out.
- A small rescue shell in memory.
