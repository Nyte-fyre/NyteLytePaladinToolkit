local _, PK = ...

-- Copy/paste windows. Once NyteCore is running they use its shared text
-- window (the same one every Nyte addon uses); the window below is only the
-- fallback for when the addon is dormant without NyteCore. Two modes:
--  * Show(title, text): read-only, for probe output, logs, errors and exports.
--    "Select all" is a button because clicking into an EditBox can clear a
--    script-driven selection.
--  * ShowInput(title, hint, onAccept): editable, for pasting an import
--    string; the accept button calls onAccept(text).

local L = PK.L
local CopyWindow = {}
PK.CopyWindow = CopyWindow

local frame, editBox, titleText, scroll, selectAll, accept, hint
local mode, onAcceptFn

local function Build()
	frame = PK.Theme.CreateWindow("NyteLytePaladinToolkitCopyWindow", PK.displayName, 720, 540)
	titleText = frame.titleText

	-- Text well in the shared style (like NyteCore's text window): a flat
	-- inset box with a wheel-scrolled edit box, no Blizzard scroll template.
	local pad = PK.NC.style.pad
	local well = CreateFrame("Frame", nil, frame)
	well:SetPoint("TOPLEFT", pad, -48)
	well:SetPoint("BOTTOMRIGHT", -pad, 46)
	PK.Theme.StyleFrame(well, { bg = "bgAlt" })

	scroll = CreateFrame("ScrollFrame", nil, well)
	scroll:SetPoint("TOPLEFT", 4, -4)
	scroll:SetPoint("BOTTOMRIGHT", -4, 4)
	scroll:EnableMouseWheel(true)
	scroll:SetScript("OnMouseWheel", function(self, delta)
		local range = self:GetVerticalScrollRange() or 0
		self:SetVerticalScroll(math.max(0, math.min(range, (self:GetVerticalScroll() or 0) - delta * 30)))
	end)

	editBox = CreateFrame("EditBox", nil, scroll)
	editBox:SetMultiLine(true)
	editBox:SetAutoFocus(false)
	editBox:SetMaxLetters(0)
	PK.Theme.Font(editBox, "small", "text")
	editBox:SetWidth(680)
	editBox:SetHeight(440)
	-- Keep the cursor in view while typing or pasting.
	editBox:SetScript("OnCursorChanged", function(_, _, y, _, h)
		local top, height = scroll:GetVerticalScroll() or 0, scroll:GetHeight() or 0
		y = -(y or 0)
		if y < top then
			scroll:SetVerticalScroll(y)
		elseif y + (h or 0) > top + height then
			scroll:SetVerticalScroll(y + (h or 0) - height)
		end
	end)
	editBox:SetScript("OnEscapePressed", function(self)
		self:ClearFocus()
		frame:Hide()
	end)
	-- Read-only mode: typing restores the original text.
	editBox:SetScript("OnTextChanged", function(self, userInput)
		if mode == "read" and userInput and self.original then
			self:SetText(self.original)
			self:HighlightText()
		end
	end)
	scroll:SetScrollChild(editBox)
	well:EnableMouse(true)
	well:SetScript("OnMouseDown", function()
		editBox:SetFocus()
	end)

	selectAll = PK.Theme.Button(frame, L["Select all"], 120, function()
		editBox:SetFocus()
		editBox:HighlightText()
	end)
	selectAll:SetPoint("BOTTOMLEFT", pad, 14)

	accept = PK.Theme.Button(frame, L["Import"], 120, function()
		if onAcceptFn and onAcceptFn(editBox:GetText()) then
			frame:Hide()
		end
	end)
	accept:SetPoint("BOTTOMLEFT", pad, 14)

	hint = PK.Theme.Text(frame, "", "small", "dim")
	hint:SetPoint("LEFT", selectAll, "RIGHT", 10, 0)

	local close = PK.Theme.Button(frame, L["Close"], 90, function()
		frame:Hide()
	end)
	close:SetPoint("BOTTOMRIGHT", -pad, 14)
end

local function core()
	return PK.NC and PK.NC.ShowTextWindow and PK.NC
end

function CopyWindow:Show(title, text)
	local nc = core()
	if nc then
		nc:ShowTextWindow({ title = title or PK.displayName, note = L["Press Ctrl+C to copy. Esc closes."],
			text = text or "", readOnly = true, width = 720, height = 540 })
		return
	end
	if not frame then
		Build()
	end
	mode = "read"
	selectAll:Show()
	accept:Hide()
	hint:SetText(L["then Ctrl+C to copy. Esc closes."])
	titleText:SetText(title or PK.displayName)
	editBox.original = text or ""
	editBox:SetText(editBox.original)
	editBox:SetCursorPosition(0)
	scroll:SetVerticalScroll(0)
	frame:Show()
end

-- onAccept(text) returns true to close the window (e.g. after a successful import).
-- (With NyteCore, onAccept may also return false, message: shown in the window.)
function CopyWindow:ShowInput(title, hintText, onAccept)
	local nc = core()
	if nc then
		nc:ShowTextWindow({ title = title or PK.displayName, note = hintText or L["Paste with Ctrl+V."], text = "",
			width = 560, height = 340,
			buttons = { { text = L["Import"], onClick = function(text)
				return onAccept(text)
			end } } })
		return
	end
	if not frame then
		Build()
	end
	mode = "input"
	onAcceptFn = onAccept
	selectAll:Hide()
	accept:Show()
	hint:SetText(hintText or L["Paste with Ctrl+V."])
	titleText:SetText(title or PK.displayName)
	editBox.original = nil
	editBox:SetText("")
	scroll:SetVerticalScroll(0)
	frame:Show()
	editBox:SetFocus()
end

function CopyWindow:Hide()
	local tw = _G.NyteCoreTextWindow
	if tw and tw.Hide then
		tw:Hide()
	end
	if frame then
		frame:Hide()
	end
end
