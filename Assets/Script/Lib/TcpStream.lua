-- Nonblocking native TCP for a Dora scheduler. poll() performs bounded work.
local socket = require("socket")
local Stream = {}
Stream.__index = Stream
local chunk = 32768
local maxQueued = 1024 * 1024
local maxChunks = 1024

function Stream:close(reason)
	if self.sock then self.sock:close() end
	self.sock = nil
	self.state = reason and "error" or "closed"
	self.error = reason
	self.queue = {}
	self.queued = 0
end

function Stream:write(bytes)
	if self.state ~= "open" then return nil, "not open" end
	if #bytes == 0 then return true end
	if self.queued + #bytes > maxQueued or self.last - self.first + 1 >= maxChunks then return nil, "queue full" end
	self.last = self.last + 1
	self.queue[self.last] = bytes
	self.queued = self.queued + #bytes
	return true
end

function Stream:poll()
	if not self.sock then return end
	if self.state == "connecting" then
		local _, writable = socket.select({}, {self.sock}, 0)
		if #writable > 0 then
			local peer, err = self.sock:getpeername()
			if not peer then self:close(err or "connect failed"); return end
			self.state = "open"
		elseif socket.gettime() >= self.deadline then self:close("connect timeout"); return
		else return end
	end
	local bytes = self.queue[self.first]
	if bytes then
		local limit = math.min(self.offset + chunk - 1, #bytes)
		local sent, err, partial = self.sock:send(bytes, self.offset, limit)
		local nextOffset = (sent or partial or self.offset - 1) + 1
		self.queued = self.queued - (nextOffset - self.offset)
		self.offset = nextOffset
		if self.offset > #bytes then
			self.queue[self.first] = nil
			self.first, self.offset = self.first + 1, 1
		end
		if err and err ~= "timeout" then self:close(err); return end
	end
	local data, err, partial = self.sock:receive(chunk)
	data = data or partial
	if err == "closed" then self:close()
	elseif err and err ~= "timeout" then self:close(err) end
	if data and #data > 0 then return data end
end

local function connect(ip, port, timeout)
	-- Using literal addresses avoids synchronous DNS on the render thread.
	local ipv6 = ip:find(":", 1, true) and ip:match("^[%x:.]+$")
	if not ipv6 and not ip:match("^%d+%.%d+%.%d+%.%d+$") then return nil, "expected IP address" end
	if not ipv6 then
		for octet in ip:gmatch("%d+") do
			if #octet > 3 or tonumber(octet) > 255 then return nil, "invalid IPv4 address" end
		end
	end
	local factory = ipv6 and socket.tcp6 or socket.tcp4
	local sock, err = factory()
	if not sock then return nil, err end
	sock:settimeout(0)
	local ok, why = sock:connect(ip, port)
	if not ok and why ~= "timeout" then sock:close(); return nil, why end
	return setmetatable({sock = sock, state = ok and "open" or "connecting",
		deadline = socket.gettime() + (timeout or 5), first = 1, last = 0, offset = 1,
		queued = 0, queue = {}}, Stream)
end
return {connect = connect}
