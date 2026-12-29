# abx.sh: interleaved comparison of the frame wake-up and the X4 rule
set_() { sysctl kern.unixnu_sched_place=$1 > /dev/null; if [ $2 = on ]; then rm -f /tmp/nm_disable_free_wakeup; else touch /tmp/nm_disable_free_wakeup; fi; sleep 1.2; }
for r in 1 2; do
 set_ 3 off; sh /tmp/fps.sh "old "; set_ 3 on; sh /tmp/fps.sh "wake"; set_ 7 on; sh /tmp/fps.sh "wake+X4"; set_ 7 off; sh /tmp/fps.sh "X4"
done
sysctl kern.unixnu_sched_prime; uptime
