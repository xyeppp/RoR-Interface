--------------------------------------------------------------------------------
-- RoR_SoR - static data
--
-- Everything in here is built once, at load time, and never changes afterwards.
-- The rest of the addon pulls these into file locals so that no hot code path
-- ever rebuilds a texture name, re-runs a chain of if/elseif comparisons or
-- re-fetches a localised string.
--
-- Lookup tables keyed on (state, owner) use a single flat integer key so that a
-- texture lookup is one table index instead of a nested pair. Combinations the
-- server never sends fall through to the per-owner default table.
--------------------------------------------------------------------------------

RoR_SoR_Static = {}

local S = RoR_SoR_Static

-- Owner ids as they arrive on the wire.
S.REALM_NEUTRAL	= 0
S.REALM_ORDER	= 1
S.REALM_DESTRO	= 2

-- Keep status values (SoRKeepStatus.Status).
S.KEEP_STATE_SAFE		= 1
S.KEEP_STATE_OUTER		= 2
S.KEEP_STATE_INNER		= 3
S.KEEP_STATE_LORD		= 4
S.KEEP_STATE_CAPTURED	= 5
S.KEEP_STATE_LOCKED		= 6

-- Battlefield objective states we care about.
S.BO_STATE_CAPPING	= 4
S.BO_STATE_LOCKED	= 9

--------------------------------------------------------------------------------
-- Colours
--------------------------------------------------------------------------------

-- Indexed by owner + 1, so [1] is neutral, [2] Order, [3] Destruction. Entries
-- [4] and [5] are the saturated variants used for AAO text.
S.RealmColors		= { {r=155,g=155,b=155}, {r=107,g=191,b=255}, {r=255,g=105,b=105}, {r=75,g=75,b=255}, {r=255,g=25,b=25} }
S.FortColors		= { {r=155,g=155,b=155}, {r=75,g=75,b=255}, {r=255,g=25,b=25} }
S.InvFortColors		= { {r=155,g=155,b=155}, {r=255,g=25,b=25}, {r=75,g=75,b=255} }
S.CappingRealmColors	= { {r=255,g=255,b=255}, {r=255,g=105,b=105}, {r=107,g=191,b=255} }

--------------------------------------------------------------------------------
-- Zone tables
--------------------------------------------------------------------------------

-- Fortress zone id -> realm that owns the fortress.
S.Forts = {[4]=2,[10]=1,[104]=2,[110]=1,[204]=2,[210]=1}

-- Pairing id -> {destro fort zone, order fort zone}, used to pick the artwork
-- for a locked pairing.
S.FortBG = { {10,4}, {110,104}, {210,204} }

-- City zone id -> defending realm, and city zone id -> campaign city id.
S.City			= {[161]=2,[162]=1}
S.CityCampaign	= {[161]=4,[162]=3}

-- A campaign zone is displayed as a pairing of two zone names; this maps any
-- zone id onto the pair of names shown on its banner.
S.ZoneNames =
{
	[1]={1,7},		[2]={2,8},		[3]={3,3},		[4]={4,4},		[5]={5,5},
	[6]={6,11},		[7]={1,7},		[8]={2,8},		[9]={9,9},		[10]={10,10},
	[11]={6,11},
	[100]={100,106},[101]={107,101},[102]={102,108},[103]={103,103},[104]={104,108},
	[105]={105,105},[106]={100,106},[107]={107,101},[108]={102,108},[109]={109,109},
	[110]={110,110},
	[200]={200,206},[201]={207,201},[202]={202,208},[203]={203,203},[204]={204,204},
	[205]={205,205},[206]={200,206},[207]={207,201},[208]={202,208},[209]={209,209},
	[210]={210,210},
}

-- Tier 1 zones whose pairing only fields three objectives; the fourth objective
-- window is hidden for these.
S.ThreeObjectiveZones = {[100]=true,[106]=true}

-- Tier 1 victory point artwork and the zone whose campaign data drives the bars.
S.T1VictoryPoints =
{
	[100] = {texture="Realm2", zone=106},
	[106] = {texture="Realm2", zone=106},
	[200] = {texture="Realm3", zone=200},
	[206] = {texture="Realm3", zone=200},
}
S.T1VictoryPointsDefault = {texture="Realm1", zone=6}

-- Background slice for a zone window, picked from the pairing the zone lives in.
S.PairingPortrait = {[1]="PairingElvesSelected", [2]="PairingEvCSelected", [3]="PairingGvDSelected"}

--------------------------------------------------------------------------------
-- Textures
--------------------------------------------------------------------------------

S.RamSlice		= {[1]="RamOrder", [2]="RamDestruction"}
S.KeepLordIcon	= {[1]="SoR_LordIcon", [2]="SoR_LordIcon"}
S.FortLordBanner	= {[1]="Lord_1", [2]="Lord_2"}

-- "KeepDifficulty-<n>-star", pre-built for the ranks the server can send. Rank
-- 0 keeps use the one star slice, matching the live addon.
S.KeepRankSlice = {}
for i = 0, 5 do
	S.KeepRankSlice[i] = "KeepDifficulty-"..(i > 0 and i or 1).."-star"
end

-- "Fort_<zone>" / "City_<pairing>" background textures.
S.FortTexture = {}
for zoneId in pairs(S.Forts) do
	S.FortTexture[zoneId] = "Fort_"..zoneId
end
S.FortTexture[161] = "Fort_161"
S.FortTexture[162] = "Fort_162"

S.CityTexture = {[161]="City_161", [162]="City_162"}

-- Pairing artwork, keyed [pairingId][owningRealm].
do
	local names =
	{
		[GameData.Pairing.GREENSKIN_DWARVES] =
		{
			[GameData.Realm.ORDER]			= "Order-Dwarf",
			[GameData.Realm.DESTRUCTION]	= "Dest-Greenskin",
			[GameData.Realm.NONE]			= "CONTESTED",
		},
		[GameData.Pairing.EMPIRE_CHAOS] =
		{
			[GameData.Realm.ORDER]			= "Order-Empire",
			[GameData.Realm.DESTRUCTION]	= "Dest-Chaos",
			[GameData.Realm.NONE]			= "CONTESTED",
		},
		[GameData.Pairing.ELVES_DARKELVES] =
		{
			[GameData.Realm.ORDER]			= "Order-HighElf",
			[GameData.Realm.DESTRUCTION]	= "Dest-DarkElf",
			[GameData.Realm.NONE]			= "CONTESTED",
		},
	}

	S.PairingZoneSlice = {}
	S.PairingFortSlice = {}

	for pairingId, byRealm in pairs(names) do
		S.PairingZoneSlice[pairingId] = {}
		S.PairingFortSlice[pairingId] = {}
		for realm, name in pairs(byRealm) do
			S.PairingZoneSlice[pairingId][realm] = "Zone-"..name
			S.PairingFortSlice[pairingId][realm] = "Fort-"..name
		end
	end
end

--------------------------------------------------------------------------------
-- (state, owner) lookup tables
--
-- Key is state * 4 + owner. Owners are 0..2 so the key never collides, and the
-- table stays small enough to live in the hash part without resizing.
--------------------------------------------------------------------------------

local function StateKey(state, owner)
	return state * 4 + owner
end
S.StateKey = StateKey

-- Fills a lookup table from {[state] = {neutral, order, destro}}.
local function BuildStateTable(rows)
	local t = {}
	for state, byOwner in pairs(rows) do
		t[StateKey(state, 0)] = byOwner[1]
		t[StateKey(state, 1)] = byOwner[2]
		t[StateKey(state, 2)] = byOwner[3]
	end
	return t
end

-- Objective flag, foreground layer.
S.FlagTextureDefault = {[0]="SoR_Neutral", [1]="SoR_Order", [2]="SoR_Destro"}
S.FlagTexture = BuildStateTable
{
	[0]		= {"SoR_Neutral",			"SoR_Order",			"SoR_Destro"},
	[4]		= {"SoR_Neutral-Burning",	"SoR_Order-Burning",	"SoR_Destro-Burning"},
	[8]		= {"SoR_Neutral-Locked",	"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[9]		= {"SoR_Neutral-Locked",	"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[10]	= {"SoR_Neutral",			"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[16]	= {"SoR_Neutral-Glowing",	"SoR_Order-Glowing",	"SoR_Destro-Glowing"},
}

-- Objective flag, background layer. While a flag is being captured the
-- background is blanked so only the animated foreground shows.
S.FlagBGTextureDefault = S.FlagTextureDefault
S.FlagBGTexture = BuildStateTable
{
	[0]		= {"SoR_Neutral",			"SoR_Order",			"SoR_Destro"},
	[4]		= {"",						"",						""},
	[8]		= {"SoR_Neutral-Locked",	"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[9]		= {"SoR_Neutral-Locked",	"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[10]	= {"SoR_Neutral",			"SoR_Order-Locked",		"SoR_Destro-Locked"},
	[16]	= {"SoR_Neutral-Glowing",	"SoR_Order",			"SoR_Destro"},
}

-- Keep icon.
S.KeepTextureDefault = {[0]="SoR_Keep_Neutral", [1]="SoR_Keep_Order", [2]="SoR_Keep_Destro"}
S.KeepTexture = BuildStateTable
{
	[1]	= {"SoR_Keep_Neutral",		"SoR_Keep_Order",			"SoR_Keep_Destro"},
	[2]	= {"FlagNeutral-Burning",	"SoR_Keep_Order-Attacked",	"SoR_Keep_Destro-Attacked"},
	[3]	= {"FlagNeutral-Burning",	"SoR_Keep_Order-Attacked",	"SoR_Keep_Destro-Attacked"},
	[4]	= {"BombNeutral",			"SoR_Keep_Order-Attacked",	"SoR_Keep_Destro-Attacked"},
	[5]	= {"FlagNeutral-Burning",	"SoR_Keep_Order",			"SoR_Keep_Destro"},
	[6]	= {"FlagNeutral-Burning",	"SoR_Keep_Order",			"SoR_Keep_Destro"},
}

--------------------------------------------------------------------------------
-- Localised strings and tooltip lines
--------------------------------------------------------------------------------

S.TextLock			= towstring(GetStringFromTable("MapSystem", StringTables.MapSystem.TEXT_CAMPAIGN_PAIRING_LOCKED))
S.TextZoneLocked	= towstring(GetStringFromTable("Hardcoded", 1268))

local textUncontrolled		= towstring(GetStringFromTable("Default", StringTables.Default.LABEL_UNCONTROLLED))
local textOrderControlled	= towstring(GetStringFromTable("Default", StringTables.Default.LABEL_ORDER_CONTROLLED))
local textDestroControlled	= towstring(GetStringFromTable("Default", StringTables.Default.LABEL_DESTRUCTION_CONTROLLED))

-- Objective tooltip status line.
S.BOTooltipDefault =
{
	[0] = L"<icon29982> Neutral",
	[1] = L"<icon29990> Order",
	[2] = L"<icon29985> Destro",
}
S.BOTooltip = BuildStateTable
{
	[0]		= {L"<icon29982> "..textUncontrolled,	L"<icon29990> "..textOrderControlled,	L"<icon29985> "..textDestroControlled},
	[2]		= {L"<icon29982> Abandoned",			L"<icon29990> Order Abandoned",			L"<icon29985> Destro Abandoned"},
	[4]		= {L"<icon29984> Capping",				L"<icon29992> Destro Capping",			L"<icon29987> Order Capping"},
	[8]		= {L"<icon29983> Unlocking",			L"<icon29991> Order "..S.TextLock,		L"<icon29986> Destro "..S.TextLock},
	[9]		= {L"<icon29983> "..S.TextLock,			L"<icon29991> Order "..S.TextLock,		L"<icon29986> Destro "..S.TextLock},
	[10]	= {L"<icon29982> Neutral "..S.TextLock,	L"<icon29991> Order "..S.TextLock,		L"<icon29986> Destro "..S.TextLock},
	[16]	= {L"<icon29982> Securing",				L"<icon29993> Order securing",			L"<icon29988> Destro securing"},
}

-- Keep tooltip status line.
S.KeepTooltipDefault =
{
	[0] = L"<icon29995> Neutral Keep",
	[1] = L"<icon29998> Order Keep",
	[2] = L"<icon29996> Destro Keep",
}
S.KeepTooltip = BuildStateTable
{
	[1]		= {L"<icon29995> Neutral Keep",	L"<icon29998> Order Keep",	L"<icon29996> Destro Keep"},
	[2]		= {L"<icon29995> Under Attack",	L"<icon29999> Under Attack",L"<icon29997> Under Attack"},
	[3]		= {L"<icon29995> Under Attack",	L"<icon29999> Under Attack",L"<icon29997> Under Attack"},
	[4]		= {L"<icon29995> Under Attack",	L"<icon29999> Under Attack",L"<icon29997> Under Attack"},
	[5]		= {L"<icon29995> Neutral Keep",	L"<icon29998> Order Keep",	L"<icon29996> Destro Keep"},
	[6]		= {L"<icon29995> Neutral Keep",	L"<icon29998> Order Keep",	L"<icon29996> Destro Keep"},
	[16]	= {L"<icon29995> Neutral ",		L"<icon29998> Order ",		L"<icon29996> Destro "},
}

-- Prefix for the "what is being hit" tooltip line. Only the keep state matters
-- for the door lines, the owner only changes the captured wording.
S.KeepStatusPrefixDefault = {[0]=L"7,0", [1]=L"7,1", [2]=L"7,2"}
S.KeepStatusPrefix = BuildStateTable
{
	[1] = {L"", L"", L""},
	[2] = {L"<icon29980> Outer Door: ",	L"<icon29980> Outer Door: ",		L"<icon29980> Outer Door: "},
	[3] = {L"<icon29980> Inner Door: ",	L"<icon29980> Inner Door: ",		L"<icon29980> Inner Door: "},
	[4] = {L"<icon29981> Lord: ",		L"<icon29981> Lord: ",				L"<icon29981> Lord: "},
	[5] = {L"5,0",						L"Captured, Order Controlled",		L"Captured, Destro Controlled"},
	[6] = {S.TextLock,					S.TextLock,							S.TextLock},
}

-- Keep rank as stars.
S.KeepRankText =
{
	[1] = L"1 <icon43>",
	[2] = L"2 <icon43><icon43>",
	[3] = L"3 <icon43><icon43><icon43>",
	[4] = L"4 <icon43><icon43><icon43><icon43>",
	[5] = L"5 <icon43><icon43><icon43><icon43><icon43>",
}
S.KeepRankTextDefault = L""

-- Server population buckets, optionally shown as the head count range instead.
S.PopulationRanges =
{
	["Scouts"]		= L"0-9",
	["Parties"]		= L"10-24",
	["Warbands"]	= L"25-99",
	["Vanguard"]	= L"100-199",
	["Battlehost"]	= L"200-299",
	["Warhost"]		= L"300+",
}

-- City siege stage descriptions.
S.CityMessage =
{
	[1]		= L"No Siege Active",
	[2]		= L"city siege about to start",
	[3]		= L"Signup for sieges",
	[4]		= L"DEFENDED",
	[5]		= L"ATTACKERS WIN",
	[8]		= L"Sieges active, signup closed",
	[10]	= L"Siege fully ended",
}

-- Chat channel prefixes for the broadcast menu.
S.BroadcastChannels = {L"/say ", L"/party ", L"/warband ", L"/2 ", L"/t4 "}

-- U+00B7 MIDDLE DOT, written as an escape so this file stays plain ASCII. Used
-- as the separator between the two zone names on a banner and inside broadcasts.
S.Separator = L" \183 "
