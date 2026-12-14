local tcp = require("TcpStream")
local crypto = require("dora.crypto")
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

local function connect(ip, pin, mode)
	if #pin ~= 8 or pin:find("%D") or not modes[mode] then return nil, "invalid PIN or mode" end
	local stream, err = tcp.connect(ip, 47805)
	if not stream then return nil, err end
	return setmetatable({stream=stream, state="challenge", mode=mode, pin=pin,
		line="", deadline=now()+8}, Link)
end
return {connect=connect}
