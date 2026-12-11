--------------------------------------------------------------------------------
-- RoR_SoR - JSON decoder
--
-- A small recursive-descent decoder written for the shape of data the server
-- actually sends: compact, ASCII, no whitespace, no deeply nested structures.
--
-- The shared "json" module walks strings one character at a time and builds the
-- result with `val .. c`, which is quadratic in the length of every string it
-- decodes and allocates a throwaway string per character. This decoder finds the
-- closing quote in one search and slices the string once. Escaped strings (guild
-- names, which System.Text.Json emits as \uXXXX) take a slower path that still
-- only allocates one piece per escape run.
--
-- No table recycling: on the only path that reaches the decoder the payload has
-- genuinely changed, which happens a handful of times a second at most, and a
-- decoded status packet is about a dozen small tables. Keeping the decoder
-- stateless is worth more than the garbage it avoids.
--------------------------------------------------------------------------------

RoR_SoR_Json = {}

local sbyte		= string.byte
local ssub		= string.sub
local sfind		= string.find
local smatch	= string.match
local schar		= string.char
local tconcat	= table.concat
local tonumber	= tonumber
local error		= error

-- Byte values used by the scanner.
local B_TAB		= 9
local B_LF		= 10
local B_CR		= 13
local B_SPACE	= 32
local B_QUOTE	= 34
local B_COMMA	= 44
local B_MINUS	= 45
local B_COLON	= 58
local B_LBRACKET = 91
local B_RBRACKET = 93
local B_LBRACE	= 123
local B_RBRACE	= 125
local B_0		= 48
local B_9		= 57

local ESCAPES =
{
	["b"]	= "\b",
	["f"]	= "\f",
	["n"]	= "\n",
	["r"]	= "\r",
	["t"]	= "\t",
	['"']	= '"',
	["\\"]	= "\\",
	["/"]	= "/",
}

local ParseValue

local function Fail(pos, what)
	error("RoR_SoR_Json: expected "..what.." at position "..pos, 0)
end

-- Advances past any whitespace. Compact server payloads exit after one byte
-- read, which is why this is not a pattern match.
local function SkipWhitespace(s, pos)
	local b = sbyte(s, pos)
	while b == B_SPACE or b == B_TAB or b == B_LF or b == B_CR do
		pos = pos + 1
		b = sbyte(s, pos)
	end
	return pos
end

-- `pos` points at the first character after the opening quote.
-- Returns the decoded string and the position after the closing quote.
local function ParseString(s, pos)
	local closeAt = sfind(s, '"', pos, true)
	if not closeAt then Fail(pos, "closing quote") end

	-- Fast path: no escape before the closing quote, so the value is one slice.
	local escapeAt = sfind(s, "\\", pos, true)
	if not escapeAt or escapeAt > closeAt then
		return ssub(s, pos, closeAt - 1), closeAt + 1
	end

	local pieces, count = {}, 0
	local at = pos

	while true do
		-- Character class holding a quote and a backslash.
		local stop = sfind(s, '["\\]', at)
		if not stop then Fail(at, "closing quote") end

		if stop > at then
			count = count + 1
			pieces[count] = ssub(s, at, stop - 1)
		end

		if sbyte(s, stop) == B_QUOTE then
			return tconcat(pieces, "", 1, count), stop + 1
		end

		local escape = ssub(s, stop + 1, stop + 1)
		count = count + 1

		if escape == "u" then
			-- The game renders Latin-1; anything above that has no glyph, so it
			-- becomes a question mark rather than a mangled multi-byte sequence.
			local code = tonumber(ssub(s, stop + 2, stop + 5), 16)
			pieces[count] = (code and code < 256) and schar(code) or "?"
			at = stop + 6
		else
			pieces[count] = ESCAPES[escape] or escape
			at = stop + 2
		end
	end
end

local function ParseObject(s, pos)
	local obj = {}

	pos = SkipWhitespace(s, pos)
	if sbyte(s, pos) == B_RBRACE then
		return obj, pos + 1
	end

	while true do
		if sbyte(s, pos) ~= B_QUOTE then Fail(pos, "object key") end

		local key
		key, pos = ParseString(s, pos + 1)

		pos = SkipWhitespace(s, pos)
		if sbyte(s, pos) ~= B_COLON then Fail(pos, "':'") end

		-- A null value leaves the key unset, which is what every caller wants.
		obj[key], pos = ParseValue(s, pos + 1)

		pos = SkipWhitespace(s, pos)
		local b = sbyte(s, pos)

		if b == B_COMMA then
			pos = SkipWhitespace(s, pos + 1)
		elseif b == B_RBRACE then
			return obj, pos + 1
		else
			Fail(pos, "',' or '}'")
		end
	end
end

local function ParseArray(s, pos)
	local arr, count = {}, 0

	pos = SkipWhitespace(s, pos)
	if sbyte(s, pos) == B_RBRACKET then
		return arr, pos + 1
	end

	while true do
		count = count + 1
		arr[count], pos = ParseValue(s, pos)

		pos = SkipWhitespace(s, pos)
		local b = sbyte(s, pos)

		if b == B_COMMA then
			pos = pos + 1
		elseif b == B_RBRACKET then
			return arr, pos + 1
		else
			Fail(pos, "',' or ']'")
		end
	end
end

ParseValue = function(s, pos)
	pos = SkipWhitespace(s, pos)
	local b = sbyte(s, pos)

	if b == B_QUOTE then
		return ParseString(s, pos + 1)
	elseif b == B_LBRACE then
		return ParseObject(s, pos + 1)
	elseif b == B_LBRACKET then
		return ParseArray(s, pos + 1)
	elseif b == B_MINUS or (b and b >= B_0 and b <= B_9) then
		local text = smatch(s, "^%-?%d+%.?%d*[eE]?[-+]?%d*", pos)
		local value = tonumber(text)
		if not value then Fail(pos, "a number") end
		return value, pos + #text
	elseif ssub(s, pos, pos + 3) == "true" then
		return true, pos + 4
	elseif ssub(s, pos, pos + 4) == "false" then
		return false, pos + 5
	elseif ssub(s, pos, pos + 3) == "null" then
		return nil, pos + 4
	end

	Fail(pos, "a value")
end

--
-- Decodes a JSON document. `startPos` lets a caller skip a known prefix without
-- slicing the string first.
--
function RoR_SoR_Json.Decode(text, startPos)
	local value = ParseValue(text, startPos or 1)
	return value
end
