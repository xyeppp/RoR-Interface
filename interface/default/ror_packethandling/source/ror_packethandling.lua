-- ror_PacketHandling
--
-- Routes Channel 9 "packets" (server -> addon messages that arrive as ordinary
-- chat text) to whichever addon asked for them.
--
-- Dispatch is table driven. A registered phrase is the prefix of the packet
-- text, so rather than testing the packet against every phrase in turn we look
-- up the text's prefix directly. We try the longest registered phrase length
-- first and stop at the first hit, so a packet costs at most one table lookup
-- per *distinct phrase length* registered, and usually far fewer. That count
-- does not grow as more addons register - two mods both claiming 9 character
-- ids cost the same as one.
--
-- One prefix owns exactly one callback. Longest match wins: "GUILD_VAULT_START"
-- beats "GUILD_VAULT" for a GUILD_VAULT_START packet, and only the winner runs.

ror_PacketHandling = {}

-- [phrase] = callbackFunction
ror_PacketHandling.RP = {}

local registered = ror_PacketHandling.RP

local ssub = string.sub
local tsort = table.sort

-- The distinct lengths of every registered phrase, longest first. This is what
-- turns dispatch into lookups: it is the set of prefix sizes worth slicing off
-- a packet. Longest first makes the first hit the most specific one.
local lengths = {}

local function SortDescending(a, b)
	return a > b
end

-- Rebuilt whenever the registrations change, which only happens at load time
-- and on zone changes. Cheap enough at that rate to just recompute instead of
-- tracking how many phrases share each length.
local function RebuildLengths()
	local seen = {}

	for i = #lengths, 1, -1 do
		lengths[i] = nil
	end

	for phrase in pairs(registered) do
		local len = #phrase
		if not seen[len] then
			seen[len] = true
			lengths[#lengths + 1] = len
		end
	end

	tsort(lengths, SortDescending)
end

function ror_PacketHandling.OnInitialize()
	RegisterEventHandler(TextLogGetUpdateEventId("Chat"), "ror_PacketHandling.OnChatLogUpdated")
end

function ror_PacketHandling.OnShutdown()
	UnregisterEventHandler(TextLogGetUpdateEventId("Chat"), "ror_PacketHandling.OnChatLogUpdated")
end

function ror_PacketHandling.OnChatLogUpdated(updateType, filterType)
	if updateType == SystemData.TextLogUpdate.ADDED then
		if filterType == SystemData.ChatLogFilters.CHANNEL_9 then
			local _, filterId, text = TextLogGetEntry("Chat", TextLogGetNumEntries("Chat") - 1)
			ror_PacketHandling.DoCallback(tostring(text))
		end
	end
end

function ror_PacketHandling.Register(phrase, callbackFunction)
	if phrase == nil or callbackFunction == nil then
		ERROR(L"Need to specify a Phrase and/or Callback Function")
		return
	end

	phrase = tostring(phrase)

	local existing = registered[phrase]
	if existing then
		-- Registering the same handler twice is a no-op. Addons re-run their
		-- setup after a zone load, and silently stacking the callback would
		-- make it fire once per registration.
		if existing ~= callbackFunction then
			ERROR(towstring("ror_PacketHandling: '"..phrase.."' is already registered by another addon"))
		end
		return
	end

	registered[phrase] = callbackFunction
	RebuildLengths()
end

function ror_PacketHandling.Unregister(phrase, callbackFunction)
	if phrase == nil or callbackFunction == nil then
		ERROR(L"Need to specify a Phrase and/or Callback Function")
		return
	end

	phrase = tostring(phrase)

	-- Only the owner may drop a phrase.
	if registered[phrase] ~= callbackFunction then return end

	registered[phrase] = nil
	RebuildLengths()
end

-- Runs the handler that owns the longest prefix of Text. Extra arguments are
-- forwarded to it after the packet text.
function ror_PacketHandling.DoCallback(Text, ...)
	for i = 1, #lengths do
		local callback = registered[ssub(Text, 1, lengths[i])]
		if callback then
			return ror_PacketHandling.Pcall(callback, Text, ...)
		end
	end
end

function ror_PacketHandling.Pcall(command, ...)
	local success, errmsg = pcall(command, ...)
	if not success then
		EA_ChatWindow.Print(L"ror_PacketHandling got an error from a registered function:")
		EA_ChatWindow.Print(towstring(errmsg))
	end
end

function ror_PacketHandling.debug(TextData)
	DEBUG(towstring(TextData))
end
