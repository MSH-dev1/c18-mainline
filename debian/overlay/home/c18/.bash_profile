#!/bin/sh
# Start the session on tty1. Other consoles stay plain shells, and SSH keeps
# working over the USB network (see usb-gadget.service).
if [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
	exec startx -- -keeptty
fi
