import struct, zlib, math, os
S=1024
out=os.path.join(os.path.dirname(__file__),'..','WatchHealth','Assets.xcassets','AppIcon.appiconset','AppIcon1024.png')
pts=[(140,560),(340,560),(430,380),(540,720),(630,560),(884,560)]
def seg_dist(px,py,a,b):
    ax,ay=a; bx,by=b
    dx,dy=bx-ax,by-ay
    t=max(0,min(1,((px-ax)*dx+(py-ay)*dy)/(dx*dx+dy*dy)))
    cx,cy=ax+t*dx,ay+t*dy
    return math.hypot(px-cx,py-cy)
rows=[]
for y in range(S):
    t=y/S
    bg=(int(18+40*t),int(24+20*t),int(64+90*t))
    row=bytearray(b'\x00')
    for x in range(S):
        if min(seg_dist(x,y,pts[i],pts[i+1]) for i in range(len(pts)-1))<24:
            row+=bytes((255,90,120))
        else:
            row+=bytes(bg)
    rows.append(bytes(row))
raw=b''.join(rows)
def chunk(tag,data):
    c=struct.pack('>I',len(data))+tag+data
    return c+struct.pack('>I',zlib.crc32(tag+data)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',S,S,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw,6))+chunk(b'IEND',b'')
os.makedirs(os.path.dirname(out),exist_ok=True)
open(out,'wb').write(png)
print('wrote',out,len(png))
