# fps.sh LABEL: 3 s of Mission Control opening and closing
U="launchctl asuser 501 sudo -u ruri"; hz=$(sysctl -n kern.unixnu_panel_hz)
(for i in 1 2 3 4; do $U open -a "Mission Control"; sleep 0.7; done) > /dev/null 2>&1 &
ktrace trace -n -T 3s -f C0x31 2>/dev/null > /tmp/fps.txt; wait
printf '%s @%s: ' "$1" "$hz"; perl /tmp/fps.pl $hz < /tmp/fps.txt; sysctl -n kern.unixnu_gpu_dcvs | grep -oE 'temp=[^ ]*'
