local D = require("Dora")
local ui = require("ImGui")
local panel
local function tr(zh, en)
	return D.App.locale:match("^zh") and zh or en
end
local function attach(node, background)
	if background and background.parent == D.Director.systemUI then
		-- SystemUI receives touches and renders above ImGui. Keep this same feed
		-- running in the regular UI layer until the panel is dismissed.
		background:moveToParent(D.Director.ui)
		node:slot("Cleanup", function()
			if background.parent == D.Director.ui then background:moveToParent(D.Director.systemUI) end
		end)
	end
	node:addTo(D.Director.entry)
end

local function open(background)
	if panel and panel.parent then return panel end
	if not D.Capture then
		local node = D.Node()
		panel = node
		node:schedule(function()
			ui.Begin("Device Link", {"AlwaysAutoResize"}, function()
				ui.Text(tr("当前平台未提供原生设备接口", "Native device I/O unavailable"))
				if ui.Button(tr("关闭", "Close")) then node:removeFromParent(true) end
			end)
			return false
		end)
		attach(node, background)
		return node
	end
	local protocol = require("Tools.DeviceLink.Protocol")
	local capture = D.Capture
	local motion = D.MotionSensor
	local codec = D.Codec
	local node = D.Node()
	panel = node
	local host, pin, text = D.Buffer(80), D.Buffer(protocol.pinDigits + 2), D.Buffer(250)
	local channels, status, wave = {}, {}, {}
	local mic, lens, sensor, lastPos, frameSize
	local cameraAck, motionAck, decoding, generation = true, true, false, 0
	local header, parts, remaining = "", {}, 0
	local textureName = "__dora_device_link_screen.png"
	local inputButtons = {
		{tr("上滚", "Scroll up"), "scroll 1"}, {tr("下滚", "Scroll down"), "scroll -1"}, {tr("回车", "Enter"), "key enter"},
		{tr("退格", "Backspace"), "key backspace"}, {"Tab", "key tab"}, {"Esc", "key esc"},
		{"↑", "key up"}, {"↓", "key down"}, {"←", "key left"}, {"→", "key right"},
	}
	local modes = {"PAIR", "INPUT", "MIC", "SCREEN", "CAMERA", "MOTION"}

	local scanner, scanPending, scanStatus, preview
	local nextFrame = 0
	local now = require("socket").gettime
	local function stopScan()
		if scanner then scanner:close() end
		scanner, scanPending, preview = nil, false, nil
	end

	local function stop(mode)
		if channels[mode] then channels[mode]:close(); channels[mode] = nil end
		if mode == "MIC" and mic then mic:close(); mic = nil; wave = {} end
		if mode == "CAMERA" and lens then lens:close(); lens = nil end
		if mode == "MOTION" and sensor then sensor:close(); sensor = nil end
		if mode == "SCREEN" then
			generation = generation + 1
			header, parts, remaining = "", {}, 0
			decoding, frameSize = false, nil
			D.Cache:unload(textureName)
		end
	end

	local function start(mode)
		stop(mode)
		local link, err = protocol.connect(host.text, pin.text, mode)
		channels[mode], status[mode] = link, err or tr("连接中", "Connecting")
	end

	local function openInput(mode)
		local err
		if mode == "MIC" then mic, err = capture.openAudio(48000, 1)
		elseif mode == "CAMERA" then stopScan(); lens, err = capture.openVideo(); cameraAck = true
		elseif mode == "MOTION" then sensor, err = motion.open("accelerometer"); motionAck = true end
		if err then stop(mode); status[mode] = err end
	end

	local function showFrame(png)
		if decoding then return end
		decoding = true
		local current = generation
		codec.decodeImage(png, function(texture)
			if current ~= generation then return end
			decoding = false
			if texture then
				D.Cache:update(textureName,texture)
				frameSize = D.Vec2(240,240*texture.height/texture.width)
			end
		end)
	end

	local function frame(data)
		local pos = 1
		while pos <= #data do
			if remaining == 0 then
				local n = math.min(4-#header, #data-pos+1)
				header = header .. data:sub(pos,pos+n-1)
				pos = pos+n
				if #header ~= 4 then return end
				remaining = string.unpack(">I4",header)
				header = ""
				if remaining < 8 or remaining > 8*1024*1024 then
					stop("SCREEN"); status.SCREEN = tr("无效帧长度", "Invalid frame length"); return
				end
			end
			local n = math.min(remaining,#data-pos+1)
			if n > 0 then parts[#parts+1] = data:sub(pos,pos+n-1) end
			pos,remaining = pos+n,remaining-n
			if remaining == 0 then
				if not decoding then showFrame(table.concat(parts)) end
				parts = {}
			end
		end
	end

	local function send(mode, data)
		local link = channels[mode]
		if not link or link.state ~= "ready" then return false end
		local ok, err = link:write(data)
		if not ok then status[mode] = err end
		return ok
	end

	local function scan()
		if not scanner or now() < nextFrame then return end
		nextFrame = now() + 0.10
		local pixels, w, h = scanner:read()
		if not pixels then
			if w ~= "opening" and w ~= "running" then scanStatus=w; stopScan() end
			return
		end
		if not preview or preview.width ~= w or preview.height ~= h or not preview:update(pixels) then
			preview = D.Texture2D.fromRgba(pixels, w, h)
		end
		if scanPending then return end
		local active = scanner
		scanPending = true
		codec.decodeQR(pixels, w, h, function(payload)
			if scanner ~= active then return end
			scanPending = false
			if not payload then return end
			local ip,code = protocol.parseQr(payload)
			if ip then
				host.text, pin.text = ip, code
				scanStatus = nil
				stopScan()
				for _, mode in ipairs(modes) do stop(mode); status[mode]=nil end
				start("PAIR")
			else
				scanStatus = tr("请扫描设备配对二维码", "Scan a DeviceLink pairing code")
			end
		end)
	end

	local function tick()
		scan()
		for _, mode in ipairs(modes) do
			local c = channels[mode]
			if c then
				local previous = c.state
				local data = c:poll()
				status[mode] = c.error or c.state
				if previous ~= "ready" and c.state == "ready" then openInput(mode) end
				if data and #data > 0 then
					if mode == "SCREEN" then frame(data)
					elseif mode == "CAMERA" then cameraAck = true
					elseif mode == "MOTION" then motionAck = true end
				end
				if c.state == "error" or c.state == "closed" or c.state == "paired" then
					stop(mode)
				end
			end
		end
		if mic then
			local phase, pcm = mic:read()
			if phase == "error" then status.MIC = pcm; stop("MIC")
			elseif pcm and #pcm >= 2 then
				wave = {}
				local stride = 2*math.max(1,math.floor(#pcm/256))
				for i=1,#pcm-1,stride do wave[#wave+1] = string.unpack("<i2",pcm,i)/32768 end
				if channels.MIC and channels.MIC.stream.queued < 19200 then send("MIC",pcm) end
			end
		end
		if lens and cameraAck then
			local pixels, w, h = lens:read()
			if pixels then
				local active = lens
				cameraAck = false
				codec.encodeJpeg(pixels, w, h, function(jpeg)
					if lens ~= active then return end
					if not jpeg or #jpeg > 512*1024 or not send("CAMERA", string.pack(">I4", #jpeg)..jpeg) then
						cameraAck = true
					end
				end)
			elseif w ~= "opening" and w ~= "running" then status.CAMERA=w; stop("CAMERA") end
		end
		if sensor and motionAck then
			local x,y,z = sensor:read()
			if not x then status.MOTION=y; stop("MOTION")
			elseif send("MOTION",string.pack(">fff",x,y,z)) then motionAck = false end
		end
	end

	node:slot("Cleanup",function() stopScan(); for _,mode in ipairs(modes) do stop(mode) end end)
	node:schedule(function()
		tick()
		local screen = D.App.visualSize
		local height = math.min(650, screen.height - 24)
		ui.SetNextWindowSize(D.Vec2(math.min(440, screen.width - 20), height), "Always")
		ui.SetNextWindowPosCenter("Always", D.Vec2(0.5, 0.5))
		ui.Begin(tr("连接设备", "Connect Device"), {"NoResize","NoCollapse","NoMove","NoSavedSettings"}, function()
			local width = ui.GetContentRegionAvail().x
			if scanner then
				if ui.Button(tr("返回", "Back"), D.Vec2(78,36)) then stopScan(); scanStatus=nil; return end
				ui.SameLine(); ui.Text(tr("扫描配对码", "Scan pairing code"))
				ui.TextWrapped(tr("将设备配对二维码放进取景画面。", "Position the pairing code inside the preview."))
				if preview then
					local scale = math.min(width / preview.width, math.max(32,ui.GetContentRegionAvail().y-36) / preview.height)
					local w = preview.width * scale
					ui.SetCursorPosX(ui.GetCursorPosX() + (width-w)/2)
					ui.ImageTexture(preview,D.Vec2(w,preview.height*scale))
				else ui.Text(tr("正在打开摄像头…", "Opening camera…")) end
				if scanStatus then ui.TextWrapped(scanStatus) end
				return
			end
			local paired = status.PAIR == "paired"
			if ui.Button(tr("关闭", "Close"),D.Vec2(78,36)) then node:removeFromParent(true); return end
			ui.SameLine()
			ui.Text(paired and (tr("已配对 · ", "Paired · ")..host.text) or tr("设备配对", "Device pairing"))
			ui.Separator()
			if not paired then ui.TextWrapped(tr("请扫描对端的 DeviceLink 二维码，或手动输入地址和配对码。", "Scan the peer’s DeviceLink QR code or enter its address and pairing code.")) end
			if ui.Button(paired and tr("扫码切换设备", "Scan to switch devices") or tr("扫描设备二维码", "Scan QR code"), D.Vec2(width,46)) then
				stop("CAMERA")
				scanner,scanStatus=capture.openVideo()
			end
			if scanStatus then ui.TextWrapped(scanStatus) end
			if not paired then
				if status.PAIR then
					local states = {challenge=tr("正在连接设备…", "Connecting to device…"), authenticating=tr("正在验证配对码…", "Checking pairing code…"),
						["handshake timeout"]=tr("连接超时，请确认两台设备在同一局域网。", "Timed out. Check that both devices are on the same network."),["invalid PIN or mode"]=tr("请输入 %d 位数字配对码。", "Enter a %d-digit pairing code."):format(protocol.pinDigits)}
					ui.TextWrapped(states[status.PAIR] or status.PAIR)
				end
				if ui.CollapsingHeader(tr("手动输入地址和配对码", "Enter address and pairing code")) then
					ui.SetNextItemWidth(width*0.62); ui.InputText(tr("IP 或 IP:端口", "IP or IP:port"), host)
					ui.SetNextItemWidth(width*0.62); ui.InputText(tr("配对码", "Pairing code"),pin,{"Password","CharsDecimal"})
					if ui.Button(tr("连接设备", "Connect Device"),D.Vec2(width,40)) then start("PAIR") end
				end
				return
			end
			ui.Spacing(); ui.Text(tr("设备功能", "Device controls"))
			local labels={tr("键盘与触控板", "Input"),tr("麦克风", "Microphone"),tr("设备画面", "Screen"),tr("本机摄像头", "Camera"),tr("加速度计", "Motion")}
			for i,label in ipairs(labels) do
				local mode=modes[i+1]
				local active=channels[mode] or (mode=="MIC" and mic)
				if i%2==0 then ui.SameLine() end
				if ui.Button((active and tr("停止", "Stop ") or tr("打开", "Start "))..label,D.Vec2((width-12)/2,42)) then
					if active then stop(mode); status[mode]=nil else start(mode) end
				end
			end
			for i,label in ipairs(labels) do
				local state=status[modes[i+1]]
				if state and state~="ready" and state~="closed" then
					ui.TextWrapped(label.." · "..((state=="authenticating" or state=="challenge") and tr("连接中", "Connecting") or state))
				end
			end
			if mic and #wave>0 then ui.PlotLines(tr("本机波形", "Local waveform"),wave,0,"",-1,1,D.Vec2(240,50)) end
			if frameSize then ui.Image(textureName,frameSize) end
			if channels.INPUT and channels.INPUT.state == "ready" then
				ui.Button(tr("触控板", "Touchpad"),D.Vec2(240,90))
				local pos=ui.GetMousePos()
				if ui.IsItemActive() then
					if lastPos then
						local dx,dy=math.floor(pos.x-lastPos.x),math.floor(pos.y-lastPos.y)
						if dx~=0 or dy~=0 then send("INPUT",string.format("move %d %d\n",dx,dy)) end
					end
					lastPos=pos
				else lastPos=nil end
				if ui.Button(tr("左键", "Left click")) then send("INPUT","click left\n") end
				ui.SameLine(); if ui.Button(tr("右键", "Right click")) then send("INPUT","click right\n") end
				for i, button in ipairs(inputButtons) do
					if i % 4 ~= 1 then ui.SameLine() end
					if ui.Button(button[1]) then send("INPUT", button[2] .. "\n") end
				end
				ui.InputText(tr("文本", "Text"),text)
				if ui.Button(tr("发送文本", "Send text")) and #text.text>0 and not text.text:find("[^ -~]") then send("INPUT","text "..text.text.."\n") end
			end
		end)
		return false
	end)
	attach(node, background)
	return node
end
return {open = open}
