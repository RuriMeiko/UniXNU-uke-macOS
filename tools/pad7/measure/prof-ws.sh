# Where a frame's time goes while Mission Control opens and closes. About 15 s. Reads only.
L=/var/log/unixnu-debug; P=$(pgrep -x WindowServer); U="launchctl asuser 501 sudo -u ${PAD_USER:-pad}"
sample $P 5 1 -mayDie -file $L/ws-sample.txt >/dev/null 2>&1 & S=$!
top -l 3 -s 2 -n 12 -o cpu -stats pid,command,cpu,th > $L/ws-top.txt 2>&1 & T=$!
for i in 1 2 3 4 5; do $U open -a "Mission Control"; sysctl -n kern.unixnu_gpu_dcvs | cut -c1-110; sleep 1; done; wait $S $T
chmod 644 $L/ws-*.txt; sysctl -n kern.unixnu_disp_rej kern.unixnu_dpu9_ubwc_diag kern.unixnu_dpu9_dma_diag | cut -c1-400
sed -n '/Sort by top of stack/,/Binary Images/p' $L/ws-sample.txt | head -45; tail -14 $L/ws-top.txt
