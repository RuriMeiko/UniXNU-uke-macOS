# A/B of kern.unixnu_sched_place while Mission Control opens and closes. Order 0 3 3 0 0 3 3 0, about 55 s. Leaves it at the starting value.
P=$(pgrep -x WindowServer); S=$(sysctl -n kern.unixnu_sched_place); trap 'sysctl kern.unixnu_sched_place=$S' EXIT
cs() { ps -o time= -p $P | awk -F'[:.]' '{print ($1*60+$2)*100+$3}'; }; vb() { sysctl -n kern.unixnu_dpu9_dma_diag | grep -oE 'vb=[0-9]+' | cut -d= -f2; }
ms() { perl -MTime::HiRes=time -e 'printf "%d",time*1000'; }
for m in 0 3 3 0 0 3 3 0; do
  sysctl kern.unixnu_sched_place=$m >/dev/null; sleep 0.5; a=$(vb); c=$(cs); t=$(ms); l=$(sysctl -n kern.unixnu_sched_left)
  for i in 1 2 3 4 5; do launchctl asuser 501 sudo -u ${PAD_USER:-pad} open -a "Mission Control"; sleep 1; done
  d=$(($(ms)-t)); n=$(($(vb)-a)); w=$(($(cs)-c)); [ $n -gt 0 ] || n=1
  echo "place=$m fps=$((n*1000/d)) ws_ms_per_frame=$(perl -e "printf '%.1f',$w*10/$n") left=$(($(sysctl -n kern.unixnu_sched_left)-l)) $(sysctl -n kern.unixnu_gpu_dcvs | grep -oE 'temp=[0-9.]+')"
done; uptime
