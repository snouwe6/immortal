# Roadmap

What comes next, and what must be true before a stage counts as done. The [timeline](TIMELINE.md) has what already happened.

This order follows an outside review of 23 December 2026. Each of its findings is checked against the code and the kernel before anything is changed.

**Rules:** first a test that fails, then the fix. Not knowing is never a reason to act. The only working system drive is not a test object. A pass in a virtual machine is not a pass on hardware.

| Stage | Work | Done when | Status |
|---|---|---|---|
| R0 | The detector: only a confirmed signal counts as a pull, and the log says which | Tests with a make-believe `/sys` and the full pull test pass | Done in the virtual machine, 23 December 2026. Not yet on hardware |
| R1a | Reports that tell the whole story: each step, the ports, the speeds. `immortal history` and `immortal move` | The pull test finds all of it in the report | Done in the virtual machine, 23 December 2026. Not yet on hardware |
| R1 | Ask before reconnecting a drive that can't be checked (anything but btrfs). Write-through only for the system drive. A status in memory | An unknown, changed or ambiguous drive is refused in tests; other USB drives keep their settings | Done in the virtual machine, 23 December 2026. Not yet on hardware |
| R1b | A rescue screen with a small shell, in memory, for when the drive stays away | It takes over from a frozen desktop and gives the screen back, also with the login service frozen | Done in the virtual machine, 23 December 2026. Not yet on hardware |
| R2 | Failures at every step, a second pull during recovery, long outages with little memory. The switched-off watchdogs. The recorder's helpers | Each failure leaves a known state; the boot entry without Immortal is proven to work | Not started |
| R3 | Automatic tests, a changelog, a list of what is supported | A clean checkout passes; the documents match the release | Not started |
| Later | A usable desktop during a pull; other file systems and enclosures | Each with its own evidence | |

## Findings of the review that turned out differently

- *"The port's state file is looked for in the wrong place."* The device has a link named `port` to its port, made by the kernel (`drivers/usb/core/hub.c`). Checked on a real 7.4 kernel.
- *"The kernel says `not-attached`."* Its documentation does. The kernel prints `not attached` (`drivers/usb/common/common.c`), also on that machine. Both spellings are accepted now.
