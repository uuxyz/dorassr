local hash=require("dora.crypto").hmacSha256
assert(hash(string.rep("\x0b",20),"Hi There")=="b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
print("HMAC vector OK")
local audio=require("dora.audio_input")
local socket=require("socket")
print("capture devices",#audio.devices())
local h=audio.open(48000,1)
local untilTime=socket.gettime()+4
repeat
 local phase,b=audio.read(h)
 assert(phase~="error",b)
 if b then assert(#b>0 and #b%2==0); print("48 kHz dummy PCM",#b); break end
 assert(socket.gettime()<untilTime,phase)
 socket.sleep(0.02)
until false
audio.close(h); audio.close(h); assert(audio.read(h)=="closed")
local motion=require("dora.motion")
local sensor,reason=motion.open("accelerometer")
assert(sensor or reason); if sensor then motion.close(sensor) end
assert(type(require("dora.image").decodePng)=="function")
print("motion, image registration OK")
local camera=require("dora.camera_input")
local missing,err=camera.open("/dev/video99999")
assert(missing==nil and type(err)=="string")
