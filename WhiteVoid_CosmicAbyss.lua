--[[
	WHITE VOID: THE COSMIC ABYSS
	LocalScript único. Coloque em StarterPlayer > StarterPlayerScripts.

	Tudo é criado por código. As texturas de fumaça, anéis e nebulosa são
	geradas em tempo real com EditableImage. Em jogo publicado, ative:
	Game Settings > Security > Allow Mesh / Image APIs.
	Sem essa opção, o script usa uma versão simplificada.

	Para sair e restaurar tudo, destrua este script.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Lighting = game:GetService("Lighting")
local UserInputService = game:GetService("UserInputService")
local AssetService = game:GetService("AssetService")

local player = Players.LocalPlayer
local MOBILE = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

---------------------------------------------------------------- CONFIGURAÇÃO
local ANCHOR = Vector3.new(0, 6000, 0)          -- onde o jogador flutua
local HOLE = ANCHOR + Vector3.new(0, 36, -300)  -- centro do buraco negro
local TAU = math.pi * 2

local QUALITY = MOBILE
	and { ring = 288, smoke = 256, rate = 0.5, stars = 140, orbit = 16, ribbons = 4 }
	or { ring = 384, smoke = 384, rate = 1, stars = 260, orbit = 30, ribbons = 6 }

-- texturas internas do próprio Roblox (não são assets externos)
local PUFF = "rbxasset://textures/particles/smoke_main.dds"
local SPARK = "rbxasset://textures/particles/sparkles_main.dds"

---------------------------------------------------------------- ESTADO
local alive = true
local rng = Random.new(7)
local connections, tweens, images, created, stashed = {}, {}, {}, {}, {}
local savedLighting = {}
local charState, folder, screen, bridge
local ringGui, bloom

local rings, lenses, waves, smoke, flares, clouds = {}, {}, {}, {}, {}, {}
local orbiters, orbitParts, orbitCFrames, ribbons, bolts = {}, {}, {}, {}, {}

---------------------------------------------------------------- UTILITÁRIOS
local function new(class, props, parent)
	local obj = Instance.new(class)
	for key, value in props do
		obj[key] = value
	end
	obj.Parent = parent
	return obj
end

local function part(props)
	local base = { Anchored = true, CanCollide = false, CanTouch = false, CanQuery = false, CastShadow = false }
	for key, value in props do
		base[key] = value
	end
	return new("Part", base, folder)
end

local function connect(signal, fn)
	table.insert(connections, signal:Connect(fn))
end

local function rgb(r, g, b)
	return Vector3.new(r, g, b)
end

local function toColor(v)
	return Color3.fromRGB(v.X, v.Y, v.Z)
end

local function smooth(a, b, x)
	local t = math.clamp((x - a) / (b - a), 0, 1)
	return t * t * (3 - 2 * t)
end

local function fbm(x, y, z)
	return math.noise(x, y, z) + 0.5 * math.noise(x * 2.1, y * 2.1, z) + 0.25 * math.noise(x * 4.3, y * 4.3, z)
end

---------------------------------------------------------------- LIMPEZA
local function releaseCharacter(returnHome)
	local state = charState
	if not state then return end
	charState = nil
	for _, obj in state.objects do
		obj:Destroy()
	end
	if state.humanoid.Parent then
		state.humanoid.PlatformStand = state.platform
		state.humanoid.CameraOffset = state.offset
	end
	if returnHome and state.root.Parent then
		state.root.AssemblyLinearVelocity = Vector3.zero
		state.character:PivotTo(state.origin)
	end
end

local function cleanup()
	if not alive then return end
	alive = false
	for _, c in connections do c:Disconnect() end
	for _, t in tweens do t:Cancel() end
	releaseCharacter(true)
	for _, obj in created do obj:Destroy() end
	for _, img in images do img:Destroy() end
	for key, value in savedLighting do Lighting[key] = value end
	for _, obj in stashed do obj.Parent = Lighting end
	if bridge then bridge.Parent = nil end
end

---------------------------------------------------------------- TEXTURAS
local editable = true

local function texture(width, height, shader)
	if not (editable and alive) then return nil end
	local ok, result = pcall(function()
		local image = AssetService:CreateEditableImage({ Size = Vector2.new(width, height) })
		local pixels = buffer.create(width * height * 4)
		local slice = os.clock()
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				local color, alpha = shader((x + 0.5) / width, (y + 0.5) / height)
				if color then
					buffer.writeu32(pixels, (y * width + x) * 4,
						math.floor(color.X) + math.floor(color.Y) * 256 + math.floor(color.Z) * 65536
						+ math.floor(math.clamp(alpha, 0, 1) * 255) * 16777216)
				end
			end
			if os.clock() - slice > 0.012 then
				task.wait()
				slice = os.clock()
			end
		end
		image:WritePixelsBuffer(Vector2.zero, image.Size, pixels)
		return image
	end)
	if ok and result then
		if not alive then
			result:Destroy()
			return nil
		end
		table.insert(images, result)
		return result
	end
	editable = false
	warn("[WhiteVoid] EditableImage indisponível, usando versão simplificada:", result)
	return nil
end

-- 5 camadas do disco de acreção (raio relativo à metade do plano)
local RINGS = {
	{ radius = 0.92, width = 0.032, a = 0.65, speed = 4, color = rgb(255, 214, 150), alt = rgb(180, 235, 225) },
	{ radius = 0.82, width = 0.055, a = 0.55, speed = -7, color = rgb(190, 228, 240), alt = rgb(255, 226, 185) },
	{ radius = 0.70, width = 0.045, a = 0.95, speed = 11, color = rgb(245, 250, 255), alt = rgb(205, 220, 255) },
	{ radius = 0.60, width = 0.080, a = 0.80, speed = -16, color = rgb(150, 190, 255), alt = rgb(225, 240, 255) },
	{ radius = 0.49, width = 0.110, a = 0.95, speed = 24, color = rgb(130, 125, 235), alt = rgb(225, 232, 255), swirl = true },
}

local function ringShader(ring, seed)
	return function(u, v)
		local dx, dy = u * 2 - 1, v * 2 - 1
		local r = math.sqrt(dx * dx + dy * dy)
		local d = (r - ring.radius) / ring.width
		if math.abs(d) > 3 or r > 1 then return nil end
		local angle = math.atan2(dy, dx)
		local n = math.noise(math.cos(angle) * 1.8 + seed, math.sin(angle) * 1.8, r * 4)
		local strength = math.clamp(0.7 + n * 1.1, 0.2, 1)
		local mix = 0.5 + 0.5 * math.sin(angle * 2 + seed + n * 3)
		if ring.swirl then
			local arm = 0.5 + 0.5 * math.sin(angle * 3 - r * 26 + n * 6)
			strength *= 0.25 + 0.75 * arm * arm
			mix = arm
		end
		local alpha = (math.exp(-d * d) + 0.18 * math.exp(-math.abs(d))) * strength * ring.a
		alpha *= 1 - smooth(0.97, 1, r)
		return ring.color:Lerp(ring.alt, mix), alpha
	end
end

local function smokeShader(seed, mirrored)
	local deep, ice, white = rgb(45, 100, 190), rgb(165, 210, 255), rgb(248, 251, 255)
	local cyan = rgb(85, 185, 220)
	return function(x, y)
		local u = mirrored and 1 - x or x -- u = 0 perto do buraco, 1 na ponta
		local v = y * 2 - 1
		local pu = u + math.noise(u * 2.3, v * 1.7, seed) * 0.35
		local pv = v + math.noise(u * 2.7, v * 1.3, seed + 7.3) * 0.85 + math.sin(u * 7 + seed) * 0.1
		local half = 0.14 + 0.4 * math.exp(-((u - 0.3) / 0.27) ^ 2)
		local envelope = math.exp(-(pv / half) ^ 2 * 1.5)
			* smooth(0, 0.16, u) * (1 - smooth(0.7, 1, u)) * (1 - smooth(0.65, 1, math.abs(v)))
		if envelope < 0.01 then return nil end

		local body = math.clamp(0.5 + fbm(pu * 4, pv * 3.5, seed + 2.1), 0, 1)
		local f1 = math.clamp(1 - math.abs(fbm(pu * 2.6, pv * 4, seed + 4.7)) * 2.2, 0, 1) ^ 5
		local f2 = math.clamp(1 - math.abs(math.noise(pu * 6, pv * 9, seed + 9.9)) * 2.4, 0, 1) ^ 7
		local density = envelope * (0.6 * body * body + 0.75 * f1 + 0.4 * f2)

		-- cauda ciano granulada nas pontas
		local tail = smooth(0.5, 0.75, u)
		if tail > 0 then
			local grain = math.clamp(0.5 + math.noise(pu * 22, pv * 16, seed) * 2.2, 0, 1)
			density *= 1 - tail * (1 - grain * 1.5)
		end

		local color = deep:Lerp(ice, smooth(0.05, 0.5, density))
			:Lerp(white, smooth(0.45, 0.95, density))
			:Lerp(cyan, tail * 0.75)
		return color, density
	end
end

local function nebulaShader(seed)
	local dark, light = rgb(6, 16, 42), rgb(34, 92, 145)
	return function(x, y)
		local dx, dy = x * 2 - 1, y * 2 - 1
		local wx = dx + math.noise(dx * 1.5, dy * 1.5, seed) * 0.6
		local wy = dy + math.noise(dx * 1.5, dy * 1.5, seed + 5.5) * 0.6
		local cloud = fbm(wx * 2.4, wy * 2.4, seed + 1.7)
		local r = math.sqrt(dx * dx + dy * dy)
		local alpha = math.clamp((cloud + 0.25) * 1.1, 0, 1) * (1 - smooth(0.3, 1, r))
		return dark:Lerp(light, math.clamp(cloud + 0.35, 0, 1)), alpha
	end
end

local function glowShader(x, y)
	local dx, dy = x * 2 - 1, y * 2 - 1
	local q = dx * dx + dy * dy
	return rgb(200, 225, 255), math.exp(-q * 5) * (1 - smooth(0.6, 1, q))
end

local function buildTextures()
	local tex = { rings = {}, smoke = {} }
	tex.glow = texture(128, 128, glowShader)
	for i, ring in RINGS do
		tex.rings[i] = texture(QUALITY.ring, QUALITY.ring, ringShader(ring, i * 3.17))
	end
	for layer = 1, 3 do
		tex.smoke[layer] = {
			texture(QUALITY.smoke, QUALITY.smoke / 2, smokeShader(layer * 11.3, true)),
			texture(QUALITY.smoke, QUALITY.smoke / 2, smokeShader(layer * 11.3 + 5.6, false)),
		}
	end
	tex.nebula = { texture(192, 192, nebulaShader(3.4)), texture(192, 192, nebulaShader(8.9)) }
	return tex
end

---------------------------------------------------------------- PLANOS VISUAIS
local function plane(name, width, height, zOffset, canvasWidth, brightness)
	local position = HOLE + Vector3.new(0, 0, zOffset)
	local holder = part({
		Name = name,
		Size = Vector3.new(width, height, 0.1),
		Transparency = 1,
		CFrame = CFrame.lookAt(position, position + Vector3.zAxis),
	})
	return new("SurfaceGui", {
		Face = Enum.NormalId.Front,
		SizingMode = Enum.SurfaceGuiSizingMode.FixedSize,
		CanvasSize = Vector2.new(canvasWidth, canvasWidth * height / width),
		LightInfluence = 0,
		Brightness = brightness,
		MaxDistance = 5000,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, holder)
end

local function sprite(gui, tex, x, y, w, h, transparency, fallbackColor)
	local label = new("ImageLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		Position = UDim2.fromScale(x, y),
		Size = UDim2.fromScale(w, h),
		ImageTransparency = transparency,
	}, gui)
	if tex then
		label.ImageContent = Content.fromObject(tex)
	else
		label.Image = PUFF
		label.ImageColor3 = fallbackColor or Color3.fromRGB(150, 190, 255)
	end
	return label
end

local function circle(gui, diameter, fill, strokeColor, thickness)
	local frame = new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(diameter, diameter),
		BorderSizePixel = 0,
		BackgroundColor3 = fill or Color3.new(),
		BackgroundTransparency = fill and 0 or 1,
	}, gui)
	new("UICorner", { CornerRadius = UDim.new(0.5, 0) }, frame)
	local stroke = new("UIStroke", {
		Color = strokeColor,
		Thickness = thickness,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, frame)
	return frame, stroke
end

---------------------------------------------------------------- AMBIENTE
local function buildEnvironment()
	local settings = {
		Ambient = Color3.fromRGB(55, 66, 100),
		OutdoorAmbient = Color3.fromRGB(35, 45, 80),
		Brightness = 0.5,
		ClockTime = 0,
		GlobalShadows = false,
		ExposureCompensation = 0,
		EnvironmentDiffuseScale = 0,
		EnvironmentSpecularScale = 0,
	}
	for key, value in settings do
		savedLighting[key] = Lighting[key]
		Lighting[key] = value
	end
	for _, child in Lighting:GetChildren() do
		if child:IsA("Sky") or child:IsA("Atmosphere") or child:IsA("PostEffect") then
			table.insert(stashed, child)
			child.Parent = nil
		end
	end

	bloom = new("BloomEffect", { Intensity = 0.4, Size = 28, Threshold = 1.15 }, Lighting)
	local grade = new("ColorCorrectionEffect", {
		Contrast = 0.12,
		Saturation = 0.08,
		TintColor = Color3.fromRGB(232, 240, 255),
	}, Lighting)
	local atmosphere = new("Atmosphere", {
		Density = 0.12,
		Color = Color3.fromRGB(10, 16, 36),
		Decay = Color3.fromRGB(4, 6, 18),
		Glare = 0,
		Haze = 0,
	}, Lighting)
	table.insert(created, bloom)
	table.insert(created, grade)
	table.insert(created, atmosphere)
end

local function buildVoid()
	-- caixa negra: esconde o mapa e o céu (sem chão, parede ou horizonte visível)
	for _, n in { Vector3.xAxis, -Vector3.xAxis, Vector3.yAxis, -Vector3.yAxis, Vector3.zAxis, -Vector3.zAxis } do
		local position = ANCHOR + n * 1000
		part({
			Size = Vector3.new(2048, 2048, 4),
			Material = Enum.Material.Neon,
			Color = Color3.new(0, 0, 0),
			CFrame = CFrame.lookAt(position, ANCHOR),
		})
	end

	for _ = 1, QUALITY.stars do
		local d = rng:NextUnitVector()
		if d.Z > 0.3 then
			d = Vector3.new(d.X, d.Y, -d.Z)
		end
		part({
			Shape = Enum.PartType.Ball,
			Size = Vector3.one * rng:NextNumber(0.6, 1.5),
			Material = Enum.Material.Neon,
			Color = Color3.fromRGB(120, 150, 220):Lerp(Color3.fromRGB(235, 245, 255), rng:NextNumber()),
			Transparency = rng:NextNumber(0.3, 0.75),
			CFrame = CFrame.new(ANCHOR + d * rng:NextNumber(650, 900)),
		})
	end

	-- luz que "vem do fenômeno" + preenchimento suave no avatar
	for _, info in {
		{ offset = Vector3.new(0, 3, -7), brightness = 3, range = 20 },
		{ offset = Vector3.new(4, 4, 8), brightness = 1.1, range = 24 },
	} do
		local holder = part({ Size = Vector3.one, Transparency = 1, CFrame = CFrame.new(ANCHOR + info.offset) })
		new("PointLight", {
			Color = Color3.fromRGB(170, 200, 255),
			Brightness = info.brightness,
			Range = info.range,
		}, holder)
	end
end

---------------------------------------------------------------- BURACO NEGRO
local function buildNebula(tex)
	local gui = plane("Nebulosa", 1100, 800, -150, 1100, 1)
	local layout = {
		{ 0.50, 0.50, 1.00, 0.75, 1 },
		{ 0.58, 0.76, 0.40, 0.70, 2 },
		{ 0.40, 0.24, 0.38, 0.62, 2 },
		{ 0.20, 0.62, 0.45, 0.50, 1 },
	}
	for i, s in layout do
		clouds[i] = sprite(gui, tex.nebula[s[5]], s[1], s[2], s[3], s[4],
			tex.nebula[s[5]] and 0.25 or 0.8, Color3.fromRGB(30, 70, 130))
	end
end

local function buildBlackHole(tex)
	-- brilho de fundo e ondas de energia
	local back = plane("Halo", 420, 420, -6, 800, 1.2)
	sprite(back, tex.glow, 0.5, 0.5, 0.8, 0.8, 0.4)
	for i = 1, 3 do
		local frame, stroke = circle(back, 0.4, nil, Color3.fromRGB(170, 210, 255), 3)
		waves[i] = { frame = frame, stroke = stroke }
	end

	-- 5 anéis independentes
	ringGui = plane("Aneis", 175, 175, 0, 700, 1.7)
	for i, ring in RINGS do
		if tex.rings[i] then
			local label = sprite(ringGui, tex.rings[i], 0.5, 0.5, 1, 1, 0)
			rings[i] = { spin = label, label = label, speed = ring.speed }
		else
			local _, stroke = circle(ringGui, ring.radius, nil, toColor(ring.color), math.max(2, ring.width * 300))
			local gradient = new("UIGradient", {
				Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, 0.05),
					NumberSequenceKeypoint.new(0.5, 0.85),
					NumberSequenceKeypoint.new(1, 0.05),
				}),
			}, stroke)
			rings[i] = { spin = gradient, speed = ring.speed * 2 }
		end
	end

	-- lente gravitacional simulada: cópias elípticas translúcidas
	for i = 1, 2 do
		if tex.rings[i] then
			lenses[i] = sprite(ringGui, tex.rings[i], 0.5, 0.5, 1.05, 0.97, 0.6)
		end
	end

	-- núcleo: círculo perfeito, preto absoluto
	local core = plane("Nucleo", 175, 175, 2, 700, 1)
	local _, rim = circle(core, 0.39, Color3.new(0, 0, 0), Color3.fromRGB(205, 225, 255), 3)
	rim.Transparency = 0.35
end

---------------------------------------------------------------- FUMAÇA
local SMOKE_LAYERS = {
	{ z = -9, speed = 0.030, alpha = 0.80, scale = 1.12 },
	{ z = 5, speed = 0.045, alpha = 0.95, scale = 1.00 },
	{ z = 10, speed = 0.065, alpha = 0.65, scale = 0.82 },
}

local function buildSmoke(tex)
	for layer, info in SMOKE_LAYERS do
		local gui = plane("Fumaca" .. layer, 900, 260, info.z, 1400, 1.4)
		for index, side in { -1, 1 } do
			-- duas cópias alternadas criam fluxo contínuo para fora
			for copy = 0, 1 do
				local label = sprite(gui, tex.smoke[layer][index], 0.5 + side * 0.27, 0.5, 0.46, 0.82, 1)
				table.insert(smoke, { label = label, side = side, info = info, phase = copy * 0.5 + layer * 0.17 })
			end
		end
	end

	local gui = plane("Claroes", 900, 260, 7, 1000, 1.6)
	for _, side in { -1, 1 } do
		table.insert(flares, sprite(gui, tex.glow, 0.5 + side * 0.17, 0.5, 0.13, 0.30, 0.3))
		table.insert(flares, sprite(gui, tex.glow, 0.5 + side * 0.13, 0.52, 0.22, 0.12, 0.3))
	end
end

---------------------------------------------------------------- PARTÍCULAS
local function fade(peak)
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.3, peak),
		NumberSequenceKeypoint.new(0.7, peak),
		NumberSequenceKeypoint.new(1, 1),
	})
end

local function emitter(parent, props)
	local base = { LightEmission = 1, LightInfluence = 0, Rotation = NumberRange.new(0, 360) }
	for key, value in props do
		base[key] = value
	end
	base.Rate *= QUALITY.rate
	local e = new("ParticleEmitter", base, parent)
	e:Emit(math.floor(base.Rate * 4))
end

local function buildParticles()
	for _, side in { -1, 1 } do
		local box = part({
			Size = Vector3.new(260, 34, 16),
			Transparency = 1,
			CFrame = CFrame.new(HOLE + Vector3.new(side * 195, 0, 16)),
		})
		local outward = side > 0 and Enum.NormalId.Right or Enum.NormalId.Left
		emitter(box, {
			Texture = PUFF,
			Color = ColorSequence.new(Color3.fromRGB(235, 245, 255), Color3.fromRGB(60, 140, 220)),
			Size = NumberSequence.new(6, 10),
			Transparency = fade(0.84),
			Lifetime = NumberRange.new(8, 12),
			Rate = 16,
			Speed = NumberRange.new(2, 6),
			RotSpeed = NumberRange.new(-12, 12),
			SpreadAngle = Vector2.new(25, 25),
			EmissionDirection = outward,
		})
		emitter(box, {
			Texture = SPARK,
			Color = ColorSequence.new(Color3.fromRGB(200, 245, 255), Color3.fromRGB(70, 190, 240)),
			Size = NumberSequence.new(1.6, 0.4),
			Transparency = fade(0.2),
			Lifetime = NumberRange.new(4, 8),
			Rate = 36,
			Speed = NumberRange.new(1, 5),
			SpreadAngle = Vector2.new(50, 50),
			EmissionDirection = outward,
		})
	end

	-- poeira cósmica ao redor do jogador
	local dust = part({ Size = Vector3.new(120, 60, 120), Transparency = 1, CFrame = CFrame.new(ANCHOR + Vector3.new(0, 4, -35)) })
	emitter(dust, {
		Texture = SPARK,
		Color = ColorSequence.new(Color3.fromRGB(175, 210, 255)),
		Size = NumberSequence.new(0.18),
		Transparency = fade(0.3),
		Lifetime = NumberRange.new(6, 10),
		Rate = 34,
		Speed = NumberRange.new(0.2, 1),
		SpreadAngle = Vector2.new(180, 180),
	})
end

---------------------------------------------------------------- ENERGIA
local function buildEnergy()
	local palette = {
		Color3.fromRGB(235, 245, 255),
		Color3.fromRGB(120, 200, 255),
		Color3.fromRGB(160, 140, 255),
		Color3.fromRGB(255, 220, 165),
	}
	for i = 1, QUALITY.orbit do
		local color = palette[(i - 1) % #palette + 1]
		local o = {
			radius = rng:NextNumber(46, 125),
			angle = rng:NextNumber(0, TAU),
			squash = rng:NextNumber(0.75, 1),
			depth = rng:NextNumber(3, 14),
		}
		o.speed = 90 / o.radius ^ 1.2
		local start = HOLE + Vector3.new(math.cos(o.angle) * o.radius, math.sin(o.angle) * o.radius * o.squash, o.depth)
		local dot = part({
			Shape = Enum.PartType.Ball,
			Size = Vector3.one * 0.9,
			Material = Enum.Material.Neon,
			Color = color,
			CFrame = CFrame.new(start),
		})
		local a0 = new("Attachment", { Position = Vector3.new(0, 0.5, 0) }, dot)
		local a1 = new("Attachment", { Position = Vector3.new(0, -0.5, 0) }, dot)
		new("Trail", {
			Attachment0 = a0,
			Attachment1 = a1,
			Color = ColorSequence.new(color),
			Transparency = NumberSequence.new(0.25, 1),
			Lifetime = 1.4,
			LightEmission = 1,
			LightInfluence = 0,
			FaceCamera = true,
		}, dot)
		orbiters[i], orbitParts[i] = o, dot
	end

	local hub = part({ Size = Vector3.one, Transparency = 1, CFrame = CFrame.new(HOLE + Vector3.new(0, 0, 13)) })
	local upright = CFrame.Angles(0, 0, math.pi / 2)
	for i = 1, QUALITY.ribbons do
		local side = i % 2 == 0 and 1 or -1
		local y = rng:NextNumber(-50, 50)
		local a0 = new("Attachment", { CFrame = CFrame.new(side * rng:NextNumber(55, 85), y * 0.3, 0) * upright }, hub)
		local a1 = new("Attachment", { CFrame = CFrame.new(side * rng:NextNumber(260, 420), y, rng:NextNumber(-8, 8)) * upright }, hub)
		ribbons[i] = new("Beam", {
			Attachment0 = a0,
			Attachment1 = a1,
			Width0 = 1.4,
			Width1 = 0.3,
			Segments = 24,
			Color = ColorSequence.new(Color3.fromRGB(235, 248, 255), Color3.fromRGB(70, 170, 255)),
			LightEmission = 1,
			LightInfluence = 0,
			FaceCamera = true,
		}, hub)
	end

	for i = 1, 10 do
		bolts[i] = part({
			Size = Vector3.new(0.4, 0.4, 1),
			Material = Enum.Material.Neon,
			Color = Color3.fromRGB(190, 225, 255),
			Transparency = 1,
			CFrame = CFrame.new(HOLE),
		})
	end
end

---------------------------------------------------------------- PERSONAGEM
local function placeCharacter(character)
	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not (alive and humanoid and root) then return end
	releaseCharacter(false)

	-- aparência do avatar não é alterada: só posição e pose
	local state = {
		character = character,
		humanoid = humanoid,
		root = root,
		origin = root.CFrame,
		platform = humanoid.PlatformStand,
		offset = humanoid.CameraOffset,
	}
	humanoid.PlatformStand = true
	humanoid.CameraOffset = Vector3.new(0, 2, 0)
	character:PivotTo(CFrame.new(ANCHOR))
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero

	local attachment = new("Attachment", {}, root)
	state.hold = new("AlignPosition", {
		Mode = Enum.PositionAlignmentMode.OneAttachment,
		Attachment0 = attachment,
		Position = ANCHOR,
		MaxForce = 1e9,
		Responsiveness = 40,
	}, root)
	local turn = new("AlignOrientation", {
		Mode = Enum.OrientationAlignmentMode.OneAttachment,
		Attachment0 = attachment,
		CFrame = CFrame.identity,
		MaxTorque = 1e9,
		Responsiveness = 40,
	}, root)
	state.objects = { state.hold, turn, attachment }
	charState = state

	-- enquadramento inicial; depois a câmera continua livre
	local minZoom, maxZoom = player.CameraMinZoomDistance, player.CameraMaxZoomDistance
	player.CameraMaxZoomDistance = 21
	player.CameraMinZoomDistance = 21
	local focus = ANCHOR + Vector3.new(0, 3.5, 0)
	for _ = 1, 4 do
		RunService.RenderStepped:Wait()
		workspace.CurrentCamera.CFrame = CFrame.lookAt(focus + Vector3.new(0, 0, 21), focus)
	end
	player.CameraMaxZoomDistance = maxZoom
	player.CameraMinZoomDistance = minZoom
end

---------------------------------------------------------------- ANIMAÇÃO
local clock, nextRibbon, nextBolt, boltLife = 0, 0, 2, 0

local function strike()
	local start = rng:NextNumber(0, TAU)
	local previous
	for i = 0, #bolts do
		local angle = start + i * 0.07
		local radius = 83 + rng:NextNumber(-7, 10)
		local point = HOLE + Vector3.new(math.cos(angle) * radius, math.sin(angle) * radius, 4)
		if previous then
			bolts[i].Size = Vector3.new(0.4, 0.4, (point - previous).Magnitude)
			bolts[i].CFrame = CFrame.lookAt((point + previous) / 2, point)
		end
		previous = point
	end
end

local function animate(dt)
	clock += dt
	local t = clock

	if charState then
		charState.hold.Position = ANCHOR + Vector3.new(0, math.sin(t * 1.1) * 0.5, 0)
	end

	-- efeitos atrás da câmera não são atualizados
	local camera = workspace.CurrentCamera.CFrame
	if camera.LookVector:Dot((HOLE - camera.Position).Unit) < -0.6 then return end

	for i, o in orbiters do
		o.angle += o.speed * dt
		orbitCFrames[i] = CFrame.new(HOLE + Vector3.new(
			math.cos(o.angle) * o.radius, math.sin(o.angle) * o.radius * o.squash, o.depth))
	end
	workspace:BulkMoveTo(orbitParts, orbitCFrames, Enum.BulkMoveMode.FireCFrameChanged)

	for i, ring in rings do
		ring.spin.Rotation = (t * ring.speed) % 360
		if ring.label then
			local k = 1 + 0.015 * math.sin(t * 1.6 + i * 1.4)
			ring.label.Size = UDim2.fromScale(k, k)
			ring.label.ImageTransparency = 0.07 + 0.07 * math.sin(t * 2.1 + i)
		end
	end

	for i, lens in lenses do
		local k = math.sin(t * 0.7 + i * 2) * 0.03
		lens.Rotation = (t * (i == 1 and 9 or -6)) % 360
		lens.Size = UDim2.fromScale(1.05 + k, 0.97 - k)
	end

	for i, wave in waves do
		local p = (t * 0.13 + i / 3) % 1
		wave.frame.Size = UDim2.fromScale(0.39 + p * 0.6, 0.39 + p * 0.6)
		wave.stroke.Transparency = 0.65 + 0.35 * p
	end

	for _, s in smoke do
		local info = s.info
		local p = (t * info.speed + s.phase) % 1
		local weight = math.sin(p * math.pi) ^ 2
		local grow = info.scale * (0.93 + 0.14 * p) * (1 + 0.025 * math.sin(t * 0.5 + s.phase * 9))
		s.label.Position = UDim2.fromScale(
			0.5 + s.side * (0.035 + 0.23 * grow + (p - 0.5) * 0.035),
			0.5 + math.sin(t * 0.23 + s.phase * 7) * 0.015)
		s.label.Size = UDim2.fromScale(0.46 * grow, 0.82 * grow)
		s.label.Rotation = math.sin(t * 0.17 + s.phase * 5) * 1.6
		s.label.ImageTransparency = 1 - info.alpha * weight
	end

	for i, flare in flares do
		flare.ImageTransparency = 0.3 + 0.15 * math.sin(t * 1.3 + i * 1.9)
	end

	for i, cloud in clouds do
		cloud.Rotation = math.sin(t * 0.03 + i * 2) * 4
	end

	for i, beam in ribbons do
		beam.CurveSize0 = math.sin(t * 0.35 + i * 1.7) * 35
		beam.CurveSize1 = math.cos(t * 0.28 + i) * 35
	end

	if t >= nextRibbon then
		nextRibbon = t + 0.05
		for i, beam in ribbons do
			local c = 0.12 + ((t * 0.25 + i * 0.37) % 1) * 0.76
			beam.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 1),
				NumberSequenceKeypoint.new(c - 0.08, 0.85),
				NumberSequenceKeypoint.new(c, 0.25),
				NumberSequenceKeypoint.new(c + 0.08, 0.85),
				NumberSequenceKeypoint.new(1, 1),
			})
		end
	end

	nextBolt -= dt
	if nextBolt <= 0 then
		nextBolt = rng:NextNumber(1.5, 4)
		boltLife = 0.25
		strike()
	end
	boltLife = math.max(0, boltLife - dt)
	local transparency = 1
	if boltLife > 0 then
		transparency = rng:NextNumber() < 0.3 and 0.85 or 1 - boltLife * 3.4
	end
	for _, bolt in bolts do
		bolt.Transparency = transparency
	end
end

local function pulse(object, seconds, goal)
	local info = TweenInfo.new(seconds, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
	local tween = TweenService:Create(object, info, goal)
	tween:Play()
	table.insert(tweens, tween)
end

---------------------------------------------------------------- INÍCIO
local function main()
	-- encerra uma execução anterior antes de começar
	local old = player:FindFirstChild("WhiteVoidBridge")
	if old then
		pcall(old.Invoke, old)
		old:Destroy()
	end
	bridge = new("BindableFunction", { Name = "WhiteVoidBridge" }, player)
	bridge.OnInvoke = cleanup
	connect(script.Destroying, cleanup)

	screen = new("ScreenGui", {
		Name = "WhiteVoidFade",
		IgnoreGuiInset = true,
		DisplayOrder = 1000,
		ResetOnSpawn = false,
	}, player:WaitForChild("PlayerGui"))
	table.insert(created, screen)
	local cover = new("TextLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(),
		BorderSizePixel = 0,
		Text = "Abrindo o abismo…",
		TextColor3 = Color3.fromRGB(170, 200, 255),
		TextSize = 20,
		Font = Enum.Font.Gotham,
	}, screen)

	local tex = buildTextures()
	if not alive then return end

	folder = new("Folder", { Name = "WhiteVoid" }, workspace)
	table.insert(created, folder)
	buildEnvironment()
	buildVoid()
	buildNebula(tex)
	buildBlackHole(tex)
	buildSmoke(tex)
	buildParticles()
	buildEnergy()

	connect(player.CharacterRemoving, function()
		releaseCharacter(false)
	end)
	connect(player.CharacterAdded, function(character)
		task.wait(0.3)
		if alive then
			placeCharacter(character)
		end
	end)
	if player.Character then
		placeCharacter(player.Character)
	end
	if not alive then return end

	connect(RunService.RenderStepped, animate)
	pulse(bloom, 3.2, { Intensity = 0.6 })
	pulse(ringGui, 2.4, { Brightness = 2.2 })

	local reveal = TweenService:Create(cover, TweenInfo.new(2, Enum.EasingStyle.Sine),
		{ BackgroundTransparency = 1, TextTransparency = 1 })
	reveal.Completed:Once(function()
		screen:Destroy()
	end)
	reveal:Play()
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
	warn("[WhiteVoid] " .. tostring(err))
	cleanup()
end
