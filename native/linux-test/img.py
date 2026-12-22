# Draws a 160x80 red/blue square with the Kitty graphics protocol.
import base64,sys
px=b''.join((b'\xff\x20\x20' if x<80 else b'\x20\x40\xff') for y in range(80) for x in range(160)); d=base64.b64encode(px).decode(); c=[d[i:i+4096] for i in range(0,len(d),4096)]
for i,p in enumerate(c): sys.stdout.write('\x1b_G'+('a=T,f=24,s=160,v=80,' if i==0 else '')+f'm={int(i<len(c)-1)};{p}\x1b\\')
sys.stdout.write('\n\n\nIMG-DONE\n')
