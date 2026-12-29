import re,sys
f,thr,mind,minn=sys.argv[1],sys.argv[2],int(sys.argv[3]),int(sys.argv[4])
L=open(f,errors='ignore').read().split('Call graph:')[1].split('Total number in stack')[0].splitlines()
on=False
for l in L:
    m=re.match(r'^([ +!:|]*)(\d+) (.*)$',l)
    if not m: continue
    if m[3].startswith('Thread_'): on=thr in m[3]; 
    if on and int(m[2])>=minn:
        d=(len(m[1])-4)//2
        t=re.sub(r'\s+\(in ([^)]*)\).*',r' [\1]',m[3]); t=re.sub(r'\([^\[]*\)','()',t)
        if d<=mind: print(f"{'.'*min(d,60)}{m[2]} {t[:110]}")
