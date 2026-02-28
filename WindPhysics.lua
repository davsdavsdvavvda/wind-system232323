local WindPhysics = {}

-- ============================================================================
-- GLOBAL WIND FIELD (Baseline)
-- ============================================================================

local GlobalWind = {
	velocity = Vector3.new(15, 0, 5), -- studs/sec
	updated = 0,
}

-- Constants
local AIR_DENSITY = 0.0012 -- kg/m³ (sea level)
local GRAVITY = 196.2 -- studs/sec²
local UPDATE_RATE = 0.016 -- ~60 FPS

-- ============================================================================
-- WIND VOLUME DATA STRUCTURE
-- ============================================================================

local WindVolumes = {}
local WindVolumeCount = 0

WindPhysics.WindVolumeTemplate = {
	cframe = CFrame.new(),
	size = Vector3.new(10, 10, 10),
	strength = 10, -- studs/sec
	turbulence = 0.5,
	priority = 0,
	falloff = 1.0, -- 0 = hard edge, 1 = smooth falloff
	projectileTypes = { "all" }, -- "bullet", "rocket", "grenade", "all"
}

-- ============================================================================
-- UTILITY: Point Inside Box
-- ============================================================================

local function pointInsideBox(pos, vol)
	local relPos = vol.cframe:VectorToObjectSpace(pos)
	local halfSize = vol.size / 2
	
	return math.abs(relPos.X) <= halfSize.X
		and math.abs(relPos.Y) <= halfSize.Y
		and math.abs(relPos.Z) <= halfSize.Z
end

-- ============================================================================
-- UTILITY: Smooth Falloff (Distance-based)
-- ============================================================================

local function distanceFalloff(pos, vol)
	if vol.falloff <= 0 then return 1.0 end
	
	local relPos = vol.cframe:VectorToObjectSpace(pos)
	local halfSize = vol.size / 2
	
	-- Find closest point on box edge
	local dx = math.max(0, math.abs(relPos.X) - halfSize.X)
	local dy = math.max(0, math.abs(relPos.Y) - halfSize.Y)
	local dz = math.max(0, math.abs(relPos.Z) - halfSize.Z)
	
	local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
	local falloff = math.exp(-distance * vol.falloff)
	
	return falloff
end

-- ============================================================================
-- SAMPLING WIND (Optimized)
-- ============================================================================

local function sampleWind(pos, projectileType)
	projectileType = projectileType or "bullet"
	local wind = GlobalWind.velocity:Clone()
	
	for i = 1, WindVolumeCount do
		local vol = WindVolumes[i]
		
		-- Check if projectile type matches
		local typeMatch = false
		for _, ptype in ipairs(vol.projectileTypes) do
			if ptype == "all" or ptype == projectileType then
				typeMatch = true
				break
			end
		end
		
		if typeMatch and pointInsideBox(pos, vol) then
			local falloff = distanceFalloff(pos, vol)
			local volumeWind = vol.cframe.LookVector * vol.strength * falloff
			wind = wind + volumeWind
		end
	end
	
	return wind
end

WindPhysics.sampleWind = sampleWind

-- ============================================================================
-- TURBULENCE (Optional but Realistic)
-- ============================================================================

local function turbulence(time, scale, seed)
	seed = seed or 0
	return Vector3.new(
		math.noise(time + seed, 0, 0),
		math.noise(0, time + seed, 0),
		math.noise(0, 0, time + seed)
	) * scale
end

WindPhysics.turbulence = turbulence

-- ============================================================================
-- COMPUTE DRAG (Correct Physics)
-- ============================================================================

local function computeDrag(velocity, wind, Cd, area, mass)
	local airVel = velocity - wind
	local speed = airVel.Magnitude
	
	if speed < 0.001 then return Vector3.zero end
	
	local dragMag = 0.5 * AIR_DENSITY * speed * speed * Cd * area
	local dragForce = -airVel.Unit * dragMag
	
	return dragForce
end

WindPhysics.computeDrag = computeDrag

-- ============================================================================
-- COMPUTE WIND FORCE
-- ============================================================================

local function computeWindForce(position, velocity, projectile, time)
	local wind = sampleWind(position, projectile.type)
	local drag = computeDrag(velocity, wind, projectile.Cd, projectile.area, projectile.mass)
	
	-- Add turbulence for long-flight projectiles
	local useTurbulence = projectile.type == "rocket" or projectile.type == "grenade"
	if useTurbulence and projectile.turbulenceScale and projectile.turbulenceScale > 0 then
		local turb = turbulence(time, projectile.turbulenceScale, projectile.id or 0)
		drag = drag + turb
	end
	
	return drag
end

WindPhysics.computeWindForce = computeWindForce

-- ============================================================================
-- GLOBAL WIND MANAGEMENT
-- ============================================================================

function WindPhysics:SetGlobalWind(velocity)
	GlobalWind.velocity = velocity
	GlobalWind.updated = tick()
end

function WindPhysics:GetGlobalWind()
	return GlobalWind.velocity:Clone()
end

function WindPhysics:AddWindVolume(cframe, size, strength, turbulence, projectileTypes, falloff, priority)
	WindVolumeCount = WindVolumeCount + 1
	WindVolumes[WindVolumeCount] = {
		cframe = cframe,
		size = size,
		strength = strength,
		turbulence = turbulence or 0.5,
		falloff = falloff or 1.0,
		priority = priority or 0,
		projectileTypes = projectileTypes or { "all" },
	}
	return WindVolumeCount
end

function WindPhysics:RemoveWindVolume(index)
	if WindVolumes[index] then
		table.remove(WindVolumes, index)
		WindVolumeCount = WindVolumeCount - 1
	end
end

function WindPhysics:ClearWindVolumes()
	WindVolumes = {}
	WindVolumeCount = 0
end

function WindPhysics:GetWindVolumes()
	return WindVolumes
end

-- ============================================================================
-- PROJECTILE PHYSICS ENGINE
-- ============================================================================

local function integrateProjectile(projectile, dt, wind)
	local gravity = Vector3.new(0, -GRAVITY, 0)
	local windForce = wind / projectile.mass
	
	-- Total acceleration
	local acceleration = gravity + windForce
	
	-- Simple Euler integration
	projectile.velocity = projectile.velocity + (acceleration * dt)
	projectile.position = projectile.position + (projectile.velocity * dt)
	
	return projectile.position, projectile.velocity
end

WindPhysics.integrateProjectile = integrateProjectile

-- ============================================================================
-- BATCH PROCESSING (Parallel-safe)
-- ============================================================================

function WindPhysics:ProcessProjectiles(projectiles, dt)
	-- This runs on main thread, caches wind data
	local processedData = {}
	
	for i, proj in ipairs(projectiles) do
		local wind = sampleWind(proj.position, proj.type)
		local windForce = computeWindForce(proj.position, proj.velocity, proj, tick())
		
		processedData[i] = {
			position = proj.position,
			velocity = proj.velocity,
			windForce = windForce,
			wind = wind,
			mass = proj.mass,
			type = proj.type,
		}
	end
	
	return processedData
end

return WindPhysics
