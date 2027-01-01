set -e
# The person of this system. Nothing here signs in with a password until somebody sets one.
adduser -D -u 1000 -s /bin/bash -g Dot dot
# No password, but a key may be used. The day is the one of the image, not of the build.
sed -i -E 's/^dot:!:/dot:*:/; s/^(root|dot):([^:]*):[0-9]*:/\1:\2:20454:/' /etc/shadow
passwd -l root >/dev/null 2>&1 || true
chmod 600 /etc/doas.d/dot.conf
touch /etc/crontabs/dot
sed -i 's|^root:\(.*\):/bin/sh$|root:\1:/bin/bash|' /etc/passwd
# Manuals and what an editor needs only for other languages than those of its text.
rm -rf /usr/share/man /usr/share/doc /usr/share/info /usr/share/vim/vim*/doc /usr/share/vim/vim*/tutor /usr/share/vim/vim*/spell /usr/share/vim/vim*/lang
find / -xdev -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null || true
rm -rf /usr/lib/python3*/ensurepip /usr/lib/python3*/idlelib /usr/lib/python3*/turtledemo /usr/lib/python3*/test
# Services of machines that have hardware.
for s in acpid hwclock modules hwdrivers mdev sysfs devfs dmesg networking swap urandom sysctl bootmisc hostname syslog; do for l in sysinit boot default shutdown; do rm -f /etc/runlevels/$l/$s; done; done
ln -sf dot-agent /usr/bin/dot
# There is no hardware to look after and no kernel to load modules into, which is what this says to OpenRC. RSA keys would
# take minutes to find here, and nobody needs them any more.
sed -i 's/^#*rc_sys=.*/rc_sys="lxc"/; s/^#*rc_provide=.*/rc_provide="loopback net localmount"/' /etc/rc.conf
grep -q '^rc_sys=' /etc/rc.conf || echo 'rc_sys="lxc"' >> /etc/rc.conf; grep -q '^rc_provide=' /etc/rc.conf || echo 'rc_provide="loopback net localmount"' >> /etc/rc.conf
echo 'key_types_to_generate="ed25519"' >> /etc/conf.d/sshd
# What was downloaded stays, so that going back needs no network.
mkdir -p /var/cache/apk /var/lib/dot/undo && echo cache-packages > /etc/apk/config && chmod 700 /var/lib/dot
echo dot > /etc/hostname; echo UTC > /etc/timezone
rm -rf /tmp/* /var/log/* /root/.ash_history /run/*
