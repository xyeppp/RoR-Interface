--------------------------------------------------------------------------------
-- RoR_SoR - State of Realm
--
-- Shows the live state of every open RvR zone: objective ownership and capture
-- timers, keep ownership, door and lord health, supply, claiming guild, zone
-- population and AAO, plus fortress, city siege and locked pairing panels.
--
-- The server pushes one JSON status packet per open zone into hidden chat
-- channel 9, several times a second in total. Almost all of those packets say
-- nothing new: the campaign runs in every zone at once while the players are
-- concentrated in one of them, so the rest report the same idle state over and
-- over. Three rules keep that cheap:
--
--   1. A packet whose text is identical to the last one for that zone is
--      dropped before it is parsed. Only the zone id is pulled out first, with
--      a single pattern match.
--   2. A packet for a zone the settings say we do not draw is dropped after
--      reading its tier, again before parsing.
--   3. Anything that survives is parsed once and then diffed field by field
--      against the values already on screen. A window call is only made for a
--      value that actually changed.
--
-- The per-frame handler follows the same idea: it walks short lists of things
-- that are actually counting down, and re-lays-out the stack only when the set
-- of windows, the scale or the spacing changes.
--------------------------------------------------------------------------------

if not RoR_SoR then RoR_SoR = {} end

local S = RoR_SoR_Static
local Json = RoR_SoR_Json

--------------------------------------------------------------------------------
-- Cached globals
--
-- Every one of these is a hash lookup in the global table at each use, and the
-- update paths below touch them thousands of times a minute.
--------------------------------------------------------------------------------

local DoesWindowExist			= DoesWindowExist
local CreateWindowFromTemplate	= CreateWindowFromTemplate
local DestroyWindow				= DestroyWindow
local WindowSetShowing			= WindowSetShowing
local WindowGetShowing			= WindowGetShowing
local WindowSetScale			= WindowSetScale
local WindowGetScale			= WindowGetScale
local WindowSetAlpha			= WindowSetAlpha
local WindowGetAlpha			= WindowGetAlpha
local WindowSetDimensions		= WindowSetDimensions
local WindowGetDimensions		= WindowGetDimensions
local WindowClearAnchors		= WindowClearAnchors
local WindowAddAnchor			= WindowAddAnchor
local WindowSetTintColor		= WindowSetTintColor
local WindowSetOffsetFromParent	= WindowSetOffsetFromParent
local WindowSetId				= WindowSetId
local WindowStartAlphaAnimation	= WindowStartAlphaAnimation
local WindowStopAlphaAnimation	= WindowStopAlphaAnimation
local LabelSetText				= LabelSetText
local LabelSetTextColor			= LabelSetTextColor
local LabelGetTextDimensions	= LabelGetTextDimensions
local ButtonSetText				= ButtonSetText
local DynamicImageSetTexture	= DynamicImageSetTexture
local DynamicImageSetTextureSlice = DynamicImageSetTextureSlice
local DynamicImageSetTextureOrientation = DynamicImageSetTextureOrientation
local CircleImageSetFillParams	= CircleImageSetFillParams
local StatusBarSetMaximumValue	= StatusBarSetMaximumValue
local StatusBarSetCurrentValue	= StatusBarSetCurrentValue
local StatusBarSetForegroundTint = StatusBarSetForegroundTint
local StatusBarSetBackgroundTint = StatusBarSetBackgroundTint
local GetZoneName				= GetZoneName
local GetKeepName				= GetKeepName
local GetObjectiveName			= GetObjectiveName
local GetCampaignZoneData		= GetCampaignZoneData
local towstring					= towstring
local tostring					= tostring
local tonumber					= tonumber
local smatch					= string.match
local sfind						= string.find
local wsgsub					= wstring.gsub
local wsmatch					= wstring.match
local mfloor					= math.floor
local mabs						= math.abs
local pairs						= pairs
local ipairs					= ipairs
local type						= type

local RealmColors		= S.RealmColors
local FlagTexture		= S.FlagTexture
local FlagTextureDefault = S.FlagTextureDefault
local FlagBGTexture		= S.FlagBGTexture
local FlagBGTextureDefault = S.FlagBGTextureDefault
local KeepTexture		= S.KeepTexture
local KeepTextureDefault = S.KeepTextureDefault
local StateKey			= S.StateKey
local Forts				= S.Forts
local ZoneNames			= S.ZoneNames

--------------------------------------------------------------------------------
-- Constants
--------------------------------------------------------------------------------

local VERSION			= 127	-- kept at the live value so existing settings survive
local VERSION_TEXT		= L"2.0.0"

local ZONE_LIFETIME		= 10	-- seconds a zone window survives without an update
local CAMPAIGN_POLL		= 2		-- seconds between campaign/city polls
local FLOATER_LIFETIME	= 2.5	-- seconds a floating +/- number stays up
local SOR_CHANNEL		= 65	-- chat filter id of the hidden status channel

local POPPER_FADE_IN	= 0.3
local POPPER_FADE_OUT	= 0.3

local SEND_BEGIN		= 1
local SEND_FINISH		= 2

local MAIN_WINDOW		= "RoR_SoR_Main_Window"
local POPPER_WINDOW		= "RoR_SoR_Popper"
local DOOR_WINDOW		= "RoR_SoR_DoorPercentage"

-- Pulled out of the raw packet before anything else is done with it.
local ZONE_ID_PATTERN	= '"zoneId":(%d+)'
local TIER_PATTERN		= '"tier":(%d+)'

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

-- zoneKey (the zone id as a string) -> zone record. See NewZone().
local zones = {}

-- Zones whose objective capture timers are ticking, and zones with a stage
-- timer (fortresses and city sieges). Both are kept as flat arrays so the
-- per-frame handler never walks the full zone table.
local timedZones = {}
local timedCount = 0

-- Floating "+15" / "-4" windows, keyed by window name -> remaining seconds.
local floaters = {}
local floaterCount = 0		-- number of live floaters, so the loop can be skipped
local floaterSequence = 0	-- unique suffix; a random one collides and leaks windows

-- Pairing / city siege panels are driven by polling rather than by packets.
-- The window key is kept alongside so the per-frame countdown never rebuilds it.
local pairings =
{
	[1]		= {key="P_1"},
	[2]		= {key="P_2"},
	[3]		= {key="P_3"},
	[161]	= {key="P_161"},
	[162]	= {key="P_162"},
}

-- How many pairing or city status panels are open, so the countdown loop can be
-- skipped outright while none are (which is the default).
local pairingPanels = 0

local initialised		= false
local mainScale			= 1
local mainAlpha			= 1
local stackDirty		= true
local visibilityDirty	= true
local windowsVisible	= false
local combatIconShown	= false
local wasInCombat		= false
local wasInScenario		= false
local hasReloaded		= false
local lastMouseOverName	= ""
local doorLabelValue	= nil
local doorShowing		= false
local popperShowing		= false

-- Ordered scratch list reused by the stacker; keeping it around stops the array
-- part being reallocated on every relayout.
local stackOrder = {}

RoR_SoR.Lines = {}
RoR_SoR.KeepStatus = {}

-- The siege window reads door health out of this table while aiming.
SiegeWeaponGolfFireWindow.KeepInfo = {}

--------------------------------------------------------------------------------
-- Small helpers
--------------------------------------------------------------------------------

local function SetPairText(name, nameBG, text)
	LabelSetText(name, text)
	LabelSetText(nameBG, text)
end

local function SetPairShowing(name, nameBG, showing)
	WindowSetShowing(name, showing)
	WindowSetShowing(nameBG, showing)
end

-- Banner offset. A hidden banner still reserves its slot, the label just moves.
local function GetBannerOffset()
	if RoR_SoR.Settings.DrawBanner then return -3 else return 6 end
end

-- Pairing a zone belongs to: 1 elves, 2 empire/chaos, 3 greenskin/dwarf.
local function GetPairingForZone(zoneId)
	if zoneId >= 200 then
		return 1
	elseif zoneId >= 100 then
		return 2
	end
	return 3
end

-- Objective and guild names are shortened to their initials when they will not
-- fit: "The Maw of Dawn" -> "TMD".
local function ShortenName(text)
	local short = wsgsub(text, L" of ", L"")
	short = wsgsub(short, L"%s", L"")
	short = wsgsub(short, L"%l*", L"")
	short = wsgsub(short, L"'", L"")
	return wsmatch(short, L"([^^]+)^?.*") or L""
end

-- Same, but keeps a leading capital per word for claim tags: guild names arrive
-- in mixed case and are title-cased first so the initials survive.
local function TitleCaseHelper(first, rest)
	return first:upper()..rest:lower()
end

local function ShortenGuildName(name)
	local titled = towstring((name:gsub("(%a)([%w_']*)", TitleCaseHelper)))
	local short = wsgsub(titled, L" of ", L"O")
	short = wsgsub(short, L"%s", L"")
	short = wsgsub(short, L"%l*", L"")
	return wsmatch(short, L"([^^]+)^?.*") or L""
end

-- Creates one of the floating numbers that fly off a keep when its door takes
-- damage or its supply ticks up.
local function ShowFloatingNumber(parent, text, color, offsetY)
	floaterSequence = floaterSequence + 1
	local name = "SoR_Number_Window"..floaterSequence

	CreateWindowFromTemplate(name, "Number_Window_Template", parent)
	if offsetY then
		WindowSetOffsetFromParent(name, 0, offsetY)
	end
	WindowStartAlphaAnimation(name, 1, 1.0, 0.0, 1.5, true, 1.5, 0)
	LabelSetText(name.."Label", text)
	LabelSetText(name.."LabelBG", text)
	if color then
		LabelSetTextColor(name.."Label", color.r, color.g, color.b)
	end
	WindowSetScale(name, mainScale)

	floaters[name] = FLOATER_LIFETIME
	floaterCount = floaterCount + 1
end

-- Reports a health or supply change as a floating number, if it moved.
local function ShowDelta(parent, oldValue, newValue, offsetY)
	if oldValue == newValue or oldValue == nil then return end

	if newValue < oldValue then
		ShowFloatingNumber(parent, L"-"..towstring(oldValue - newValue), DefaultColor.ORANGE, offsetY)
	else
		ShowFloatingNumber(parent, L"+"..towstring(newValue - oldValue), DefaultColor.GREEN, offsetY)
	end
end

--------------------------------------------------------------------------------
-- Window name tables
--
-- Window names are pure string concatenation, and the live addon rebuilt every
-- one of them on every packet - roughly two hundred per zone update. They only
-- depend on the zone id, so they are built once when the window is created.
--------------------------------------------------------------------------------

local function BuildObjectiveNames(base, count)
	local list = {}
	for i = 1, count do
		local boBase = base.."BO"..i
		list[i] =
		{
			base		= boBase,
			flag		= boBase.."Flag",
			flagBG		= boBase.."FlagBG",
			timer		= boBase.."TIMER",
			timerBG		= boBase.."TIMER_BG",
			location	= boBase.."Location",
		}
	end
	return list
end

local function BuildKeepNames(base, index)
	local keepBase	= base.."KEEP"..index
	local claimBase	= base.."CLAIM_WINDOW"..index

	return
	{
		base			= keepBase,
		icon			= keepBase.."KEEPICON",
		glow			= keepBase.."KEEPGLOW",
		rank			= keepBase.."KEEPRANK",
		ram				= keepBase.."RAM",
		innerDoor		= keepBase.."KEEPDOOR1",
		outerDoor		= keepBase.."KEEPDOOR2",
		lord			= keepBase.."LORD_ICON",
		health			= keepBase.."HEALTH",
		healthBG		= keepBase.."HEALTH_BG",
		hpBar			= keepBase.."HPBAR",
		hpBarFill		= keepBase.."HPBARBAR",
		progress		= keepBase.."PROGRESS",
		progressFill	= keepBase.."PROGRESSBAR",
		progressBlink	= keepBase.."PROGRESSBLINK",
		safe			= keepBase.."SAFE",
		safeTimer		= keepBase.."SAFETIMER",
		safeTimerBG		= keepBase.."SAFETIMERBG",
		safeCircle		= keepBase.."SAFECircle",
		claimWindow		= claimBase,
		claimButton		= claimBase.."BUTTON",
		claimRelease	= claimBase.."BUTTON2",
		claimText		= claimBase.."TEXT",
		claimTextBG		= claimBase.."TEXT_BG",
		claimProxy		= claimBase.."TEXTPROXY",
	}
end

-- Names shared by every panel type.
local function BuildCommonNames(base)
	return
	{
		base			= base,
		bg				= base.."BG",
		-- The frame wrapper carries the panel alpha; the image inside it is
		-- what gets tinted.
		frame			= base.."Background2",
		background		= base.."Background2Background2",
		banner			= base.."Banner",
		bannerMid		= base.."BannerMid",
		bannerLabel		= base.."_BannerLabel",
		bannerLabelBG	= base.."_BannerLabel_BG",
		timer			= base.."_TIMER",
		timerBG			= base.."_TIMER_BG",
		health			= base.."_HEALTH",
		healthBG		= base.."_HEALTH_BG",
		stage			= base.."_STAGE",
		stageBG			= base.."_STAGE_BG",
	}
end

local function BuildRealmNames(base)
	local w = BuildCommonNames(base)

	w.lockTint		= base.."LockTint"
	w.lockedText	= base.."LockedText"
	w.aao			= base.."AAO"
	w.aaoBG			= base.."AAO_BG"
	w.pop			= base.."POP"
	w.popOrder		= base.."POPOrder"
	w.popOrderBG	= base.."POPOrder_BG"
	w.popDestro		= base.."POPDestro"
	w.popDestroBG	= base.."POPDestro_BG"
	w.vp			= base.."VP"
	w.vpBanner		= base.."VPBanner"
	w.vpOrderBar	= base.."VPORDERBAR"
	w.vpDestroBar	= base.."VPDESTROBAR"
	w.vpPctOrder	= base.."VPPERCENT_ORDER"
	w.vpPctOrderBG	= base.."VPPERCENT_ORDER_BG"
	w.vpPctDestro	= base.."VPPERCENT_DESTRO"
	w.vpPctDestroBG	= base.."VPPERCENT_DESTRO_BG"
	w.bo			= BuildObjectiveNames(base, 4)
	w.keeps			= {BuildKeepNames(base, 1), BuildKeepNames(base, 2)}

	return w
end

local function BuildFortNames(base)
	local w = BuildCommonNames(base)

	w.bo			= BuildObjectiveNames(base, 5)
	w.keepIcon		= base.."KEEP1KEEPICON"
	w.keepDoor		= base.."KEEP1KEEPDOOR1"
	w.lord			= base.."LORD"
	w.lordBanner	= base.."LORDBanner"
	w.lordLeftBar	= base.."LORDLEFTBAR"
	w.lordRightBar	= base.."LORDRIGHTBAR"
	w.popAttack		= base.."POP_INFO_ATTACK_Label_Attack"
	w.popAttackBG	= base.."POP_INFO_ATTACK_Label_AttackBG"
	w.popDefend		= base.."POP_INFO_ATTACK_Label_Defend"
	w.popDefendBG	= base.."POP_INFO_ATTACK_Label_DefendBG"
	w.waitAttack	= base.."POP_INFO_WAIT_Label_Attack"
	w.waitAttackBG	= base.."POP_INFO_WAIT_Label_AttackBG"
	w.waitDefend	= base.."POP_INFO_WAIT_Label_Defend"
	w.waitDefendBG	= base.."POP_INFO_WAIT_Label_DefendBG"

	return w
end

local function BuildCityNames(base)
	local w = BuildCommonNames(base)

	w.flames		= base.."Flames"
	w.rank			= base.."CITY_RANK"
	w.victorBanner	= base.."VictorBanner"
	w.stageInfo		= base.."_STAGE_INFO"
	w.stageInfoBG	= base.."_STAGE_INFO_BG"
	w.orderWins		= base.."Order_Wins"
	w.orderWinsBG	= base.."Order_Wins_BG"
	w.destroWins	= base.."Destro_Wins"
	w.destroWinsBG	= base.."Destro_Wins_BG"
	w.orderSymbol	= base.."Order-Symbol"
	w.destroSymbol	= base.."Destro-Symbol"

	return w
end

local function BuildPairingNames(base)
	local w = BuildCommonNames(base)

	w.status		= base.."_STATUS"
	w.statusBG		= base.."_STATUS_BG"
	w.smallLock		= base.."_SmallLock"
	w.zoneIcons		= {base.."InfoZone1", base.."InfoZone2", base.."InfoZone3"}
	w.fortIcons		= {base.."InfoFort1", base.."InfoFort2"}

	return w
end

local function BuildCityStatusNames(base)
	local w = BuildCommonNames(base)

	w.cityRating	= base.."CityRating"
	w.lock			= base.."Lock"
	w.lockStatus	= base.."Lock_STATUS"
	w.lockStatusBG	= base.."Lock_STATUS_BG"

	return w
end

--------------------------------------------------------------------------------
-- Zone records
--------------------------------------------------------------------------------

-- Wipes every cached display value so the next apply pass writes all of them.
-- Used when a setting changes what the panels are supposed to show.
local function ResetZoneCache(zone)
	zone.bo				= {{}, {}, {}, {}, {}}
	zone.keeps			= {{}, {}}
	zone.pop			= {}
	zone.zoneLocked		= nil
	zone.stage			= nil
	zone.health			= nil
	zone.healthText		= nil
	zone.shownWhole		= nil
	zone.bannerText		= nil
	zone.vpOrder		= nil
	zone.vpDestro		= nil
	zone.attackers		= nil
	zone.defenders		= nil
	zone.waitAttack		= nil
	zone.waitDefend		= nil
	zone.cityStage		= nil
	zone.cityRank		= nil
	zone.cityInstances	= nil
	zone.cityOrderWins	= nil
	zone.cityDestroWins	= nil
	zone.pairingRealm	= nil
end

local function NewZone(zoneKey, zoneId, kind, tier, names)
	local zone =
	{
		key			= zoneKey,
		id			= zoneId,
		kind		= kind,
		tier		= tier,
		w			= names,
		expire		= ZONE_LIFETIME,
		timers		= {},		-- objective index -> seconds left
		safeTimers	= {},		-- keep index -> seconds left
		guilds		= nil,
	}

	ResetZoneCache(zone)
	zones[zoneKey] = zone
	stackDirty = true

	if kind == "pairing" or kind == "citystatus" then
		pairingPanels = pairingPanels + 1
	end

	return zone
end

local function DestroyZone(zoneKey)
	local zone = zones[zoneKey]
	if not zone then return end

	if DoesWindowExist(zone.w.base) then
		DestroyWindow(zone.w.base)
	end

	if zone.kind == "pairing" or zone.kind == "citystatus" then
		pairingPanels = pairingPanels - 1
	end

	zones[zoneKey] = nil
	stackDirty = true
end

-- Zones sort by tier, highest first, then by id so that two zones of the same
-- tier keep a stable order instead of swapping places between relayouts.
local function CompareZones(a, b)
	if a.tier ~= b.tier then
		return a.tier > b.tier
	end
	return a.id < b.id
end

function RoR_SoR.Restack()
	local count = 0

	for _, zone in pairs(zones) do
		count = count + 1
		stackOrder[count] = zone
	end
	for i = #stackOrder, count + 1, -1 do
		stackOrder[i] = nil
	end

	table.sort(stackOrder, CompareZones)

	local interfaceScale = SystemData.Settings.Interface.globalUiScale
	local offset = RoR_SoR.Settings.Offset
	local stackUp = (RoR_SoR.Settings.StackDir == 1)
	local total = 0

	for i = 1, count do
		local name = stackOrder[i].w.base
		local _, height = WindowGetDimensions(name)

		WindowSetScale(name, mainScale)
		height = ((height + offset) * mainScale) / interfaceScale
		total = total + height

		WindowClearAnchors(name)
		if stackUp then
			WindowAddAnchor(name, "bottom", MAIN_WINDOW, "top", 0, total - height)
		else
			WindowAddAnchor(name, "top", MAIN_WINDOW, "bottom", 0, height - total)
		end
	end

	if RoR_SoR.Settings.Enabled then
		WindowSetTintColor("RoR_SoR_ButtonBtn", 255, 255, 255)
	else
		WindowSetTintColor("RoR_SoR_ButtonBtn", 125, 125, 125)
	end

	stackDirty = false
end

-- Applies the banner offset and the background/banner visibility settings. Only
-- called when one of those settings changes, or when a window is created.
local function ApplyChrome(zone)
	local w = zone.w
	local drawBanner = RoR_SoR.Settings.DrawBanner or false

	WindowClearAnchors(w.banner)
	WindowAddAnchor(w.banner, "top", w.base, "top", 0, GetBannerOffset())
	WindowSetShowing(w.banner, drawBanner)

	WindowSetAlpha(w.frame, mainAlpha)

	if DoesWindowExist(w.bg) then
		WindowSetAlpha(w.bg, 0.3 * mainAlpha)
		WindowSetShowing(w.bg, RoR_SoR.Settings.DrawBackground or false)
	end
end

local function ApplyChromeToAll()
	for _, zone in pairs(zones) do
		ApplyChrome(zone)
	end
end

--------------------------------------------------------------------------------
-- Timer bookkeeping
--------------------------------------------------------------------------------

-- Rebuilds the short list of zones the per-frame handler has to visit.
local function RebuildTimedZones()
	timedCount = 0

	for _, zone in pairs(zones) do
		local active = false

		for _ in pairs(zone.timers) do
			active = true
			break
		end

		if not active then
			for _, remaining in pairs(zone.safeTimers) do
				if remaining > 0 and remaining < 600 then
					active = true
					break
				end
			end
		end

		if active then
			timedCount = timedCount + 1
			timedZones[timedCount] = zone
		end
	end

	for i = #timedZones, timedCount + 1, -1 do
		timedZones[i] = nil
	end
end

--------------------------------------------------------------------------------
-- Objectives
--------------------------------------------------------------------------------

-- Draws one objective flag. `cache` holds what is currently on screen for this
-- slot, so an objective that has not moved costs four comparisons.
local function ApplyObjective(zone, index, objective, showNames)
	local cache	= zone.bo[index]
	local names	= zone.w.bo[index]
	local state	= objective.state
	local owner	= objective.realm
	local id	= objective.id

	if cache.state ~= state or cache.owner ~= owner then
		local key = StateKey(state, owner)

		if state == S.BO_STATE_CAPPING then
			if cache.state ~= S.BO_STATE_CAPPING then
				-- Pulse while the flag is being taken.
				WindowStartAlphaAnimation(names.flag, Window.AnimationType.LOOP, 1.0, 0.2, 0.5, false, 0.0, 0)
				WindowSetDimensions(names.flag, 31, 31)
				cache.flagHeight = 31
			end
			local color = S.CappingRealmColors[owner + 1]
			LabelSetTextColor(names.timer, color.r, color.g, color.b)
		else
			if cache.state == S.BO_STATE_CAPPING then
				WindowStopAlphaAnimation(names.flag)
				WindowSetDimensions(names.flag, 31, 31)
				cache.flagHeight = 31
			end
			local color = RealmColors[owner + 1]
			LabelSetTextColor(names.timer, color.r, color.g, color.b)
		end

		DynamicImageSetTexture(names.flag, FlagTexture[key] or FlagTextureDefault[owner], 31, 31)
		DynamicImageSetTexture(names.flagBG, FlagBGTexture[key] or FlagBGTextureDefault[owner], 31, 31)

		cache.state = state
		cache.owner = owner
	end

	-- The label carries the objective name while no capture timer is running;
	-- the per-frame handler swaps in the countdown when there is one.
	if cache.id ~= id or cache.showNames ~= showNames then
		local text = L""
		if showNames and id ~= 0 then
			text = ShortenName(towstring(GetObjectiveName(id)))
		end
		SetPairText(names.timer, names.timerBG, text)

		cache.id = id
		cache.name = text
		cache.showNames = showNames
	end

	-- A capture timer takes the label over while it runs; the objective name
	-- goes back when it stops.
	local timer = objective.timer
	if timer > 0 and timer < 300 then
		zone.timers[index] = timer
	else
		zone.timers[index] = nil

		if cache.shownWhole ~= nil then
			SetPairText(names.timer, names.timerBG, cache.name or L"")
			cache.shownWhole = nil

			if cache.flagHeight ~= nil and cache.flagHeight ~= 31 then
				WindowSetDimensions(names.flag, 31, 31)
			end
			cache.flagHeight = nil
		end
	end

	return state
end

local function ApplyObjectives(zone, objectives)
	local showNames	= RoR_SoR.Settings.ShowBONames and true or false
	local threeOnly	= S.ThreeObjectiveZones[zone.id]
	local count		= threeOnly and 3 or 4
	local locked	= threeOnly and 1 or 0

	for i = 1, count do
		local objective = objectives[i]
		if objective then
			local state = ApplyObjective(zone, i, objective, showNames)
			if state == 6 or state == S.BO_STATE_LOCKED then
				locked = locked + 1
			end
		end
	end

	-- All four objectives locked means the whole zone is locked. The live addon
	-- only ever wrote the locked caption and never cleared it, which left the
	-- text sitting on top of a zone that had since reopened.
	local allLocked = (locked == 4)
	if zone.zoneLocked ~= allLocked then
		LabelSetText(zone.w.lockedText, allLocked and S.TextZoneLocked or L"")
		WindowSetShowing(zone.w.lockTint, allLocked)
		zone.zoneLocked = allLocked
	end
end

--------------------------------------------------------------------------------
-- Keeps
--------------------------------------------------------------------------------

-- Everything needed to decide whether the local player may claim a keep. Read
-- once per packet instead of once per keep.
local function GetClaimContext()
	local objectives = GetActiveObjectivesData()
	local active = objectives and objectives[1]

	local context =
	{
		-- Compared against the guild name out of the packet, so keep it narrow.
		guildName	= tostring(GameData.Guild.m_GuildName),
		canClaim	= GuildWindowTabAdmin.GetGuildCommandPermission(
							SystemData.GuildPermissons.CLAIM_KEEP,
							GuildWindowTabAdmin.GetLocalMemberTitleNumber()),
	}

	if active and active.isKeep then
		context.keepName		= tostring(active.name)
		context.controllingRealm	= tonumber(active.controllingRealm)
	end

	return context
end

-- True when the player is standing in this keep, it is unclaimed, safe and
-- held by their realm, and their guild rank allows claiming.
local function CanClaimKeep(zone, keepId, state, claim, context)
	if not context.canClaim or not context.keepName then return false end
	if claim ~= nil then return false end
	if state ~= S.KEEP_STATE_SAFE then return false end
	if context.controllingRealm ~= GameData.Player.realm then return false end

	local playerZone = ZoneNames[GameData.Player.zone]
	playerZone = playerZone and playerZone[1] or GameData.Player.zone
	if playerZone ~= zone.id then return false end

	return context.keepName == tostring(GetKeepName(keepId))
end

-- Supply bar plus the floating "+n" when it ticks up.
local function ApplyKeepSupply(cache, names, percent)
	if cache.supply == percent then return end

	if percent == nil then
		WindowSetShowing(names.progress, false)
		cache.supply = nil
		return
	end

	WindowSetShowing(names.progress, true)
	WindowSetShowing(names.progressFill, percent > 0)

	if cache.supply and cache.supply < percent then
		WindowStartAlphaAnimation(names.progressBlink, 1, 1.0, 0.0, 1.5, true, 0.0, 0)
		ShowFloatingNumber(names.progress, L"+"..towstring(percent - cache.supply), nil, nil)
	end

	-- The bar track is a fixed size from the template, so read it once.
	if not cache.barWidth then
		cache.barWidth, cache.barHeight = WindowGetDimensions(names.progress)
	end
	WindowSetDimensions(names.progressFill, mabs(percent * cache.barWidth / 100), cache.barHeight)

	cache.supply = percent
end

-- Countdown ring shown while a keep is on its post-capture safe timer.
local function ApplySafeCircle(names, remaining)
	CircleImageSetFillParams(names.safeCircle, 90, 360 - ((remaining / 60) * 36))
end

local function ApplyKeepSafeTimer(zone, index, cache, names, remaining)
	local showing = (remaining > 0)

	if cache.safeShowing ~= showing then
		WindowSetShowing(names.safe, showing)
		cache.safeShowing = showing
	end

	zone.safeTimers[index] = remaining

	if showing then
		local whole = mfloor(remaining + 0.5)
		if cache.safeWhole ~= whole then
			SetPairText(names.safeTimer, names.safeTimerBG, TimeUtils.FormatTimeCondensed(remaining))
			cache.safeWhole = whole
		end
		ApplySafeCircle(names, remaining)
	end
end

-- The claim tag under a keep: guild name if claimed, keep name or "UnClaimed"
-- if not, plus the claim / release buttons.
local function ApplyKeepClaim(zone, cache, names, keep, context)
	local claim		= keep.claimedByGuild
	local owner		= keep.realm
	local claimable	= CanClaimKeep(zone, keep.id, keep.status, claim, context)
	local mine		= (claim ~= nil and claim == context.guildName and context.canClaim) or false

	if cache.claimable ~= claimable or cache.mine ~= mine then
		WindowSetShowing(names.claimButton, claimable)
		WindowSetShowing(names.claimRelease, mine)
		SetPairShowing(names.claimText, names.claimTextBG, not claimable and not mine)

		cache.claimable = claimable
		cache.mine = mine
	end

	if cache.claimKeepId ~= keep.id then
		WindowSetId(names.claimRelease, keep.id)
		cache.claimKeepId = keep.id
	end

	local showUnclaimed	= RoR_SoR.Settings.ShowUnclaimed and true or false
	local showNames		= RoR_SoR.Settings.ShowBONames and true or false

	if cache.claim == claim and cache.claimOwner == owner
		and cache.showUnclaimed == showUnclaimed and cache.claimShowNames == showNames then
		return
	end

	if claim then
		local text = L"<"..towstring(claim)..L">"

		-- The proxy label is off-screen and only used to measure the full name.
		LabelSetText(names.claimProxy, text)
		local width = LabelGetTextDimensions(names.claimProxy)
		if width >= 110 then
			text = L"<"..ShortenGuildName(claim)..L">"
		end

		SetPairText(names.claimText, names.claimTextBG, text)

		local color = RealmColors[owner + 1]
		LabelSetTextColor(names.claimText, color.r, color.g, color.b)
		WindowSetShowing(names.glow, true)
	else
		local text = L""
		if showUnclaimed then
			text = showNames and towstring(GetKeepName(keep.id)) or L"UnClaimed"
		end

		SetPairText(names.claimText, names.claimTextBG, text)

		local color = RealmColors[1]
		LabelSetTextColor(names.claimText, color.r, color.g, color.b)
		WindowSetShowing(names.glow, false)
	end

	cache.claim = claim
	cache.claimOwner = owner
	cache.showUnclaimed = showUnclaimed
	cache.claimShowNames = showNames
end

-- Health readout for whatever part of the keep is currently under attack.
local function ApplyKeepHealth(zone, index, cache, names, keep)
	local state	= keep.status

	local value, text, showBar

	if state == S.KEEP_STATE_OUTER then
		value = keep.outerPercentage
		showBar = (value > 0)
		text = showBar and (towstring(value)..L"%") or L""
	elseif state == S.KEEP_STATE_INNER then
		value = keep.innerPercentage
		showBar = (value > 0)
		text = showBar and (towstring(value)..L"%") or L""
	elseif state == S.KEEP_STATE_LORD then
		value = keep.keepLordPercentage
		showBar = true
		text = towstring(value)..L"%"
	elseif state == S.KEEP_STATE_CAPTURED then
		showBar = false
		text = L"Captured"
	elseif state == S.KEEP_STATE_LOCKED then
		showBar = false
		text = L"Locked"
	else
		showBar = false
		text = L""
	end

	if cache.state ~= state then
		-- Start or stop the pulse on whichever part is being hit.
		if state == S.KEEP_STATE_SAFE then
			WindowStopAlphaAnimation(names.innerDoor)
			WindowStopAlphaAnimation(names.outerDoor)
			WindowStopAlphaAnimation(names.lord)
		elseif state == S.KEEP_STATE_OUTER then
			WindowStartAlphaAnimation(names.outerDoor, Window.AnimationType.LOOP, 1.0, 0.0, 0.5, false, 0.0, 0)
		elseif state == S.KEEP_STATE_INNER then
			WindowStartAlphaAnimation(names.innerDoor, Window.AnimationType.LOOP, 1.0, 0.0, 0.5, false, 0.0, 0)
		elseif state == S.KEEP_STATE_LORD then
			WindowStartAlphaAnimation(names.lord, Window.AnimationType.LOOP, 1.0, 0.0, 0.5, false, 0.0, 0)
		end

		WindowSetShowing(names.lord, state == S.KEEP_STATE_LORD)
	end

	if cache.state ~= state or cache.healthValue ~= value then
		SetPairText(names.health, names.healthBG, text)
		RoR_SoR.KeepStatus[zone.key][index] = text

		WindowSetShowing(names.hpBar, showBar)

		if showBar then
			if not cache.hpWidth then
				cache.hpWidth, cache.hpHeight = WindowGetDimensions(names.hpBar)
			end
			WindowSetDimensions(names.hpBarFill, mabs(value * cache.hpWidth / 100), cache.hpHeight)
		end

		-- Only the part under attack floats damage numbers, and only while the
		-- same part stays under attack.
		if value and cache.state == state then
			ShowDelta(names.health, cache.healthValue, value, -25)
		end

		cache.state = state
		cache.healthValue = value
	end
end

local function ApplyKeep(zone, index, keep, context)
	local cache = zone.keeps[index]
	local names = zone.w.keeps[index]

	local owner	= keep.realm
	local state	= keep.status
	local rank	= keep.rank

	if cache.owner ~= owner or cache.iconState ~= state then
		DynamicImageSetTexture(names.icon, KeepTexture[StateKey(state, owner)] or KeepTextureDefault[owner], 42, 42)
		DynamicImageSetTexture(names.lord, S.KeepLordIcon[owner] or S.KeepLordIcon[1], 22, 22)
		cache.owner = owner
		cache.iconState = state
	end

	if cache.rank ~= rank then
		DynamicImageSetTextureSlice(names.rank, S.KeepRankSlice[rank] or S.KeepRankSlice[1])
		WindowSetShowing(names.rank, rank > 0)
		cache.rank = rank
	end

	-- Door icons. The inner door slides across when the outer one is gone.
	local inner = keep.innerPercentage
	local outer = keep.outerPercentage

	if cache.innerShowing ~= (inner > 0) then
		cache.innerShowing = (inner > 0)
		WindowSetShowing(names.innerDoor, cache.innerShowing)
	end

	if cache.outerShowing ~= (outer > 0) then
		cache.outerShowing = (outer > 0)
		WindowSetShowing(names.outerDoor, cache.outerShowing)

		WindowClearAnchors(names.innerDoor)
		WindowAddAnchor(names.innerDoor, "topleft", names.base, "topleft", cache.outerShowing and 10 or 20, 28)
	end

	-- A ram parked at the gate.
	local siege = GetKeepData(keep.id)
	local ramShowing = (siege and siege.siege and siege.siege[1] and siege.siege[1].current > 0) or false
	if cache.ramShowing ~= ramShowing or (ramShowing and cache.ramOwner ~= owner) then
		if ramShowing then
			DynamicImageSetTextureSlice(names.ram, S.RamSlice[owner] or S.RamSlice[1])
			cache.ramOwner = owner
		end
		WindowSetShowing(names.ram, ramShowing)
		cache.ramShowing = ramShowing
	end

	ApplyKeepHealth(zone, index, cache, names, keep)
	ApplyKeepSupply(cache, names, keep.currentResourcePercent)
	ApplyKeepSafeTimer(zone, index, cache, names, keep.safeTimer or 0)
	ApplyKeepClaim(zone, cache, names, keep, context)

	cache.id		= keep.id
	cache.claimName	= keep.claimedByGuild
end

--------------------------------------------------------------------------------
-- Population and AAO
--------------------------------------------------------------------------------

local function ApplyPopulation(zone, data)
	local cache		= zone.pop
	local asNumbers	= RoR_SoR.Settings.AAONumbers and true or false
	local order		= data.orderPopulation
	local destro	= data.destructionPopulation

	if cache.order ~= order or cache.destro ~= destro or cache.asNumbers ~= asNumbers then
		local orderText, destroText

		if asNumbers then
			orderText = S.PopulationRanges[order] or towstring(order)
			destroText = S.PopulationRanges[destro] or towstring(destro)
		else
			orderText = towstring(order)
			destroText = towstring(destro)
		end

		SetPairText(zone.w.popOrder, zone.w.popOrderBG, orderText)
		SetPairText(zone.w.popDestro, zone.w.popDestroBG, destroText)

		cache.order = order
		cache.destro = destro
		cache.asNumbers = asNumbers
		cache.orderText = orderText
		cache.destroText = destroText
	end

	local aaoRealm	= data.aaoRealm
	local aaoMulti	= data.aaoMultiplier

	if cache.aaoRealm ~= aaoRealm or cache.aaoMulti ~= aaoMulti then
		local showing = (aaoRealm > 0 and aaoMulti > 0)

		if showing then
			local color = RealmColors[aaoRealm + 1]
			LabelSetTextColor(zone.w.aao, color.r, color.g, color.b)
			SetPairText(zone.w.aao, zone.w.aaoBG, towstring(aaoMulti)..L"%")
		end
		SetPairShowing(zone.w.aao, zone.w.aaoBG, showing)

		cache.aaoRealm = aaoRealm
		cache.aaoMulti = aaoMulti
	end
end

-- Tier 1 pairings show the campaign victory point split instead of keeps.
local function ApplyVictoryPoints(zone)
	local art = S.T1VictoryPoints[zone.id] or S.T1VictoryPointsDefault
	local campaign = GetCampaignZoneData(art.zone)
	if not campaign or not campaign.controlPoints then return end

	local order		= campaign.controlPoints[1]
	local destro	= campaign.controlPoints[2]

	if zone.vpOrder ~= order then
		StatusBarSetCurrentValue(zone.w.vpOrderBar, order)
		SetPairText(zone.w.vpPctOrder, zone.w.vpPctOrderBG, towstring(order * 2)..L"%")
		zone.vpOrder = order
	end

	if zone.vpDestro ~= destro then
		StatusBarSetCurrentValue(zone.w.vpDestroBar, destro)
		SetPairText(zone.w.vpPctDestro, zone.w.vpPctDestroBG, towstring(destro * 2)..L"%")
		zone.vpDestro = destro
	end
end

--------------------------------------------------------------------------------
-- Zone window creation
--------------------------------------------------------------------------------

local function BannerTextForZone(zoneId, tier)
	if tier == 4 then
		return towstring(GetZoneName(zoneId))
	end

	local pair = ZoneNames[zoneId]
	if not pair then
		return towstring(GetZoneName(zoneId))
	end

	return towstring(GetZoneName(pair[1]))..S.Separator..towstring(GetZoneName(pair[2]))
end

local function SetBanner(zone, text)
	if zone.bannerText == text then return end

	SetPairText(zone.w.bannerLabel, zone.w.bannerLabelBG, text)
	local width = LabelGetTextDimensions(zone.w.bannerLabel)
	WindowSetDimensions(zone.w.bannerMid, width, 40)

	zone.bannerText = text
end

-- Creates the campaign zone panel and everything about it that never changes.
local function CreateRealmZone(zoneKey, zoneId, tier)
	local base = "SoR_"..zoneKey
	CreateWindowFromTemplate(base, "RoR_SoR_RealmTemplate", "Root")

	local campaign = GetCampaignZoneData(zoneId)
	local sortTier = (campaign and campaign.tierId) or tier
	local zone = NewZone(zoneKey, zoneId, "realm", sortTier, BuildRealmNames(base))

	local w = zone.w

	LabelSetTextColor(w.bannerLabel, 255, 255, 255)
	SetBanner(zone, BannerTextForZone(zoneId, tier))

	DynamicImageSetTextureSlice(w.bg, S.PairingPortrait[GetPairingForZone(zoneId)])
	WindowSetTintColor(w.background, 175, 175, 175)

	-- Claim buttons never change their caption.
	for i = 1, 2 do
		ButtonSetText(w.keeps[i].claimButton, L"[CLAIM KEEP]")
		ButtonSetText(w.keeps[i].claimRelease, L"[RELEASE KEEP]")
		WindowSetShowing(w.keeps[i].claimProxy, false)
	end

	if tier == 1 then
		-- Tier 1 has no keeps, but does have the victory point bars.
		WindowSetShowing(w.keeps[1].base, false)
		WindowSetShowing(w.keeps[2].base, false)
		WindowSetShowing(w.keeps[1].claimWindow, false)
		WindowSetShowing(w.keeps[2].claimWindow, false)
		WindowSetShowing(w.pop, true)

		local art = S.T1VictoryPoints[zoneId] or S.T1VictoryPointsDefault
		DynamicImageSetTexture(w.vpBanner, art.texture, 296, 128)

		StatusBarSetMaximumValue(w.vpOrderBar, 100)
		StatusBarSetForegroundTint(w.vpOrderBar, RealmColors[2].r, RealmColors[2].g, RealmColors[2].b)
		StatusBarSetMaximumValue(w.vpDestroBar, 100)
		StatusBarSetForegroundTint(w.vpDestroBar, RealmColors[3].r, RealmColors[3].g, RealmColors[3].b)

		if S.ThreeObjectiveZones[zoneId] then
			WindowSetShowing(w.bo[4].base, false)
		end
	else
		WindowSetShowing(w.vp, false)
	end

	RoR_SoR.KeepStatus[zoneKey] = {L"", L""}

	ApplyChrome(zone)
	WindowSetShowing(base, windowsVisible)

	return zone
end

--------------------------------------------------------------------------------
-- Status packets
--------------------------------------------------------------------------------

-- Publishes door and lord health for the siege weapon aiming window. Indexed by
-- the realm that is attacking, which is the realm that does not own the keep.
local function PublishKeepInfo(zoneId, keep1, keep2)
	local info = SiegeWeaponGolfFireWindow.KeepInfo[zoneId]
	if not info then
		info = {}
		SiegeWeaponGolfFireWindow.KeepInfo[zoneId] = info
	end

	local first = info[keep2.realm]
	if not first then
		first = {}
		info[keep2.realm] = first
	end
	first[S.KEEP_STATE_OUTER]	= keep1.outerPercentage
	first[S.KEEP_STATE_INNER]	= keep1.innerPercentage
	first[S.KEEP_STATE_LORD]	= keep1.keepLordPercentage
	first.State					= keep1.status

	local second = info[keep1.realm]
	if not second then
		second = {}
		info[keep1.realm] = second
	end
	second[S.KEEP_STATE_OUTER]	= keep2.outerPercentage
	second[S.KEEP_STATE_INNER]	= keep2.innerPercentage
	second[S.KEEP_STATE_LORD]	= keep2.keepLordPercentage
	second.State				= keep2.status

	-- Drop an entry left over from before an ownership flip.
	for realm in pairs(info) do
		if realm ~= keep1.realm and realm ~= keep2.realm then
			info[realm] = nil
		end
	end
end

-- Applies a decoded SoRStatus packet to a zone panel.
local function ApplyStatus(zone, data)
	zone.expire = ZONE_LIFETIME

	ApplyObjectives(zone, data.objectives)
	ApplyPopulation(zone, data)

	if data.tier == 1 then
		ApplyVictoryPoints(zone)
		zone.orderPop	= zone.pop.orderText
		zone.destroPop	= zone.pop.destroText
		zone.statusTier	= 1
		return
	end

	local keeps = data.keeps
	local keep1, keep2 = keeps[1], keeps[2]
	if not keep1 or not keep2 then return end

	PublishKeepInfo(zone.id, keep1, keep2)

	local context = GetClaimContext()
	ApplyKeep(zone, 1, keep1, context)
	ApplyKeep(zone, 2, keep2, context)

	-- Guild list behind the population tooltip.
	local guilds = data.guilds
	zone.guilds = (guilds and guilds[1]) and guilds or nil

	zone.orderPop	= zone.pop.orderText
	zone.destroPop	= zone.pop.destroText
	zone.statusTier	= data.tier
end

--
-- Entry point for a SOR_STATUS packet. `text` is the whole chat line.
--
function RoR_SoR.OnStatusPacket(text)
	local zoneKey = smatch(text, ZONE_ID_PATTERN)
	if not zoneKey then return end

	local zone = zones[zoneKey]

	-- Nothing has changed since the last packet for this zone. This is the
	-- common case by a wide margin: idle zones repeat the same payload.
	if zone and zone.raw == text then
		zone.expire = ZONE_LIFETIME
		return
	end

	-- Fortress zones belong to the SOR_F feed. The live addon tried to put the
	-- zone population onto the fortress panel here, but the labels it wrote to
	-- were removed from the template long ago, so the attempt only ever raised
	-- an error and abandoned the rest of the update.
	if Forts[tonumber(zoneKey)] then
		if zone then
			zone.expire = ZONE_LIFETIME
		end
		return
	end

	-- Read the tier before parsing so a zone the settings hide costs one match.
	local tier = tonumber(smatch(text, TIER_PATTERN))
	if not tier then return end

	local settings = RoR_SoR.Settings
	local wanted = (tier == 1 and settings.ShowT1) or (tier > 1 and settings.ShowT4)
	if not wanted then
		if zone then
			DestroyZone(zoneKey)
			RebuildTimedZones()
		end
		return
	end

	local bodyAt = sfind(text, "{", 1, true)
	if not bodyAt then return end

	local data = Json.Decode(text, bodyAt)
	if not data or not data.objectives then return end

	if not zone then
		zone = CreateRealmZone(zoneKey, tonumber(zoneKey), tier)
	end

	zone.raw = text
	ApplyStatus(zone, data)
	RebuildTimedZones()
end

--------------------------------------------------------------------------------
-- Fortress packets
--------------------------------------------------------------------------------

local function CreateFortZone(zoneKey, zoneId)
	local base = "SoR_"..zoneKey
	CreateWindowFromTemplate(base, "RoR_SoR_FortTemplate", "Root")

	local zone = NewZone(zoneKey, zoneId, "fort", 5, BuildFortNames(base))
	local w = zone.w
	local defender = Forts[zoneId]

	LabelSetTextColor(w.bannerLabel, 255, 225, 100)
	SetBanner(zone, towstring(GetZoneName(zoneId)))

	WindowSetTintColor(w.background, 217, 164, 10)
	DynamicImageSetTexture(w.bg, S.FortTexture[zoneId], 0, 0)
	DynamicImageSetTexture(w.keepIcon, KeepTextureDefault[defender], 42, 42)
	DynamicImageSetTexture(w.lordBanner, S.FortLordBanner[defender], 256, 48)

	local color = RealmColors[defender + 1]
	StatusBarSetMaximumValue(w.lordLeftBar, 100)
	StatusBarSetForegroundTint(w.lordLeftBar, color.r, color.g, color.b)
	StatusBarSetMaximumValue(w.lordRightBar, 100)
	StatusBarSetForegroundTint(w.lordRightBar, color.r, color.g, color.b)

	-- Attacker and defender counts keep their colours for the panel's lifetime.
	local attackColor = RealmColors[4 - defender]
	local defendColor = RealmColors[defender + 1]
	LabelSetTextColor(w.popAttack, attackColor.r, attackColor.g, attackColor.b)
	LabelSetTextColor(w.popDefend, defendColor.r, defendColor.g, defendColor.b)
	LabelSetTextColor(w.waitAttack, attackColor.r, attackColor.g, attackColor.b)
	LabelSetTextColor(w.waitDefend, defendColor.r, defendColor.g, defendColor.b)

	zone.fortBO = {}
	zone.fortOwner = {}

	ApplyChrome(zone)
	WindowSetShowing(base, windowsVisible)

	return zone
end

local function ApplyFortStage(zone, data)
	local w		= zone.w
	local stage	= data.stage

	if zone.stage ~= stage then
		SetPairText(w.stage, w.stageBG, L"Stage: "..towstring(stage))
		WindowSetShowing(w.lord, stage == 3)
		WindowSetShowing(w.timer, true)
		SetPairShowing(w.health, w.healthBG, stage > 1)
		WindowSetShowing(w.keepDoor, stage ~= 3)

		-- Objectives only matter while the outer wall is up.
		local showObjectives = (stage == 2)
		for i = 1, 5 do
			WindowSetShowing(w.bo[i].base, showObjectives)
		end

		zone.stage = stage
		zone.health = nil
	end

	if stage == 2 then
		local door = data.doors and data.doors[1]
		local percent = door and door.pctHealth or 0

		if zone.health ~= percent then
			SetPairText(w.health, w.healthBG, towstring(percent)..L"%")
			zone.health = percent
			zone.healthText = towstring(percent)..L"%"
		end

		local showNames = RoR_SoR.Settings.ShowBONames and true or false
		local objectives = data.objectives

		for i = 1, 5 do
			local objective = objectives and objectives[i]
			if objective then
				local cache = zone.bo[i]
				local names = w.bo[i]

				if cache.owner ~= objective.realm or cache.id ~= objective.id or cache.showNames ~= showNames then
					DynamicImageSetTexture(names.flagBG, FlagBGTexture[StateKey(0, objective.realm)] or FlagBGTextureDefault[objective.realm], 31, 31)

					local name = towstring(GetObjectiveName(objective.id))
					local text = L""
					if showNames then
						local color = RealmColors[objective.realm + 1]
						LabelSetTextColor(names.timer, color.r, color.g, color.b)
						text = ShortenName(name)
					end
					SetPairText(names.timer, names.timerBG, text)

					zone.fortBO[i] = name
					zone.fortOwner[i] = objective.realm

					cache.owner = objective.realm
					cache.id = objective.id
					cache.showNames = showNames
				end
			end
		end
	elseif stage == 3 then
		local percent = data.lordPctHealth

		if zone.health ~= percent then
			SetPairText(w.health, w.healthBG, towstring(percent)..L"%")
			StatusBarSetCurrentValue(w.lordLeftBar, percent)
			StatusBarSetCurrentValue(w.lordRightBar, percent)
			zone.health = percent
			zone.healthText = towstring(percent)..L"%"
		end
	end
end

local function ApplyFortPopulation(zone, data)
	local w			= zone.w
	local attackers	= data.attackers
	local defenders	= data.defenders

	local attackTotal	= (attackers.count or 0) + (attackers.reservations or 0)
	local defendTotal	= (defenders.count or 0) + (defenders.reservations or 0)
	local attackWait	= attackers.queued or 0
	local defendWait	= defenders.queued or 0

	if zone.attackers ~= attackTotal then
		SetPairText(w.popAttack, w.popAttackBG, towstring(attackTotal))
		zone.attackers = attackTotal
	end

	if zone.defenders ~= defendTotal then
		SetPairText(w.popDefend, w.popDefendBG, towstring(defendTotal))
		zone.defenders = defendTotal
	end

	if zone.waitAttack ~= attackWait then
		SetPairText(w.waitAttack, w.waitAttackBG, towstring(attackWait))
		zone.waitAttack = attackWait
	end

	if zone.waitDefend ~= defendWait then
		SetPairText(w.waitDefend, w.waitDefendBG, towstring(defendWait))
		zone.waitDefend = defendWait
	end

	-- Raw counts for the tooltip and the broadcast menu.
	zone.rawAttackers = attackers.count or 0
	zone.rawDefenders = defenders.count or 0
end

--
-- Entry point for a SOR_F packet.
--
function RoR_SoR.OnFortPacket(text)
	if not RoR_SoR.Settings.ShowForts then return end

	local zoneKey = smatch(text, ZONE_ID_PATTERN)
	if not zoneKey then return end

	local zone = zones[zoneKey]
	if zone and zone.raw == text then
		zone.expire = ZONE_LIFETIME
		return
	end

	local bodyAt = sfind(text, "{", 1, true)
	if not bodyAt then return end

	local data = Json.Decode(text, bodyAt)
	if not data or not data.attackers then return end

	local zoneId = tonumber(zoneKey)
	if not Forts[zoneId] then return end

	if zone and zone.kind ~= "fort" then
		-- A campaign panel was already up for this zone; the fortress takes over.
		DestroyZone(zoneKey)
		zone = nil
	end

	if not zone then
		zone = CreateFortZone(zoneKey, zoneId)
	end

	zone.raw = text
	zone.expire = ZONE_LIFETIME
	zone.timers[1] = data.timeRemaining

	ApplyFortStage(zone, data)
	ApplyFortPopulation(zone, data)
	RebuildTimedZones()
end

--------------------------------------------------------------------------------
-- City siege and pairing panels
--
-- These are not packet driven: the data comes from RoR_CitySiege and the
-- campaign API, polled every couple of seconds by the state machine below.
--------------------------------------------------------------------------------

local function CreateCityZone(zoneKey, zoneId)
	local base = "SoR_"..zoneKey
	CreateWindowFromTemplate(base, "RoR_SoR_CityTemplate", "Root")

	local zone = NewZone(zoneKey, zoneId, "city", 5, BuildCityNames(base))
	local w = zone.w

	LabelSetTextColor(w.bannerLabel, 255, 225, 100)
	SetBanner(zone, towstring(GetZoneName(zoneId)))

	WindowSetTintColor(w.background, 180, 0, 255)
	DynamicImageSetTexture(w.bg, S.FortTexture[zoneId], 0, 0)
	DynamicImageSetTextureOrientation(w.flames, zoneId == 162)

	if zoneId == 162 then
		DynamicImageSetTexture(w.victorBanner, "scenario_widgets", 115, 149)
	else
		DynamicImageSetTexture(w.victorBanner, "scenario_widgets", 185, 149)
	end

	-- Burning city pulse.
	WindowStartAlphaAnimation(w.flames, Window.AnimationType.LOOP, 1.0, 0.2, 0.5, false, 0.0, 0)

	ApplyChrome(zone)
	WindowSetShowing(base, windowsVisible)

	return zone
end

-- Contested city siege panel.
local function UpdateCityZone(zoneId, cityState, siege, rank)
	local zoneKey = tostring(zoneId)
	local zone = zones[zoneKey]

	-- A panel of another kind under this id would have none of the windows the
	-- city layout writes to.
	if zone and zone.kind ~= "city" then
		DestroyZone(zoneKey)
		zone = nil
	end

	if not zone then
		zone = CreateCityZone(zoneKey, zoneId)
	end

	local w = zone.w
	zone.expire = ZONE_LIFETIME
	zone.timers[1] = siege.timeLeft

	if zone.cityRank ~= rank then
		DynamicImageSetTextureSlice(w.rank, "KeepDifficulty-"..rank.."-star")
		zone.cityRank = rank
	end

	if zone.cityStage ~= cityState then
		local active = (cityState > 3)

		SetPairShowing(w.health, w.healthBG, active)
		SetPairShowing(w.destroWins, w.destroWinsBG, active)
		SetPairShowing(w.orderWins, w.orderWinsBG, active)
		WindowSetShowing(w.orderSymbol, active)
		WindowSetShowing(w.destroSymbol, active)

		SetPairText(w.stageInfo, w.stageInfoBG, S.CityMessage[cityState] or L"")

		zone.cityStage = cityState
	end

	if zone.cityInstances ~= siege.instanceCount then
		SetPairText(w.health, w.healthBG, towstring(siege.instanceCount))
		zone.cityInstances = siege.instanceCount
	end

	if zone.cityOrderWins ~= siege.orderWins then
		SetPairText(w.orderWins, w.orderWinsBG, towstring(siege.orderWins))
		zone.cityOrderWins = siege.orderWins
	end

	if zone.cityDestroWins ~= siege.destroWins then
		SetPairText(w.destroWins, w.destroWinsBG, towstring(siege.destroWins))
		zone.cityDestroWins = siege.destroWins
	end

	WindowSetShowing(w.timer, siege.timeLeft > 0.1)
	WindowSetShowing(w.timerBG, siege.timeLeft > 0.1)
end

-- Panel for a pairing that has been locked by one realm.
local function UpdatePairingZone(pairingId, owningRealm)
	local zoneKey = "P_"..pairingId
	local zone = zones[zoneKey]

	if not zone then
		local base = "SoR_"..zoneKey
		CreateWindowFromTemplate(base, "RoR_SoR_PairingTemplate", "Root")

		zone = NewZone(zoneKey, pairingId, "pairing", 6, BuildPairingNames(base))
		SetBanner(zone, towstring(GetStringFromTable("MapSystem", pairingId - 1)))
		ApplyChrome(zone)
		WindowSetShowing(base, windowsVisible)
	end

	local w = zone.w
	zone.expire = ZONE_LIFETIME

	local pairingData = GetCampaignPairingData(pairingId)
	local unlockTimer = pairingData and pairingData.captureTimeRemaining or 0
	pairings[pairingId].Timer = unlockTimer

	if zone.pairingRealm ~= owningRealm then
		local color = RealmColors[owningRealm + 1]

		LabelSetText(w.status, L"Pairing Controlled By: "..towstring(
			CreateHyperLink(L"0", towstring(GetRealmName(owningRealm)), {color.r, color.g, color.b}, {})))
		LabelSetText(w.statusBG, L"Pairing Controlled By: "..towstring(GetRealmName(owningRealm)))

		local zoneSlice = S.PairingZoneSlice[pairingId][owningRealm]
		local fortSlice = S.PairingFortSlice[pairingId][owningRealm]

		for i = 1, 3 do
			DynamicImageSetTextureSlice(w.zoneIcons[i], zoneSlice)
		end
		DynamicImageSetTextureSlice(w.fortIcons[1], fortSlice)
		DynamicImageSetTextureSlice(w.fortIcons[2], fortSlice)

		DynamicImageSetTexture(w.bg, "Fort_"..S.FortBG[pairingId][owningRealm], 0, 0)
		WindowSetTintColor(w.background, color.r, color.g, color.b)

		zone.pairingRealm = owningRealm
	end

	local showTimer = (unlockTimer > 0)
	SetPairShowing(w.timer, w.timerBG, showTimer)
	WindowSetShowing(w.smallLock, showTimer)

	if showTimer then
		SetPairText(w.timer, w.timerBG, TimeUtils.FormatClock(unlockTimer))
	end
end

-- Peacetime city panel: rating stars and the timer until the next rating tick.
local function UpdateCityStatusZone(pairingId, realmId, cityId)
	local zoneKey = "P_"..pairingId
	local zone = zones[zoneKey]

	if not zone then
		local base = "SoR_"..zoneKey
		CreateWindowFromTemplate(base, "RoR_SoR_City_Status_Template", "Root")

		zone = NewZone(zoneKey, pairingId, "citystatus", 16, BuildCityStatusNames(base))
		WindowSetDimensions(base, 300, 85)
		LabelSetTextColor(zone.w.bannerLabel, 255, 228, 65)
		SetBanner(zone, towstring(GetCityName(cityId)))
		DynamicImageSetTexture(zone.w.bg, S.CityTexture[pairingId], 300, 105)

		local color = RealmColors[realmId + 1]
		WindowSetTintColor(zone.w.background, color.r, color.g, color.b)

		ApplyChrome(zone)
		WindowSetShowing(base, windowsVisible)
	end

	local w = zone.w
	zone.expire = ZONE_LIFETIME

	local city = RoR_CitySiege.GetCity(cityId)
	if city then
		RoR_SoR.City_Status[cityId] = city
		pairings[pairingId].Timer = city.ratingTimer
		pairings[pairingId].Timer2 = city.timeLeft
	end

	local ratingTimer = pairings[pairingId].Timer or 0
	local siegeTimer = pairings[pairingId].Timer2 or 0

	MapUtils.UpdateCityRatingWindow(cityId, w.cityRating)

	SetPairText(w.lockStatus, w.lockStatusBG, TimeUtils.FormatTimeCondensed(ratingTimer))
	SetPairText(w.timer, w.timerBG, TimeUtils.FormatTimeCondensed(ratingTimer))

	WindowSetShowing(w.lock, siegeTimer > 0)
	SetPairShowing(w.timer, w.timerBG, ratingTimer > 0)
end

--
-- Runs every CAMPAIGN_POLL seconds. Every branch is behind a setting that is
-- off by default, so the usual cost of this is three boolean tests.
--
function RoR_SoR.CheckCampaign()
	local settings = RoR_SoR.Settings

	if settings.ShowPairings then
		for zoneId in pairs(Forts) do
			local campaign = GetCampaignZoneData(zoneId)
			if campaign and campaign.controllingRealm ~= 0
				and campaign.controllingRealm ~= campaign.initialRealm then
				UpdatePairingZone(campaign.pairingId, campaign.controllingRealm)
			end
		end
	end

	if settings.ShowCity then
		local empire = GetCampaignCityData(GameData.CityId.EMPIRE)
		if empire and empire.controllingRealm ~= empire.initialRealm then
			local siege = RoR_SoR.City_Status[GameData.CityId.EMPIRE]
			if siege then
				UpdateCityZone(162, empire.cityState, siege, GetCityRatingForCityId(GameData.CityId.EMPIRE))
			end
		end

		local chaos = GetCampaignCityData(GameData.CityId.CHAOS)
		if chaos and chaos.controllingRealm ~= chaos.initialRealm then
			local siege = RoR_SoR.City_Status[GameData.CityId.CHAOS]
			if siege then
				UpdateCityZone(161, chaos.cityState, siege, GetCityRatingForCityId(GameData.CityId.CHAOS))
			end
		end
	end

	if settings.ShowCity_Status then
		UpdateCityStatusZone(161, 2, GameData.CityId.CHAOS)
		UpdateCityStatusZone(162, 1, GameData.CityId.EMPIRE)
	end

	if settings.ShowCity or settings.ShowPairings or settings.ShowCity_Status then
		RebuildTimedZones()
	end

	RoR_SoR.UpdateCityBackup()
end

--------------------------------------------------------------------------------
-- Visibility
--------------------------------------------------------------------------------

local function ApplyVisibility()
	local settings = RoR_SoR.Settings

	wasInCombat = GameData.Player.inCombat
	wasInScenario = GameData.Player.isInScenario

	-- The live addon re-evaluated this every frame from the scenario flag only,
	-- which meant the combat handler's decision was overwritten before it could
	-- be seen and "Hide In Combat" never actually hid anything in open combat.
	local hidden = settings.HideCombat and (wasInCombat or wasInScenario) and true or false
	local visible = (settings.Enabled == true) and not hidden

	if visible ~= windowsVisible then
		windowsVisible = visible

		WindowSetShowing(MAIN_WINDOW, visible)
		WindowSetShowing(POPPER_WINDOW, visible)

		for _, zone in pairs(zones) do
			WindowSetShowing(zone.w.base, visible)
		end
	end

	local showCombatIcon = (settings.Enabled == true) and hidden and true or false
	if showCombatIcon ~= combatIconShown then
		combatIconShown = showCombatIcon
		WindowSetShowing("RoR_SoR_ButtonCombat", showCombatIcon)
	end

	visibilityDirty = false
end

function RoR_SoR.OnCombat()
	visibilityDirty = true
end

function RoR_SoR.OnScenario()
	visibilityDirty = true
end

function RoR_SoR.SetWindowShow()
	visibilityDirty = true
end

--------------------------------------------------------------------------------
-- Per-frame update
--------------------------------------------------------------------------------

-- Counts objective capture timers down and repaints them, but only when the
-- displayed value would actually differ.
local function UpdateObjectiveTimers(zone, elapsed)
	local timers = zone.timers
	local isRealm = (zone.kind == "realm")

	for index, remaining in pairs(timers) do
		remaining = remaining - elapsed
		timers[index] = remaining

		local whole = mfloor(remaining + 0.5)
		local cache = zone.bo[index]

		if isRealm then
			local names = zone.w.bo[index]

			if cache.shownWhole ~= whole then
				SetPairText(names.timer, names.timerBG, TimeUtils.FormatClock(remaining))
				cache.shownWhole = whole
			end

			-- The flag grows back as the capture bar fills.
			if cache.state ~= S.BO_STATE_CAPPING then
				local height = 31 - (remaining / 1.34)
				if height < 0 or remaining < 0 then
					height = 31
				end
				height = mfloor(height)
				if cache.flagHeight ~= height then
					WindowSetDimensions(names.flag, 31, height)
					cache.flagHeight = height
				end
			end
		elseif zone.shownWhole ~= whole then
			-- Fortress and city panels show a single stage countdown.
			SetPairText(zone.w.timer, zone.w.timerBG, TimeUtils.FormatClock(remaining)..L"<icon29979>")
			zone.shownWhole = whole
		end
	end
end

local function UpdateSafeTimers(zone, elapsed)
	for index, remaining in pairs(zone.safeTimers) do
		-- Values above ten minutes are a "not on a timer" marker from the server.
		if remaining > 0 and remaining < 600 then
			remaining = remaining - elapsed
			zone.safeTimers[index] = remaining

			local cache = zone.keeps[index]
			local names = zone.w.keeps[index]
			local whole = mfloor(remaining + 0.5)

			if cache.safeWhole ~= whole then
				SetPairText(names.safeTimer, names.safeTimerBG, TimeUtils.FormatTimeCondensed(remaining))
				cache.safeWhole = whole
			end

			ApplySafeCircle(names, remaining)
		end
	end
end

-- Fades the small "State of Realm" tag in while the cursor is over the addon.
local function UpdatePopper()
	local name = SystemData.MouseOverWindow.name

	if name == lastMouseOverName then return end
	lastMouseOverName = name

	if not DoesWindowExist(name) then return end

	local over = smatch(name, "^SoR_") ~= nil
		or WindowGetParent(name) == MAIN_WINDOW
		or (popperShowing and WindowGetShowing("EA_Window_ContextMenu1"))

	if over then
		RoR_SoR.ShowPopper()
	else
		RoR_SoR.HidePopper()
	end
end

-- Door health readout on the siege weapon window while aiming a ram or cannon.
local function UpdateDoorPercentage()
	if GameData.SiegeWeapon.fireMode ~= GameData.SiegeFireMode.GOLF
		or GameData.SiegeWeapon.worldObjNum == 0 then
		if doorShowing then
			doorShowing = false
			WindowSetShowing(DOOR_WINDOW, false)
		end
		return
	end

	local pair = ZoneNames[GameData.Player.zone]
	local zoneId = (pair and pair[2]) or GameData.Player.zone

	local byZone = SiegeWeaponGolfFireWindow.KeepInfo[zoneId]
	local info = byZone and byZone[GameData.Player.realm]
	local value = info and info.State and info[info.State]

	local showing = (info ~= nil and info.State ~= nil and info.State > 0)

	if value and doorLabelValue ~= value then
		LabelSetText(DOOR_WINDOW.."Label", L"<icon29980>Door: "..towstring(value)..L"%")
		StatusBarSetCurrentValue(DOOR_WINDOW.."HealthPercentBar", value)
		doorLabelValue = value
	end

	if showing ~= doorShowing then
		doorShowing = showing
		WindowSetShowing(DOOR_WINDOW, showing)
	end
end

--
-- Keeps the saved city timers in step, so a /reloadui does not lose them. Only
-- needs to run at the campaign poll rate; the per-frame countdown below fills
-- in between polls.
--
function RoR_SoR.UpdateCityBackup()
	if hasReloaded then
		local chaos = RoR_SoR.City_Status[GameData.CityId.CHAOS]
		local empire = RoR_SoR.City_Status[GameData.CityId.EMPIRE]

		if chaos then
			chaos.ratingTimer = pairings[161].Timer
			chaos.timeLeft = pairings[161].Timer2
		end
		if empire then
			empire.ratingTimer = pairings[162].Timer
			empire.timeLeft = pairings[162].Timer2
		end
		return
	end

	local chaos = RoR_CitySiege.GetCity(GameData.CityId.CHAOS)
	if chaos then
		RoR_SoR.City_Status[GameData.CityId.CHAOS] = chaos
		pairings[161].Timer = chaos.ratingTimer
		pairings[161].Timer2 = chaos.timeLeft
	end

	local empire = RoR_CitySiege.GetCity(GameData.CityId.EMPIRE)
	if empire then
		RoR_SoR.City_Status[GameData.CityId.EMPIRE] = empire
		pairings[162].Timer = empire.ratingTimer
		pairings[162].Timer2 = empire.timeLeft
	end
end

--
-- Called once per frame by the module's OnUpdate.
--
function RoR_SoR.TIMER_UPDATE(elapsed)
	if not initialised then return end

	-- Two comparisons a frame, rather than trusting the events alone to have
	-- covered every way these flags can move.
	if visibilityDirty
		or wasInCombat ~= GameData.Player.inCombat
		or wasInScenario ~= GameData.Player.isInScenario then
		ApplyVisibility()
	end

	-- Expire panels that have stopped receiving updates.
	local expired = false
	for zoneKey, zone in pairs(zones) do
		zone.expire = zone.expire - elapsed
		if zone.expire <= 0 then
			DestroyZone(zoneKey)
			expired = true
		end
	end
	if expired then
		RebuildTimedZones()
	end

	for i = 1, timedCount do
		local zone = timedZones[i]
		UpdateObjectiveTimers(zone, elapsed)
		if zone.kind == "realm" then
			UpdateSafeTimers(zone, elapsed)
		end
	end

	-- Locked pairing and city rating countdowns.
	if pairingPanels > 0 then
		for _, data in pairs(pairings) do
			local zone = zones[data.key]

			if zone then
				if data.Timer and data.Timer > 0 then
					data.Timer = data.Timer - elapsed

					local whole = mfloor(data.Timer + 0.5)
					if zone.shownWhole ~= whole then
						if zone.kind == "citystatus" then
							SetPairText(zone.w.lockStatus, zone.w.lockStatusBG, TimeUtils.FormatTimeCondensed(data.Timer))
							SetPairText(zone.w.timer, zone.w.timerBG, TimeUtils.FormatTimeCondensed(data.Timer))
						else
							SetPairText(zone.w.timer, zone.w.timerBG, TimeUtils.FormatClock(data.Timer))
						end
						zone.shownWhole = whole
					end
				end

				if data.Timer2 and data.Timer2 > 0 then
					data.Timer2 = data.Timer2 - elapsed
				end
			end
		end
	end

	if floaterCount > 0 then
		for name, remaining in pairs(floaters) do
			remaining = remaining - elapsed
			if remaining > 0 and DoesWindowExist(name) then
				floaters[name] = remaining
			else
				if DoesWindowExist(name) then
					DestroyWindow(name)
				end
				floaters[name] = nil
				floaterCount = floaterCount - 1
			end
		end
	end

	-- Only your own zone: drop every other panel.
	if RoR_SoR.Settings.OnlyActive then
		local pair = ZoneNames[GameData.Player.zone]
		if pair then
			local first, second = tostring(pair[1]), tostring(pair[2])
			if zones[first] or zones[second] then
				local removed = false
				for zoneKey in pairs(zones) do
					if zoneKey ~= first and zoneKey ~= second then
						DestroyZone(zoneKey)
						removed = true
					end
				end
				if removed then
					RebuildTimedZones()
				end
			end
		end
	end

	local scale = WindowGetScale(MAIN_WINDOW)
	if scale ~= mainScale then
		mainScale = scale
		stackDirty = true
	end

	local alpha = WindowGetAlpha(MAIN_WINDOW)
	if alpha ~= mainAlpha then
		mainAlpha = alpha
		WindowSetAlpha(POPPER_WINDOW, alpha)
		ApplyChromeToAll()
	end

	if stackDirty then
		WindowSetScale(POPPER_WINDOW, mainScale)
		RoR_SoR.Restack()
	end

	UpdatePopper()
	UpdateDoorPercentage()
end

--------------------------------------------------------------------------------
-- Objective tracker marker
--------------------------------------------------------------------------------

--
-- Highlights the objective the player is currently standing in.
--
function RoR_SoR.UpdateObjectives()
	if GameData.Player.isInScenario or GameData.Player.isInSiege then return end

	local pair = ZoneNames[GameData.Player.zone]
	local zoneKey = tostring((pair and pair[2]) or GameData.Player.zone)

	local zone = zones[zoneKey]
	if not zone or zone.kind ~= "realm" then return end

	local objectives = GetActiveObjectivesData()
	local activeId = (objectives and objectives[1]) and tonumber(objectives[1].id) or nil

	for i = 1, 4 do
		local cache = zone.bo[i]
		local highlighted = (activeId ~= nil and cache.id == activeId)
		if cache.highlighted ~= highlighted then
			WindowSetAlpha(zone.w.bo[i].location, highlighted and 1 or 0)
			cache.highlighted = highlighted
		end
	end
end

--------------------------------------------------------------------------------
-- Tooltips
--------------------------------------------------------------------------------

-- Splits "SoR_<zone><suffix><index>" back into its parts.
local function ParseWindowName(name)
	local zoneKey, suffix, index = smatch(name, "^SoR_(%d+)(%a+)(%d*)")
	return zoneKey, suffix, tonumber(index)
end

local function BuildFortTooltip(zone, suffix, index)
	if suffix == "BO" then
		if zone.stage ~= 2 then return nil end

		local owner = zone.fortOwner[index] or 0
		return towstring(zone.fortBO[index] or L""), L"", S.BOTooltip[StateKey(16, owner)] or S.BOTooltipDefault[owner], nil, L"", L"", owner
	end

	if suffix == "KEEP" then
		local owner = Forts[zone.id] or 0
		local state = (zone.stage or 0) + 1

		return towstring(GetZoneName(zone.id)),
			L"",
			(S.KeepTooltip[StateKey(16, owner)] or S.KeepTooltipDefault[owner])..L"Fort",
			nil,
			(S.KeepStatusPrefix[StateKey(state, owner)] or S.KeepStatusPrefixDefault[owner])..(zone.healthText or L""),
			L"",
			owner
	end

	if suffix == "POP" then
		return towstring(GetZoneName(zone.id)),
			L"Attackers: "..towstring(zone.rawAttackers or 0)..L"<br>Defenders: "..towstring(zone.rawDefenders or 0),
			L"", L"", L"", L"", 0
	end

	return nil
end

local function BuildRealmTooltip(zone, suffix, index)
	if suffix == "BO" then
		local cache = zone.bo[index]
		if not cache or not cache.id then return nil end

		local owner = cache.owner or 0
		local state = cache.state or 0
		local timer = zone.timers[index]

		local line2 = L""
		if timer and timer > 0 then
			line2 = L"<icon29979>"..TimeUtils.FormatClock(timer)
		end

		return towstring(GetObjectiveName(cache.id)),
			line2,
			S.BOTooltip[StateKey(state, owner)] or S.BOTooltipDefault[owner],
			nil, L"", L"", owner
	end

	if suffix == "KEEP" then
		local cache = zone.keeps[index]
		if not cache or not cache.id then return nil end

		local owner = cache.owner or 0
		local state = cache.state or 0

		local line5 = L""
		if state ~= S.KEEP_STATE_SAFE then
			line5 = (S.KeepStatusPrefix[StateKey(state, owner)] or S.KeepStatusPrefixDefault[owner])
				..(RoR_SoR.KeepStatus[zone.key][index] or L"")
		end

		local line4, claimColor
		if cache.claimName then
			line4 = L"<"..towstring(cache.claimName)..L">"
			claimColor = RealmColors[owner + 1]
		else
			line4 = L"UnClaimed"
			claimColor = RealmColors[1]
		end

		return towstring(GetKeepName(cache.id)),
			S.KeepRankText[cache.rank] or S.KeepRankTextDefault,
			S.KeepTooltip[StateKey(state, owner)] or S.KeepTooltipDefault[owner],
			line4,
			line5,
			cache.supply,
			owner,
			claimColor
	end

	if suffix == "POP" then
		if zone.guilds then
			local line3 = L""
			for _, guild in ipairs(zone.guilds) do
				line3 = line3..L"<icon20204> "..towstring(guild)..L"<br>"
			end
			return L"Involved Guilds:", L"", line3, nil, L"", L"", 0
		end
		return L"No Guilds Involved", L"", L"", nil, L"", L"", 0
	end

	return nil
end

--
-- Tooltip for an objective, keep or population widget.
--
function RoR_SoR.OnMouseOverStart()
	local name = SystemData.MouseOverWindow.name
	local zoneKey, suffix, index = ParseWindowName(name)
	if not zoneKey then return end

	local zone = zones[zoneKey]
	if not zone then return end

	local line1, line2, line3, line4, line5, supply, owner, claimColor

	if zone.kind == "fort" then
		line1, line2, line3, line4, line5, supply, owner = BuildFortTooltip(zone, suffix, index)
	else
		line1, line2, line3, line4, line5, supply, owner, claimColor = BuildRealmTooltip(zone, suffix, index)
	end

	if not line1 then return end

	Tooltips.CreateTextOnlyTooltip(name, nil)
	Tooltips.SetTooltipText(1, 1, line1)
	Tooltips.SetTooltipColorDef(1, 1, Tooltips.MAP_DESC_TEXT_COLOR)

	Tooltips.SetTooltipText(3, 1, line3)
	if line2 ~= L"" then
		Tooltips.SetTooltipText(3, 3, line2)
	end
	Tooltips.SetTooltipColorDef(3, 1, RealmColors[owner + 1] or RealmColors[1])

	if line4 ~= nil then
		Tooltips.SetTooltipText(2, 2, line4)
		Tooltips.SetTooltipColorDef(2, 2, claimColor or RealmColors[1])
	end

	if line5 ~= L"" then
		Tooltips.SetTooltipText(4, 1, line5)
		Tooltips.SetTooltipColorDef(4, 1, Tooltips.COLOR_BODY)
	end

	if type(supply) == "number" then
		Tooltips.SetTooltipText(5, 1, L"<icon00046> Supply: "..towstring(supply)..L"%")
	end

	Tooltips.Finalize()
	Tooltips.AnchorTooltip(Tooltips.ANCHOR_WINDOW_TOP)

	local lines = RoR_SoR.Lines
	lines[1] = line1
	lines[2] = line2
	lines[3] = line3
	lines[4] = line4
	lines[5] = line5
	lines[6] = supply
end

function RoR_SoR.MainTooltip()
	Tooltips.CreateTextOnlyTooltip(SystemData.MouseOverWindow.name, nil)
	Tooltips.SetTooltipText(1, 1, L"State Of Realm")
	Tooltips.SetTooltipColorDef(1, 1, Tooltips.MAP_DESC_TEXT_COLOR)
	Tooltips.SetTooltipText(1, 3, VERSION_TEXT)
	Tooltips.SetTooltipText(3, 1, L"LMB: Toggle Show/Hide<br>RMB: RoR Menu")
	Tooltips.Finalize()
	Tooltips.AnchorTooltip(Tooltips.ANCHOR_WINDOW_TOP)
end

--------------------------------------------------------------------------------
-- Broadcasting
--------------------------------------------------------------------------------

function RoR_SoR.AnswerDialog(line1, line2, line3, line4, line5, channel, kind)
	local prefix = S.BroadcastChannels[channel]
	local separator = S.Separator

	if kind == 1 then
		SendChatText(prefix..towstring(line1)..L": "..towstring(line3)..separator..towstring(line2)
			..separator..towstring(line4)..separator..towstring(line5), L"")
	elseif kind == 2 then
		SendChatText(prefix..L"Declaring Attack on: "..towstring(line1), L"")
	elseif kind == 3 then
		SendChatText(prefix..L"Declaring Defence on: "..towstring(line1), L"")
	elseif kind == 4 then
		SendChatText(prefix..L"Relocate to: "..towstring(line1), L"")
	elseif kind == 5 then
		SendChatText(prefix..towstring(line1)..L" RvR Population: "..towstring(line2)..separator
			..towstring(line3)..towstring(line4), L"")
	end
end

function RoR_SoR.ContextMenu1(line1, line2, line3, line4, line5, kind)
	local titles =
	{
		L"<icon29962>BroadCast Status",
		L"<icon29960>Declare Attack",
		L"<icon29961>Declare Defence",
		L"<icon29963>Relocate",
		L"<icon29963>BroadCast Population",
	}

	local function Channel(channel)
		return function() RoR_SoR.AnswerDialog(line1, line2, line3, line4, line5, channel, kind) end
	end

	local menu = EA_Window_ContextMenu.CONTEXT_MENU_2

	EA_Window_ContextMenu.CreateContextMenu(tostring(titles[kind]), menu, titles[kind])
	EA_Window_ContextMenu.AddMenuDivider(menu)
	EA_Window_ContextMenu.AddMenuItem(L"/Say", Channel(1), false, true, menu)
	EA_Window_ContextMenu.AddMenuItem(L"/Party", Channel(2), (not PartyUtils.IsPartyActive()), true, menu)
	EA_Window_ContextMenu.AddMenuItem(L"/Warband", Channel(3), (not IsWarBandActive()), true, menu)
	EA_Window_ContextMenu.AddMenuItem(L"/Region", Channel(4), (not GameData.Player.rvrZoneFlagged), true, menu)
	EA_Window_ContextMenu.AddMenuItem(L"/RvR", Channel(5), false, true, menu)
	EA_Window_ContextMenu.Finalize(2, nil)
end

local function BroadcastEntry(line1, line2, line3, line4, line5, kind)
	return function() RoR_SoR.ContextMenu1(line1, line2, line3, line4, line5, kind) end
end

function RoR_SoR.BroadCastOption()
	local lines = RoR_SoR.Lines
	local line1 = towstring(lines[1] or L"")
	local line2 = towstring(lines[2] or L"")
	local line3 = towstring(lines[3] or L"")
	local line4 = towstring(lines[4] or L"")
	local line5 = towstring(lines[5] or L"")

	EA_Window_ContextMenu.CreateContextMenu("BroadCast Selection", EA_Window_ContextMenu.CONTEXT_MENU_1, line1)
	EA_Window_ContextMenu.AddMenuDivider(EA_Window_ContextMenu.CONTEXT_MENU_1)
	EA_Window_ContextMenu.AddCascadingMenuItem(L"<icon29962>BroadCast Status", BroadcastEntry(line1, line2, line3, line4, line5, 1), false, 1)
	EA_Window_ContextMenu.AddCascadingMenuItem(L"<icon29960>Declare Attack", BroadcastEntry(line1, line2, line3, line4, line5, 2), false, 1)
	EA_Window_ContextMenu.AddCascadingMenuItem(L"<icon29961>Declare Defence", BroadcastEntry(line1, line2, line3, line4, line5, 3), false, 1)
	EA_Window_ContextMenu.AddCascadingMenuItem(L"<icon29963>Relocating", BroadcastEntry(line1, line2, line3, line4, line5, 4), false, 1)
	EA_Window_ContextMenu.Finalize()
end

function RoR_SoR.POPOption()
	local zoneKey = smatch(SystemData.MouseOverWindow.name, "^SoR_(%d+)POP")
	if not zoneKey then return end

	local zone = zones[zoneKey]
	if not zone then return end

	local line1 = towstring(GetZoneName(zone.id))
	local line2, line3, line4 = L"", L"", L""

	if zone.kind == "fort" then
		local defender = Forts[zone.id]
		local attackColor = S.InvFortColors[defender + 1]
		local defendColor = S.FortColors[defender + 1]

		line2 = towstring(CreateHyperLink(L"0", L"Attackers: "..towstring(zone.attackers or 0),
			{attackColor.r, attackColor.g, attackColor.b}, {}))
		line3 = towstring(CreateHyperLink(L"0", L"Defenders: "..towstring(zone.defenders or 0),
			{defendColor.r, defendColor.g, defendColor.b}, {}))
	else
		line2 = towstring(CreateHyperLink(L"0", L"Order: "..towstring(zone.orderPop or L""), {75, 75, 255}, {}))
		line3 = towstring(CreateHyperLink(L"0", L"Destro: "..towstring(zone.destroPop or L""), {255, 25, 25}, {}))

		local aaoRealm = zone.pop.aaoRealm or 0
		if aaoRealm > 0 then
			-- Entries 4 and 5 are the saturated realm colours.
			local color = RealmColors[aaoRealm + 3]
			line4 = S.Separator..L"AAO: "..towstring(CreateHyperLink(L"0",
				towstring(GetRealmName(aaoRealm))..L" "..towstring(zone.pop.aaoMulti or 0)..L"%",
				{color.r, color.g, color.b}, {}))
		end
	end

	local line5 = L"5"

	EA_Window_ContextMenu.CreateContextMenu("BroadCast Selection", EA_Window_ContextMenu.CONTEXT_MENU_1, line1)
	EA_Window_ContextMenu.AddMenuDivider(EA_Window_ContextMenu.CONTEXT_MENU_1)
	EA_Window_ContextMenu.AddCascadingMenuItem(L"<icon29962>BroadCast Population",
		BroadcastEntry(line1, line2, line3, line4, line5, 5), false, 1)

	local canInvolve = GuildWindowTabAdmin.GetGuildCommandPermission(
		SystemData.GuildPermissons.CLAIM_KEEP, GuildWindowTabAdmin.GetLocalMemberTitleNumber())

	if canInvolve and GameData.Player.zone == zone.id and (zone.statusTier or 0) > 1 then
		EA_Window_ContextMenu.AddMenuItem(L"<icon20204>+Involve Guild", RoR_SoR.InvolveDialog, false, true, 1)
	end

	EA_Window_ContextMenu.Finalize()
end

--------------------------------------------------------------------------------
-- Dialogs
--------------------------------------------------------------------------------

local function SendCommand(command)
	return function() SendChatText(command, L"") end
end

function RoR_SoR.InvolveDialog()
	DialogManager.MakeTwoButtonDialog(L"Involve your guild in the Warfront?",
		GetString(StringTables.Default.LABEL_YES), SendCommand(L"]campaign join"),
		GetString(StringTables.Default.LABEL_NO), nil)
end

function RoR_SoR.KeepClaimDialog()
	DialogManager.MakeTwoButtonDialog(L"Claim Keep?",
		GetString(StringTables.Default.LABEL_YES), SendCommand(L"]campaign keep claim"),
		GetString(StringTables.Default.LABEL_NO), nil)
end

function RoR_SoR.KeepUnClaimDialog()
	local keepId = WindowGetId(SystemData.ActiveWindow.name)

	DialogManager.MakeTwoButtonDialog(L"Release Keep?",
		GetString(StringTables.Default.LABEL_YES), SendCommand(L"/guildreleasekeep "..towstring(keepId)),
		GetString(StringTables.Default.LABEL_NO), nil)
end

function RoR_SoR.ResetDialog()
	DialogManager.MakeTwoButtonDialog(L"Are you sure you want to reset SoR settings?",
		GetString(StringTables.Default.LABEL_YES), RoR_SoR.DefaultSettings,
		GetString(StringTables.Default.LABEL_NO), nil)
end

--------------------------------------------------------------------------------
-- Popper
--------------------------------------------------------------------------------

function RoR_SoR.ShowPopper()
	if WindowGetAlpha(POPPER_WINDOW) < 1 then
		WindowStartAlphaAnimation(POPPER_WINDOW, Window.AnimationType.SINGLE_NO_RESET,
			WindowGetAlpha(POPPER_WINDOW), 1, POPPER_FADE_IN, false, 0, 0)
	end

	WindowSetShowing(POPPER_WINDOW, true)
	popperShowing = true
end

function RoR_SoR.HidePopper()
	if WindowGetAlpha(POPPER_WINDOW) > 0 then
		WindowStartAlphaAnimation(POPPER_WINDOW, Window.AnimationType.SINGLE_NO_RESET_HIDE,
			WindowGetAlpha(POPPER_WINDOW), 0, POPPER_FADE_OUT, false, 0, 0)
	end

	popperShowing = false
end

--------------------------------------------------------------------------------
-- Options menu
--------------------------------------------------------------------------------

-- Re-applies every panel from its last packet. Used when a setting changes what
-- the panels are meant to show, so the change lands immediately instead of on
-- the next update from the server.
local function RefreshAllZones()
	for _, zone in pairs(zones) do
		if zone.raw then
			local raw = zone.raw

			ResetZoneCache(zone)
			zone.raw = nil

			if zone.kind == "fort" then
				RoR_SoR.OnFortPacket(raw)
			else
				RoR_SoR.OnStatusPacket(raw)
			end
		end
	end
end

-- Drops every panel of a tier group; the server keeps sending, so anything
-- still wanted comes straight back.
local function ClearGroup(group)
	local removed = false

	for zoneKey, zone in pairs(zones) do
		local match

		if group == 0 then
			match = true
		elseif group == 1 then
			match = (zone.tier == 1)
		elseif group == 2 then
			match = (zone.tier == 2 or zone.tier == 3 or zone.tier == 4)
		elseif group == 3 then
			match = (zone.tier == 5)
		end

		if match then
			DestroyZone(zoneKey)
			removed = true
		end
	end

	if removed then
		RebuildTimedZones()
	end
end

function RoR_SoR.ToggleShow(option)
	local settings = RoR_SoR.Settings

	if option == 1 then
		settings.ShowT1 = not settings.ShowT1
		ClearGroup(1)
	elseif option == 2 then
		settings.ShowT4 = not settings.ShowT4
		ClearGroup(2)
	elseif option == 3 then
		settings.StackDir = 2
		stackDirty = true
	elseif option == 4 then
		settings.StackDir = 1
		stackDirty = true
	elseif option == 5 then
		settings.HideCombat = not settings.HideCombat
		visibilityDirty = true
	elseif option == 6 then
		settings.ShowForts = not settings.ShowForts
		ClearGroup(3)
	elseif option == 7 then
		settings.DrawBackground = not settings.DrawBackground
		ApplyChromeToAll()
	elseif option == 8 then
		settings.DrawBanner = not settings.DrawBanner
		ApplyChromeToAll()
	elseif option == 9 then
		settings.OnlyActive = not settings.OnlyActive
		ClearGroup(0)
	elseif option == 10 then
		settings.ShowBONames = not settings.ShowBONames
		RefreshAllZones()
	elseif option == 11 then
		settings.ShowUnclaimed = not settings.ShowUnclaimed
		RefreshAllZones()
	elseif option == 12 then
		settings.ShowCity = not settings.ShowCity
	elseif option == 13 then
		settings.ShowPairings = not settings.ShowPairings
	elseif option == 14 then
		settings.ShowCity_Status = not settings.ShowCity_Status
		DestroyZone("P_161")
		DestroyZone("P_162")
	elseif option == 15 then
		settings.AAONumbers = not settings.AAONumbers
		RefreshAllZones()
	end

	RoR_SoR.Enable()
end

function RoR_SoR.OnTabRBU()
	local settings = RoR_SoR.Settings
	local menu = EA_Window_ContextMenu.CONTEXT_MENU_1

	local function Toggle(option)
		return function() RoR_SoR.ToggleShow(option) end
	end

	-- Ticked and unticked box icons.
	local function Check(enabled, label)
		return (enabled and L"<icon00057> " or L"<icon00058> ")..label
	end

	EA_Window_ContextMenu.CreateContextMenu(SystemData.MouseOverWindow.name, menu, L"SoR Options")
	EA_Window_ContextMenu.AddMenuDivider(menu)

	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowT1, L"Tier 1"), Toggle(1), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowT4, L"Tier 4"), Toggle(2), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowForts, L"Forts"), Toggle(6), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowCity, L"City sieges"), Toggle(12), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowCity_Status, L"City Status"), Toggle(14), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowPairings, L"Locked Pairings"), Toggle(13), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.OnlyActive, L"Only Your Zone"), Toggle(9), false, true)

	if settings.StackDir == 1 then
		EA_Window_ContextMenu.AddMenuItem(L"Set Stack up", Toggle(3), false, true)
	else
		EA_Window_ContextMenu.AddMenuItem(L"Set Stack down", Toggle(4), false, true)
	end

	EA_Window_ContextMenu.AddMenuItem(Check(settings.HideCombat, L"Hide In Combat"), Toggle(5), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.DrawBackground, L"Show Background"), Toggle(7), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.DrawBanner, L"Show Banners"), Toggle(8), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowBONames, L"Show BO Names"), Toggle(10), false, true)
	EA_Window_ContextMenu.AddMenuItem(Check(settings.ShowUnclaimed, L"Show Unclaimed Label"), Toggle(11), false, true)

	if settings.AAONumbers then
		EA_Window_ContextMenu.AddMenuItem(L"Show AAO Labels", Toggle(15), false, true)
	else
		EA_Window_ContextMenu.AddMenuItem(L"Show AAO Numbers", Toggle(15), false, true)
	end

	EA_Window_ContextMenu.AddMenuItem(L"Set Alpha...", RoR_SoR.OnWindowOptionsSetOpacity, false, true)
	EA_Window_ContextMenu.AddMenuItem(L"Set Scale...", RoR_SoR.OnWindowOptionsSetScale, false, true)
	EA_Window_ContextMenu.AddMenuItem(L"Set Offset...", RoR_SoR.OnWindowOptionsSetOffset, false, true)

	EA_Window_ContextMenu.AddMenuDivider(menu)
	EA_Window_ContextMenu.AddMenuItem(L"Reset SoR Settings...", RoR_SoR.ResetDialog, false, true)
	EA_Window_ContextMenu.Finalize()
end

--------------------------------------------------------------------------------
-- Alpha / scale / offset windows
--------------------------------------------------------------------------------

function RoR_SoR.OnWindowOptionsSetOpacity()
	LabelSetText("RoR_SoR_OpacityTitleBarText", L"Alpha")
	SliderBarSetCurrentPosition("RoR_SoR_OpacitySlider", WindowGetAlpha(MAIN_WINDOW))

	WindowClearAnchors("RoR_SoR_Opacity")
	WindowAddAnchor("RoR_SoR_Opacity", "center", EA_Window_ContextMenu.activeWindow, "center", 0, 0)
	WindowSetShowing("RoR_SoR_Opacity", true)
end

function RoR_SoR.OnSlideWindowOptionsOpacity(position)
	-- The window is unusable below about 1% alpha.
	local alpha = (position < 0.01) and 0.01 or position

	if EA_Window_ContextMenu.activeWindow ~= nil then
		WindowSetAlpha(MAIN_WINDOW, alpha)
	end
end

function RoR_SoR.CloseSetOpacityWindow()
	WindowSetShowing("RoR_SoR_Opacity", false)
end

function RoR_SoR.OnWindowOptionsSetScale()
	LabelSetText("RoR_SoR_ScaleTitleBarText", L"Scale")
	SliderBarSetCurrentPosition("RoR_SoR_ScaleSlider", WindowGetScale(MAIN_WINDOW) / 1.5)

	local uiScale = InterfaceCore.GetScale()
	WindowClearAnchors("RoR_SoR_Scale")
	WindowAddAnchor("RoR_SoR_Scale", "topleft", "Root", "topleft",
		SystemData.MousePosition.x / uiScale, SystemData.MousePosition.y / uiScale)
	WindowSetShowing("RoR_SoR_Scale", true)
end

function RoR_SoR.OnSlideWindowOptionsScale(position)
	local scale = position * 1.5
	if scale < 0.3 then
		scale = 0.3
	end

	if EA_Window_ContextMenu.activeWindow ~= nil then
		WindowSetScale(MAIN_WINDOW, scale)
	end
end

function RoR_SoR.CloseSetScaleWindow()
	WindowSetShowing("RoR_SoR_Scale", false)
end

function RoR_SoR.OnWindowOptionsSetOffset()
	LabelSetText("RoR_SoR_OffsetTitleBarText", L"Offset")
	SliderBarSetCurrentPosition("RoR_SoR_OffsetSlider", 0.5 + (RoR_SoR.Settings.Offset / 100))

	WindowClearAnchors("RoR_SoR_Offset")
	WindowAddAnchor("RoR_SoR_Offset", "center", EA_Window_ContextMenu.activeWindow, "center", 0, 0)
	WindowSetShowing("RoR_SoR_Offset", true)
end

function RoR_SoR.OnSlideWindowOptionsOffset(position)
	if EA_Window_ContextMenu.activeWindow ~= nil then
		RoR_SoR.Settings.Offset = -50 + (position * 100)
		stackDirty = true
	end
end

function RoR_SoR.CloseSetOffsetWindow()
	WindowSetShowing("RoR_SoR_Offset", false)
end

function RoR_SoR.OnSizeUpdated()
	stackDirty = true
end

function RoR_SoR.Offset(input)
	local offset = tonumber(input)
	if not offset then return end

	RoR_SoR.Settings.Offset = offset
	stackDirty = true
	EA_ChatWindow.Print(L"Offset is set to:"..towstring(offset))
end

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

local DEFAULT_SETTINGS =
{
	ShowT1			= true,
	ShowT4			= false,
	StackDir		= 1,
	Offset			= 1,
	Enabled			= false,
	HideCombat		= true,
	AAONumbers		= true,
	HideScenario	= false,
	ShowForts		= false,
	DrawBackground	= true,
	DrawBanner		= true,
	OnlyActive		= false,
	ShowBONames		= true,
	ShowUnclaimed	= true,
	ShowPairings	= false,
	ShowCity		= false,
	ShowCity_Status	= false,
	Version			= VERSION,
}

function RoR_SoR.DefaultSettings()
	local settings = {}
	for key, value in pairs(DEFAULT_SETTINGS) do
		settings[key] = value
	end
	RoR_SoR.Settings = settings

	WindowSetScale(MAIN_WINDOW, 0.753)
	WindowClearAnchors(MAIN_WINDOW)
	WindowAddAnchor(MAIN_WINDOW, "top", "Root", "top", 350, 100)
	WindowSetOffsetFromParent(MAIN_WINDOW, 350, 100)

	stackDirty = true
	visibilityDirty = true

	EA_ChatWindow.Print(L"State of Realm has been resetted to default settings")
end

-- Fills in any setting a previous version did not save.
local function ValidateSettings()
	local settings = RoR_SoR.Settings

	if not settings or not settings.Version or settings.Version < VERSION then
		RoR_SoR.DefaultSettings()
		return
	end

	for key, value in pairs(DEFAULT_SETTINGS) do
		if settings[key] == nil then
			settings[key] = value
		end
	end
end

--------------------------------------------------------------------------------
-- Enable / disable
--------------------------------------------------------------------------------

--
-- Tells the server which feeds this client wants. The server stops sending a
-- feed nobody subscribes to, which is the cheapest optimisation available.
--
function RoR_SoR.Enable()
	local settings = RoR_SoR.Settings
	if not settings then return end

	local t1	= settings.ShowT1 and L" T1" or L""
	local t4	= settings.ShowT4 and L" T4" or L""
	local forts	= settings.ShowForts and L" Forts" or L""

	if settings.Enabled then
		SendChatText(L"]sorenable"..t1..t4..forts, ChatSettings.Channels[0].serverCmd)
	else
		SendChatText(L"]sordisable", ChatSettings.Channels[0].serverCmd)
	end

	stackDirty = true
end

function RoR_SoR.Toggle()
	RoR_SoR.Settings.Enabled = not RoR_SoR.Settings.Enabled
	visibilityDirty = true
	RoR_SoR.Enable()
end

--------------------------------------------------------------------------------
-- Chat channel plumbing
--------------------------------------------------------------------------------

-- The status channel carries machine-readable packets; keep it out of every tab
-- except Debug, where it is shown in a muted colour.
function RoR_SoR.HideChannel(channelId)
	for _, group in ipairs(EA_ChatWindowGroups) do
		if group.used then
			for _, tab in ipairs(group.Tabs) do
				local tabName = EA_ChatTabManager.GetTabName(tab.tabManagerId)
				if tabName then
					if tab.tabText ~= L"Debug" then
						LogDisplaySetFilterState(tabName.."TextLog", "Chat", channelId, false)
					else
						LogDisplaySetFilterState(tabName.."TextLog", "Chat", channelId, true)
						LogDisplaySetFilterColor(tabName.."TextLog", "Chat", channelId, 168, 187, 160)
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Startup and shutdown
--------------------------------------------------------------------------------

-- Built on first use rather than at load time, so nothing here depends on how
-- early the engine populates SystemData.Events.
local eventHandlers

local function GetEventHandlers()
	if not eventHandlers then
		eventHandlers =
		{
			{SystemData.Events.ENTER_WORLD,					"RoR_SoR.Enable"},
			{SystemData.Events.INTERFACE_RELOADED,			"RoR_SoR.Enable"},
			{SystemData.Events.ALL_MODULES_INITIALIZED,		"RoR_SoR.Enable"},
			{SystemData.Events.WORLD_MAP_POINTS_LOADED,		"RoR_SoR.Enable"},
			{SystemData.Events.SCENARIO_BEGIN,				"RoR_SoR.OnScenario"},
			{SystemData.Events.SCENARIO_END,				"RoR_SoR.OnScenario"},
			{SystemData.Events.PLAYER_COMBAT_FLAG_UPDATED,	"RoR_SoR.OnCombat"},
			{SystemData.Events.PUBLIC_QUEST_ADDED,			"RoR_SoR.UpdateObjectives"},
			{SystemData.Events.PUBLIC_QUEST_UPDATED,		"RoR_SoR.UpdateObjectives"},
			{SystemData.Events.PUBLIC_QUEST_INFO_UPDATED,	"RoR_SoR.UpdateObjectives"},
			{SystemData.Events.PUBLIC_QUEST_REMOVED,		"RoR_SoR.UpdateObjectives"},
		}
	end
	return eventHandlers
end

function RoR_SoR.RegisterSelfEvents()
	for _, handler in ipairs(GetEventHandlers()) do
		RegisterEventHandler(handler[1], handler[2])
	end

	ror_PacketHandling.Register("SOR_STATUS", RoR_SoR.OnStatusPacket)
	ror_PacketHandling.Register("SOR_F", RoR_SoR.OnFortPacket)

	RoR_SoR.Enable()
end

function RoR_SoR.OnLoadingEnd()
	RoR_SoR.RegisterSelfEvents()
	UnregisterEventHandler(SystemData.Events.LOADING_END, "RoR_SoR.OnLoadingEnd")
end

local function StartCampaignPoll()
	RoR_SoR.stateMachineName = "RoR_SoR"
	RoR_SoR.state =
	{
		[SEND_BEGIN]	= {handler=nil,						time=CAMPAIGN_POLL, nextState=SEND_FINISH},
		[SEND_FINISH]	= {handler=RoR_SoR.CheckCampaign,	time=CAMPAIGN_POLL, nextState=SEND_BEGIN},
	}

	TimedStateMachineManager.AddStateMachine(RoR_SoR.stateMachineName,
		TimedStateMachine.New(RoR_SoR.state, SEND_BEGIN))
end

-- A /reloadui wipes RoR_CitySiege, so the city timers are restored from the
-- copy this addon keeps in its saved variables until the real data returns.
local function RestoreCityTimers()
	if RoR_CitySiege.GetCity(GameData.CityId.EMPIRE) and RoR_CitySiege.GetCity(GameData.CityId.CHAOS) then
		return
	end

	local empire = RoR_SoR.City_Status[GameData.CityId.EMPIRE]
	local chaos = RoR_SoR.City_Status[GameData.CityId.CHAOS]

	if empire then
		pairings[162].Timer = empire.ratingTimer
		pairings[162].Timer2 = empire.timeLeft
	end
	if chaos then
		pairings[161].Timer = chaos.ratingTimer
		pairings[161].Timer2 = chaos.timeLeft
	end

	hasReloaded = true
end

function RoR_SoR.OnInitialize()
	if not RoR_SoR.City_Status then RoR_SoR.City_Status = {} end

	CreateWindow(MAIN_WINDOW, false)
	CreateWindow("RoR_SoR_Opacity", false)
	CreateWindow("RoR_SoR_Scale", false)
	CreateWindow("RoR_SoR_Offset", false)
	CreateWindow(POPPER_WINDOW, false)
	CreateWindow("RoR_SoR_Button", true)
	CreateWindow(DOOR_WINDOW, false)

	WindowSetParent(DOOR_WINDOW, "SiegeWeaponInfoWindow")
	WindowSetDrawWhenInterfaceHidden(DOOR_WINDOW, true)
	StatusBarSetMaximumValue(DOOR_WINDOW.."HealthPercentBar", 100)

	local color = SiegeWeaponControlWindow.HEALTH_BAR_COLOR
	StatusBarSetForegroundTint(DOOR_WINDOW.."HealthPercentBar", color.r, color.g, color.b)
	color = SiegeWeaponControlWindow.TIMER_BAR_BG_COLOR
	StatusBarSetBackgroundTint(DOOR_WINDOW.."HealthPercentBar", color.r, color.g, color.b)

	LayoutEditor.RegisterWindow(MAIN_WINDOW, L"SoR Anchor Window", L"SoR Anchor Window", true, true, true, nil)
	LayoutEditor.RegisterWindow("RoR_SoR_Button", L"SoR Toggle Button", L"SoR Toggle Button", false, false, false, nil)

	LabelSetText(POPPER_WINDOW.."Label", L"State of Realm")
	WindowSetShowing("RoR_SoR_ButtonCombat", false)

	ValidateSettings()

	mainScale = WindowGetScale(MAIN_WINDOW)
	mainAlpha = WindowGetAlpha(MAIN_WINDOW)
	WindowSetScale(POPPER_WINDOW, mainScale)

	RoR_SoR.HideChannel(SOR_CHANNEL)
	LogDisplaySetFilterState("SiegeWeaponGeneralFireWindowChatLogDisplay", "Chat", SOR_CHANNEL, false)

	if LibSlash ~= nil then
		LibSlash.RegisterSlashCmd("soroffset", function(input) RoR_SoR.Offset(input) end)
	end

	if GameData.Player.career.line > 0 then
		RoR_SoR.RegisterSelfEvents()
	else
		RegisterEventHandler(SystemData.Events.LOADING_END, "RoR_SoR.OnLoadingEnd")
	end

	StartCampaignPoll()
	RestoreCityTimers()

	visibilityDirty = true
	stackDirty = true
	initialised = true

	TextLogAddEntry("Chat", 0, L"<icon00057> RoR_SoR "..VERSION_TEXT..L" Loaded.")
end

function RoR_SoR.OnShutdown()
	for _, handler in ipairs(GetEventHandlers()) do
		UnregisterEventHandler(handler[1], handler[2])
	end

	ror_PacketHandling.Unregister("SOR_STATUS", RoR_SoR.OnStatusPacket)
	ror_PacketHandling.Unregister("SOR_F", RoR_SoR.OnFortPacket)
end
