# Resets the tablet's fastboot USB link and asks one question directly, printing every reply. Writes nothing to the tablet.
import os,fcntl,struct,ctypes,subprocess,re,time
o=subprocess.run(['lsusb','-d','18d1:d00d'],capture_output=True,text=True).stdout;m=re.match(r'Bus (\d+) Device (\d+)',o)
fd=os.open(f'/dev/bus/usb/{m[1]}/{m[2]}',os.O_RDWR)
d=os.read(fd,512); eps=[]; i=18
while i<len(d) and d[i]:
    if d[i+1]==5: eps.append(d[i+2])
    i+=d[i]
print('endpoints',[hex(e) for e in eps]); out=[e for e in eps if e<128][0]; inn=[e for e in eps if e>=128][0]
fcntl.ioctl(fd,0x5514,0); time.sleep(1.5)
fcntl.ioctl(fd,0x8004550f,struct.pack('I',0))
for e in (out,inn):
    try: fcntl.ioctl(fd,0x80045515,struct.pack('I',e))
    except OSError as x: print('clear',hex(e),x)
def bulk(ep,buf,ms):
    b=ctypes.create_string_buffer(buf if isinstance(buf,bytes) else buf); n=len(buf) if isinstance(buf,bytes) else buf
    return fcntl.ioctl(fd,0xc0185502,bytearray(struct.pack('IIIxxxxQ',ep,n,ms,ctypes.addressof(b)))),b.raw
for q in (b'getvar:product',b'getvar:current-slot'):
    try: print(q,'sent',bulk(out,q,3000)[0])
    except OSError as x: print(q,'send',x); continue
    for _ in range(3):
        try: n,r=bulk(inn,256,4000)
        except OSError as x: print('read',x); break
        print(r[:n]); 
        if r[:4] in(b'OKAY',b'FAIL'): break
