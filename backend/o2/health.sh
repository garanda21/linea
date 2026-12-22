#!/bin/sh
# Healthy while the O2 registration is active. Runs the console as asterisk:
# root has no capabilities here and cannot open the control socket.
su -s /bin/sh asterisk -c "/usr/sbin/asterisk -rx 'pjsip show registrations'" | grep -q ' Registered '
