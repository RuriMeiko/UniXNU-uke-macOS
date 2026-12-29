#!/bin/sh
# Owner's debug access: key-only SSH for ruri, plus this boot's logs. Runs as root at every boot.
L=/var/log/unixnu-debug; mkdir -p $L; chmod 755 $L
# Keep the previous boot's logs: they hold whatever went wrong before the restart.
rm -rf $L/prev; mkdir $L/prev; for f in $L/*.txt $L/*.log; do [ -f "$f" ] && mv "$f" $L/prev/; done
exec > $L/setup.log 2>&1
set -x
date
# Stopgap: Wi-Fi does not come back after system sleep on this port, so the tablet only turns its screen off.
pmset -a sleep 0 disksleep 0 standby 0 powernap 0 displaysleep 15; pmset -a disablesleep 1
dmesg > $L/dmesg-early.txt
S=/private/var/ngpu/etc/ssh-debug
H=/Users/${PAD_USER:-pad}
if [ -d $H ]; then
  mkdir -p $H/.ssh && touch $H/.ssh/authorized_keys
  K=$(cat $S/key.pub)
  grep -qF "$K" $H/.ssh/authorized_keys || printf '%s\n' "$K" >> $H/.ssh/authorized_keys
  chown -R ${PAD_USER:-pad}:staff $H/.ssh; chmod 700 $H/.ssh; chmod 600 $H/.ssh/authorized_keys
fi
mkdir -p /etc/ssh/sshd_config.d
cp $S/010-uke.conf /etc/ssh/sshd_config.d/010-uke.conf
chown root:wheel /etc/ssh/sshd_config.d/010-uke.conf; chmod 644 /etc/ssh/sshd_config.d/010-uke.conf
if /usr/sbin/sshd -t || { ssh-keygen -A; /usr/sbin/sshd -t; }; then
  dseditgroup -o edit -a ${PAD_USER:-pad} -t user com.apple.access_ssh
  launchctl enable system/com.openssh.sshd
  launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist
fi
launchctl print system/com.openssh.sshd | head -20
# Safari lives in the App cryptex; /Applications/Safari.app points at Preboot/Cryptexes/App, but this port leaves the volume in /Volumes.
( C=/System/Volumes/Preboot/Cryptexes/App; i=0
  while [ $i -lt 60 ] && [ ! -d $C/System/Applications/Safari.app ]; do
    D=$(mount | awk '$3=="/Volumes/AppCryptex"{print $1}')
    if [ -n "$D" ] && umount /Volumes/AppCryptex; then mount_apfs -o ro,nobrowse,nosuid,nodev "$D" $C && killall Dock; fi
    i=$((i+1)); sleep 2
  done; ls -d /Applications/Safari.app/Contents ) &
/bin/sh $S/usb-net.sh > $L/usb-net.log 2>&1 &
/bin/sh $S/report.sh 90 > $L/report.log 2>&1 &
/bin/sh $S/wifi-watch.sh > $L/wifi-watch.log 2>&1 &
/bin/sh $S/wifi-join.sh > $L/wifi-join.log 2>&1 &
# One packet every 15 s to the owner's two computers, so they learn this tablet's address when it is on their network.
( while :; do for h in $(cat $S/peers.txt 2>/dev/null); do ping -c 1 -t 2 $h; done >/dev/null 2>&1; sleep 15; done ) &
sleep 60
dmesg > $L/dmesg-1min.txt
launchctl print system/org.unixnu.wifi.supplicant | head -30
ifconfig en0
wait
