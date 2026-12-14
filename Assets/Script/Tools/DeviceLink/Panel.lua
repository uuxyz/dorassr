local D = require("Dora")
local ui = require("ImGui")
local panel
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
	if not pcall(require, "dora.audio_input") then
		local node = D.Node()
		panel = node
		node:schedule(function()
			ui.Begin("Device Link", {"AlwaysAutoResize"}, function()
				ui.Text("当前平台未提供原生设备接口 / Native device I/O unavailable")
				if ui.Button("关闭 / Close") then node:removeFromParent(true) end
			end)
			return false
		end)
		attach(node, background)
		return node
	end
	local protocol = require("Tools.DeviceLink.Protocol")
	local audio = require("dora.audio_input")
	local camera = require("dora.camera_input")
	local motion = require("dora.motion")
	local image = require("dora.image")
	local node = D.Node()
	panel = node
	local host, pin, text = D.Buffer(80), D.Buffer(10), D.Buffer(250)
	local channels, status, wave = {}, {}, {}
	local mic, lens, sensor, lastPos, frameSize
	local cameraAck, motionAck, decoding, generation = true, true, false, 0
	local header, parts, remaining = "", {}, 0
	local textureName = "__dora_device_link_screen.png"
	local inputButtons = {
		{"上滚", "scroll 1"}, {"下滚", "scroll -1"}, {"回车", "key enter"},
		{"退格", "key backspace"}, {"Tab", "key tab"}, {"Esc", "key esc"},
		{"↑", "key up"}, {"↓", "key down"}, {"←", "key left"}, {"→", "key right"},
	}
	local modes = {"PAIR", "INPUT", "MIC", "SCREEN", "CAMERA", "MOTION"}

	local scanner, scanPending, scanStatus, preview, previewPending
	local nextFrame = 0
	local now = require("socket").gettime
	local function stopScan()
		if scanner then camera.close(scanner) end
		scanner, scanPending, preview, previewPending = nil, false, nil, false
	end

	local function stop(mode)
		if channels[mode] then channels[mode]:close(); channels[mode] = nil end
		if mode == "MIC" and mic then audio.close(mic); mic = nil end
		if mode == "CAMERA" and lens then camera.close(lens); lens = nil end
		if mode == "MOTION" and sensor then motion.close(sensor); sensor = nil end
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
		channels[mode], status[mode] = link, err or "连接中"
		if not link then return end
		if mode == "MIC" then mic, err = audio.open(48000, 1)
		elseif mode == "CAMERA" then stopScan(); lens, err = camera.open(); cameraAck = true
		elseif mode == "MOTION" then sensor, err = motion.open("accelerometer"); motionAck = true end
		if err then stop(mode); status[mode] = err end
	end

	local function showFrame(png)
		if decoding then return end
		decoding = true
		local current = generation
		image.decodePng(png, function(texture)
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
					stop("SCREEN"); status.SCREEN = "无效帧长度"; return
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
		local jpeg, state, _, rotation = camera.read(scanner)
		if not jpeg then
			if state ~= "opening" and state ~= "running" then scanStatus=state; stopScan() end
			return
		end
		if #jpeg > 2*1024*1024 then return end
		local active = scanner
		if not previewPending then
			previewPending = true
			image.decodeJpeg(jpeg, rotation or 0, function(texture)
				if scanner ~= active then return end
				previewPending = false
				if texture then preview = texture end
			end)
		end
		if scanPending then return end
		scanPending = true
		image.readQrJpeg(jpeg,function(payload)
			if scanner ~= active then return end
			scanPending = false
			if not payload then return end
			local ip,code = payload:match("^DORALINK:1:([%d.]+):(%d+)$")
			if ip and #ip <= 15 and #code == 8 then
				host.text, pin.text = ip, code
				scanStatus = nil
				stopScan()
				for _, mode in ipairs(modes) do stop(mode); status[mode]=nil end
				start("PAIR")
			else
				scanStatus = "请扫描掌机「手机连接」中的二维码"
			end
		end)
	end

	local function tick()
		scan()
		for _, mode in ipairs(modes) do
			local c = channels[mode]
			if c then
				local data = c:poll()
				status[mode] = c.error or c.state
				if data and #data > 0 then
					if mode == "SCREEN" then frame(data)
					elseif mode == "CAMERA" then cameraAck = true
					elseif mode == "MOTION" then motionAck = true end
				end
				if c.state == "error" or c.state == "closed" or c.state == "paired" then
					-- Keep local recording alive after loss of the network.
					if mode == "MIC" then channels.MIC = nil else stop(mode) end
				end
			end
		end
		if mic then
			local phase, pcm = audio.read(mic)
			if phase == "error" then status.MIC = pcm; stop("MIC")
			elseif pcm and #pcm >= 2 then
				wave = {}
				local stride = 2*math.max(1,math.floor(#pcm/256))
				for i=1,#pcm-1,stride do wave[#wave+1] = string.unpack("<i2",pcm,i)/32768 end
				if channels.MIC and channels.MIC.stream.queued < 19200 then send("MIC",pcm) end
			end
		end
		if lens and cameraAck then
			local jpeg,w,h = camera.read(lens)
			if jpeg and w <= 1280 and h <= 1280 and #jpeg <= 512*1024 then
				if send("CAMERA",string.pack(">I4",#jpeg)..jpeg) then cameraAck = false end
			elseif not jpeg and w ~= "opening" and w ~= "running" then status.CAMERA=w; stop("CAMERA") end
		end
		if sensor and motionAck then
			local ok,x,y,z = pcall(motion.read,sensor)
			if not ok then status.MOTION=x; stop("MOTION")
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
		ui.Begin("连接掌机", {"NoResize","NoCollapse","NoMove","NoSavedSettings"}, function()
			local width = ui.GetContentRegionAvail().x
			if scanner then
				if ui.Button("返回", D.Vec2(78,36)) then stopScan(); scanStatus=nil; return end
				ui.SameLine(); ui.Text("扫描配对码")
				ui.TextWrapped("将掌机「手机连接」页面的二维码放进取景画面。")
				if preview then
					local scale = math.min(width / preview.width, math.max(32,ui.GetContentRegionAvail().y-36) / preview.height)
					local w = preview.width * scale
					ui.SetCursorPosX(ui.GetCursorPosX() + (width-w)/2)
					ui.ImageTexture(preview,D.Vec2(w,preview.height*scale))
				else ui.Text("正在打开摄像头…") end
				if scanStatus then ui.TextWrapped(scanStatus) end
				return
			end
			local paired = status.PAIR == "paired"
			if ui.Button("关闭",D.Vec2(78,36)) then node:removeFromParent(true); return end
			ui.SameLine()
			ui.Text(paired and ("已配对 · "..host.text) or "掌机配对")
			ui.Separator()
			if not paired then ui.TextWrapped("在掌机打开「手机连接」，扫描屏幕上的二维码。") end
			if ui.Button(paired and "扫码切换掌机" or "扫描掌机二维码", D.Vec2(width,46)) then
				stop("CAMERA")
				scanner,scanStatus=camera.open()
			end
			if scanStatus then ui.TextWrapped(scanStatus) end
			if not paired then
				if status.PAIR then
					local states = {challenge="正在连接掌机…", authenticating="正在验证配对码…",
						["handshake timeout"]="连接超时，请确认两台设备在同一局域网。",["invalid PIN or mode"]="请输入八位数字配对码。"}
					ui.TextWrapped(states[status.PAIR] or status.PAIR)
				end
				if ui.CollapsingHeader("手动输入地址和配对码") then
					ui.SetNextItemWidth(width*0.62); ui.InputText("掌机 IP", host)
					ui.SetNextItemWidth(width*0.62); ui.InputText("配对码",pin,{"Password","CharsDecimal"})
					if ui.Button("连接掌机",D.Vec2(width,40)) then start("PAIR") end
				end
				return
			end
			ui.Spacing(); ui.Text("设备功能")
			local labels={"键盘与触控板","麦克风","掌机画面","手机摄像头","加速度计"}
			for i,label in ipairs(labels) do
				local mode=modes[i+1]
				local active=channels[mode] or (mode=="MIC" and mic)
				if i%2==0 then ui.SameLine() end
				if ui.Button((active and "停止" or "打开")..label,D.Vec2((width-12)/2,42)) then
					if active then stop(mode); status[mode]=nil else start(mode) end
				end
			end
			for i,label in ipairs(labels) do
				local state=status[modes[i+1]]
				if state and state~="ready" and state~="closed" then
					ui.TextWrapped(label.." · "..((state=="authenticating" or state=="challenge") and "连接中" or state))
				end
			end
			if mic and #wave>0 then ui.PlotLines("本机波形",wave,0,"",-1,1,D.Vec2(240,50)) end
			if frameSize then ui.Image(textureName,frameSize) end
			if channels.INPUT and channels.INPUT.state == "ready" then
				ui.Button("触控板",D.Vec2(240,90))
				local pos=ui.GetMousePos()
				if ui.IsItemActive() then
					if lastPos then
						local dx,dy=math.floor(pos.x-lastPos.x),math.floor(pos.y-lastPos.y)
						if dx~=0 or dy~=0 then send("INPUT",string.format("move %d %d\n",dx,dy)) end
					end
					lastPos=pos
				else lastPos=nil end
				if ui.Button("左键") then send("INPUT","click left\n") end
				ui.SameLine(); if ui.Button("右键") then send("INPUT","click right\n") end
				for i, button in ipairs(inputButtons) do
					if i % 4 ~= 1 then ui.SameLine() end
					if ui.Button(button[1]) then send("INPUT", button[2] .. "\n") end
				end
				ui.InputText("文本",text)
				if ui.Button("发送文本") and #text.text>0 and not text.text:find("[^ -~]") then send("INPUT","text "..text.text.."\n") end
			end
		end)
		return false
	end)
	attach(node, background)
	return node
end
return {open = open}
