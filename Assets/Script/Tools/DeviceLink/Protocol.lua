local tcp = require("Tools.DeviceLink.TcpStream")
local crypto = require("Crypto")
local now = require("socket").gettime
local Link = {}
Link.__index = Link
local modes = {PAIR=true, MIC=true, SCREEN=true, INPUT=true, CAMERA=true, MOTION=true}

function Link:close(reason)
	self.stream:close(reason)
	self.pin, self.line = nil, ""
	self.state = reason and "error" or "closed"
	self.error = reason
end

function Link:write(bytes)
	if self.state ~= "ready" then return nil, "not authenticated" end
	return self.stream:write(bytes)
end

function Link:poll()
	if self.state == "closed" or self.state == "error" or self.state == "paired" then return end
	local data = self.stream:poll()
	if self.state ~= "ready" and now() >= self.deadline then self:close("handshake timeout"); return end
	while data and #data > 0 and self.state ~= "ready" do
		local pos = data:find("\n", 1, true)
		local text = pos and data:sub(1, pos - 1) or data
		if #self.line + #text > 80 then self:close("invalid handshake"); return end
		self.line = self.line .. text
		if not pos then data = nil; break end
		local line = self.line
		self.line, data = "", data:sub(pos + 1)
		if self.state == "challenge" then
			if #line ~= 32 or line:find("[^0-9a-f]") then self:close("invalid challenge"); return end
			local sig = crypto.hmacSha256(self.pin, line .. " " .. self.mode)
			self.pin = nil
			local ok, err = self.stream:write(self.mode .. " " .. sig .. "\n")
			if not ok then self:close(err); return end
			self.state = "authenticating"
		elseif line ~= "OK" then self:close(line); return
		elseif self.mode == "PAIR" then self:close(); self.state = "paired"; return
		else self.state = "ready" end
	end
	if self.stream.state == "closed" or self.stream.state == "error" then
		self:close(self.stream.error)
	end
	return data
end

-- DeviceLink v1 defaults. Peers may advertise a different TCP port.
local defaultPort = 47805
local pinDigits = 8

local function endpoint(address)
	local ip, port = address:match("^%[([%x:.]+)%]:(%d+)$")
	if not ip then ip, port = address:match("^([%d.]+):(%d+)$") end
	if not ip then return address, defaultPort end
	return ip, tonumber(port)
end

local function parseQr(payload)
	local address, code = payload:match("^DORALINK:1:(.+):(%d+)$")
	if not address or #address > 79 or #code ~= pinDigits then return end
	local ip, port = endpoint(address)
	if ip == "" or ip:find("[^%x:.]") or port < 1 or port > 65535 then return end
	return address, code
end

local function connect(address, pin, mode)
	if #pin ~= pinDigits or pin:find("%D") or not modes[mode] then return nil, "invalid PIN or mode" end
	local ip, port = endpoint(address)
	if port < 1 or port > 65535 then return nil, "invalid port" end
	local stream, err = tcp.connect(ip, port)
	if not stream then return nil, err end
	return setmetatable({stream=stream, state="challenge", mode=mode, pin=pin,
		line="", deadline=now()+8}, Link)
end
return {connect=connect, parseQr=parseQr, pinDigits=pinDigits}
