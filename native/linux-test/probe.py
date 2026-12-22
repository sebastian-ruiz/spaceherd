# Prints the bytes a terminal program receives. argv: kitty|plain [mouse]
import sys,os,tty,termios,select
LOG=open(os.environ.get('PROBE_LOG','/tmp/probe.log'),'w',buffering=1)
old=termios.tcgetattr(0); tty.setraw(0); w=lambda s:os.write(1,s.encode())
if 'kitty' in sys.argv: w('\x1b[>1u')
if 'mouse' in sys.argv: w('\x1b[?1002h\x1b[?1006h')
w('\x1b[?2004h\x1b[2J\x1b[HREADY\r\n'); LOG.write('READY\n')
try:
    while True:
        b=os.read(0,4096)
        if b==b'q': break
        LOG.write('got '+repr(b)[2:-1]+'\n')
        w('got '+repr(b)[2:-1]+'\r\n')
finally:
    w('\x1b[<u\x1b[?1002l\x1b[?1006l\x1b[?2004l'); termios.tcsetattr(0,termios.TCSADRAIN,old)
