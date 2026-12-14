import socket,time,hmac
with socket.create_server(("127.0.0.1",47805)) as s:
 for mode in ["PAIR","INPUT","MIC"]:
  c,_=s.accept()
  with c:
   c.settimeout(5)
   chall=b"ab"*16
   for fragment in [chall[:9],chall[9:],b"\n"]:
    c.sendall(fragment);time.sleep(.03)
   f=c.makefile("rb")
   digest=hmac.digest(b"01234567",chall+b" "+mode.encode(),"sha256").hex().encode()
   assert f.readline()==mode.encode()+b" "+digest+b"\n"
   if mode=="MIC": c.sendall(b"BUSY\n"); continue
   c.sendall(b"OK\n")
   if mode=="INPUT":
    assert f.readline()==b"move 3 -5\n"
    c.sendall(b"done\0")
   f.close()
