local sock=require("socket")
local link=require("Tools.DeviceLink.Protocol")
for _,mode in ipairs({"PAIR","INPUT","MIC"}) do
 local c=assert(link.connect("127.0.0.1","01234567",mode))
 local stop=sock.gettime()+4
 local sent=false; local result=""
 while true do
  result=result..(c:poll() or "")
  assert(sock.gettime()<stop,"timeout: "..c.state)
  if mode=="PAIR" and c.state=="paired" then break end
  if mode=="MIC" and c.state=="error" then assert(c.error=="BUSY",c.error); break end
  if c.state=="ready" and not sent then
   assert(c:write("move 3 -5\n")); sent=true
  end
  if c.state=="closed" then assert(result=="done\0",result);break end
  assert(c.state~="error",c.error)
  sock.sleep(.002)
 end
 print(mode,c.state)
end
