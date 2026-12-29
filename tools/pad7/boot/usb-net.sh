#!/bin/sh
# Network over the USB cable: gives the USB controller its description (configd does this on iOS), then asks the computer at the
# other end for an address on the new interface. Never touches en0 (Wi-Fi).
S=/private/var/ngpu/etc/ssh-debug; say() { echo "$(date '+%H:%M:%S') $*"; }
i=0; until $S/usbdesc AppleUSBNCMControl AppleUSBNCMData AppleUSBMux; do say "description refused, try $i"; i=$((i+1)); [ $i -ge 40 ] && exit 1; sleep 3; done
say "description accepted"
known=
while :; do
  for n in $(ifconfig -l); do
    case $n in en0) continue;; en*) ;; *) continue;; esac
    case " $known " in *" $n "*) ;; *) known="$known $n"; say "new interface $n: $(ifconfig $n | grep -E 'ether|status' | tr '\n' ' ')"; networksetup -detectnewhardware; ifconfig $n up; ipconfig set $n DHCP;; esac
    a=$(ipconfig getifaddr $n); eval "w=\$was_$n"; [ "$a" = "$w" ] || { say "$n address $a"; eval "was_$n=\$a"; }
  done
  sleep 5
done
