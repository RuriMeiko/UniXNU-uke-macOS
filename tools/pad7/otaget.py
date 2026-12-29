#!/usr/bin/env python3
"""otaget.py URL OUTDIR PART...   Fetch single partitions of a full A/B OTA zip by HTTP range, checking every operation's SHA-256."""
import sys,struct,hashlib,lzma,bz2,subprocess,urllib.request,os
from concurrent.futures import ThreadPoolExecutor
url,out,want=sys.argv[1],sys.argv[2],sys.argv[3:]
def get(a,n):
    for t in range(5):
        try:
            r=urllib.request.Request(url,headers={'Range':f'bytes={a}-{a+n-1}'});d=urllib.request.urlopen(r,timeout=40).read()
            if len(d)==n:return d
        except Exception as e: err=e
    raise SystemExit(f'range {a}+{n}: {err}')
size=int(urllib.request.urlopen(urllib.request.Request(url,method='HEAD'),timeout=20).headers['Content-Length'])
tail=get(size-70000,70000);i=tail.rfind(b'PK\x06\x06')
if i>=0: cs,co=struct.unpack('<QQ',tail[i+40:i+56])
else: i=tail.rfind(b'PK\x05\x06');cs,co=struct.unpack('<II',tail[i+12:i+20])
cd=get(co,cs);p=0
while cd[p:p+4]==b'PK\x01\x02':
    m,=struct.unpack('<H',cd[p+10:p+12]);c,u=struct.unpack('<II',cd[p+20:p+28]);n,x,k=struct.unpack('<HHH',cd[p+28:p+34]);lo,=struct.unpack('<I',cd[p+42:p+46])
    name=cd[p+46:p+46+n]
    if name==b'payload.bin':
        ex=cd[p+46+n:p+46+n+x];q=0
        while q+4<=len(ex):
            t,l=struct.unpack('<HH',ex[q:q+4])
            if t==1:
                v=list(struct.unpack('<%dQ'%(l//8),ex[q+4:q+4+l//8*8]))
                if u==0xffffffff:v.pop(0)
                if c==0xffffffff:v.pop(0)
                if lo==0xffffffff:lo=v.pop(0)
            q+=4+l
        assert m==0; h=get(lo,30);a,b=struct.unpack('<HH',h[26:30]);base=lo+30+a+b
    p+=46+n+x+k
h=get(base,24);assert h[:4]==b'CrAU';ml,=struct.unpack('>Q',h[12:20]);sl,=struct.unpack('>I',h[20:24])
man=get(base+24,ml);data=base+24+ml+sl
def fields(b):
    p=0
    def vi():
        nonlocal p;r=s=0
        while 1:
            c=b[p];p+=1;r|=(c&127)<<s;s+=7
            if c<128:return r
    while p<len(b):
        k=vi();w=k&7
        if w==0:yield k>>3,vi()
        elif w==2:l=vi();yield k>>3,b[p:p+l];p+=l
        elif w==1:yield k>>3,b[p:p+8];p+=8
        else:yield k>>3,b[p:p+4];p+=4
bs=4096;parts={}
for f,v in fields(man):
    if f==3:bs=v
    if f==13:
        d=list(fields(v));parts[dict((a,b) for a,b in d if a==1)[1].decode()]=d
print('partitions:',' '.join(sorted(parts)))
for w in want:
    ops=[list(fields(v)) for f,v in parts[w] if f==8];info=dict(fields([v for f,v in parts[w] if f==7][0]))
    path=f'{out}/{w}.img';fd=os.open(path,os.O_CREAT|os.O_RDWR|os.O_TRUNC,0o644);os.ftruncate(fd,info[1])
    def do(o):
        d=dict(o);t=d.get(1,0);ext=[dict(fields(v)) for f,v in o if f==6]
        if t in(6,7):return 0
        raw=get(data+d.get(2,0),d[3]);assert hashlib.sha256(raw).digest()==d[8]
        if t==8:raw2=lzma.decompress(raw)
        elif t==1:raw2=bz2.decompress(raw)
        elif t==0:raw2=raw
        else:raw2=subprocess.run(['zstd','-dcq'],input=raw,stdout=subprocess.PIPE,check=True).stdout
        q=0
        for e in ext:
            n=e[2]*bs;os.pwrite(fd,raw2[q:q+n],e.get(1,0)*bs);q+=n
        return len(raw)
    with ThreadPoolExecutor(10) as ex:tot=sum(ex.map(do,ops))
    os.close(fd);s=hashlib.sha256()
    with open(path,'rb') as f:
        while b:=f.read(1<<22):s.update(b)
    print(w,info[1],'bytes, fetched',tot,'sha', 'OK' if s.digest()==info[2] else 'MISMATCH',flush=True)
