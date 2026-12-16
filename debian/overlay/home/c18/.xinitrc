#!/bin/sh
# LXQt session. Touch input comes through libinput/evdev, the keyboard and
# panel through LXQt; onboard is the on-screen keyboard.
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=LXQt
exec startlxqt
