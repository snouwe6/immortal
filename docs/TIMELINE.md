# Timeline

How this came to be. It grew inside a private NixOS configuration; the times are those of its commits there, in the laptop's time zone (UTC+2). The first commit here starts from the finished version.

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
| Afternoon | An outside review. Two of its findings about the detector are real and fixed: not being able to read the port counted as a pull, and so did a failed question to the layer |
| About 14:42 | A pull that doesn't end well: the drive never comes back into use, and the laptop is restarted. No report, cause unknown; no files damaged |
| 15:52 | An accidental pull of 8.5 seconds during a backup. The backup carries on |
| 15:53 | The first move to another port on purpose: 6.2 seconds |
| 15:56 | One more pull, 7.6 seconds, during the same backup |
| Afternoon | Every pull gets a timeline of its own, with the ports and speeds; `immortal history` and `immortal move` |
| Evening | It asks before it takes back a drive it can't check, takes neither of two that look the same, and leaves the write cache of other USB drives alone |
| 17:32 | The first two dropouts with the new version, 0.3 and 0.5 seconds: a loose contact. Both reports are saved right away |
| Evening | The rescue screen: a small shell in memory, over the frozen desktop |

What comes next is in the [roadmap](ROADMAP.md).
