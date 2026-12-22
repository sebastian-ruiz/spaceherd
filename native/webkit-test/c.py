import socket,sys,json
def call(port=47991,**k):
    s=socket.create_connection(("127.0.0.1",port),timeout=40); s.sendall(json.dumps(k).encode()); s.shutdown(1)
    o=b""
    while (b:=s.recv(65536)): o+=b
    return o.decode().strip()
