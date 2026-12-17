--!nonstrict
-- Theme and widgets of the debug menu (StarterPlayerScripts.DebugUi), shared
-- by its host (BladesDebug) and the plug-in tabs it loads (DebugTools,
-- DebugTune). Every widget works under any Frame with a UIListLayout: the
-- caller passes the LayoutOrder (`order`), there is no hidden counter here.
--   ui.THEME                    bg, item, itemOn, text, dim, accent, good, warn, bad
--   ui.FONT / ui.BOLD / ui.MONO GothamMedium / GothamBold / Code
--   ui.WIDTH                    content width of a page, px
--   ui.make(class, props, parent?)          an instance with these properties
--   ui.rounded(inst, radius?)  ui.pad(inst, px)
--   ui.button(parent, text, order?)         caller sets Size unless the parent is a grid
--   ui.setOn(button, on)                    lit (itemOn) / unlit (item)
--   ui.heading(parent, text, order?)        full width, 16 px, bold, dim
--   ui.label(parent, text, order?, mono?)   full width, wraps, grows with its text
--                                           (dim; mono: text colour, Code)
--   ui.grid(parent, cellWidthScale, cellHeight, order?)
--   ui.row(parent, height, order?)          full width, laid out left to right
--   ui.list(parent, order?)                 full width, grows, laid out top to bottom
--   ui.input(parent, text, order?)          a TextBox styled like a button; caller sets Size
--   ui.section(parent, title, order?, open?) -> (body, header)
--                                           collapsible: the header toggles
--                                           body.Visible, and its mark follows
--                                           body.Visible however it is set
-- Pure widget code: tested in tests/DebugUi.luau.

local ui = {}

ui.THEME = {
	bg = Color3.fromRGB(16, 18, 24),
	item = Color3.fromRGB(40, 44, 56),
	itemOn = Color3.fromRGB(36, 86, 112),
	text = Color3.fromRGB(230, 233, 240),
	dim = Color3.fromRGB(150, 156, 172),
	accent = Color3.fromRGB(60, 210, 255),
	good = Color3.fromRGB(90, 220, 120),
	warn = Color3.fromRGB(255, 150, 40),
	bad = Color3.fromRGB(255, 85, 85),
}
ui.FONT = Enum.Font.GothamMedium
ui.BOLD = Enum.Font.GothamBold
ui.MONO = Enum.Font.Code
ui.WIDTH = 300

local THEME = ui.THEME

function ui.make(className: string, props, parent: Instance?)
	local inst = Instance.new(className)
	for k, v in props do
		inst[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end
local make = ui.make

function ui.rounded(inst: Instance, radius: number?)
	return make("UICorner", { CornerRadius = UDim.new(0, radius or 4) }, inst)
end

function ui.pad(inst: Instance, px: number)
	return make("UIPadding", {
		PaddingTop = UDim.new(0, px),
		PaddingBottom = UDim.new(0, px),
		PaddingLeft = UDim.new(0, px),
		PaddingRight = UDim.new(0, px),
	}, inst)
end

function ui.button(parent: Instance, text: string, order: number?): TextButton
	local b = make("TextButton", {
		LayoutOrder = order or 0,
		BackgroundColor3 = THEME.item,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		Font = ui.FONT,
		TextSize = 12,
		TextColor3 = THEME.text,
		Text = text,
	}, parent)
	ui.rounded(b)
	return b
end

function ui.setOn(button: GuiObject, on: boolean)
	button.BackgroundColor3 = if on then THEME.itemOn else THEME.item
end

function ui.heading(parent: Instance, text: string, order: number?): TextLabel
	return make("TextLabel", {
		LayoutOrder = order or 0,
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundTransparency = 1,
		Font = ui.BOLD,
		TextSize = 12,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = text,
	}, parent)
end

function ui.label(parent: Instance, text: string, order: number?, mono: boolean?): TextLabel
	return make("TextLabel", {
		LayoutOrder = order or 0,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Font = if mono then ui.MONO else ui.FONT,
		TextSize = 12,
		TextWrapped = true,
		TextColor3 = if mono then THEME.text else THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = text,
	}, parent)
end

function ui.grid(parent: Instance, cellWidthScale: number, cellHeight: number, order: number?): Frame
	local f = make("Frame", {
		LayoutOrder = order or 0,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, parent)
	make("UIGridLayout", {
		CellSize = UDim2.new(cellWidthScale, -4, 0, cellHeight),
		CellPadding = UDim2.fromOffset(4, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, f)
	return f
end

function ui.row(parent: Instance, height: number, order: number?): Frame
	local f = make("Frame", {
		LayoutOrder = order or 0,
		Size = UDim2.new(1, 0, 0, height),
		BackgroundTransparency = 1,
	}, parent)
	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, f)
	return f
end

function ui.list(parent: Instance, order: number?): Frame
	local f = make("Frame", {
		LayoutOrder = order or 0,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, parent)
	make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, f)
	return f
end

function ui.input(parent: Instance, text: string, order: number?): TextBox
	local box = make("TextBox", {
		LayoutOrder = order or 0,
		BackgroundColor3 = THEME.item,
		BorderSizePixel = 0,
		ClearTextOnFocus = false,
		Font = ui.MONO,
		TextSize = 12,
		TextColor3 = THEME.text,
		PlaceholderColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Text = text,
	}, parent)
	ui.rounded(box)
	make("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }, box)
	return box
end

-- A header button over a body list; the body is shown while open. The mark
-- ("-" open, "+" closed) follows body.Visible, so code that opens or closes
-- the body directly keeps the header right.
function ui.section(parent: Instance, title: string, order: number?, open: boolean?): (Frame, TextButton)
	local holder = make("Frame", {
		Name = "Section",
		LayoutOrder = order or 0,
		Size = UDim2.fromScale(1, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
	}, parent)
	make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, holder)
	local header = make("TextButton", {
		Name = "Header",
		LayoutOrder = 0,
		Size = UDim2.new(1, 0, 0, 18),
		BackgroundColor3 = THEME.item,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
		AutoButtonColor = true,
		Font = ui.BOLD,
		TextSize = 12,
		TextColor3 = THEME.dim,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
	}, holder)
	ui.rounded(header)
	make("UIPadding", { PaddingLeft = UDim.new(0, 6) }, header)
	local body = ui.list(holder, 1)
	body.Name = "Body"
	body.Visible = open == true
	local function mark()
		header.Text = (if body.Visible then "-  " else "+  ") .. title
	end
	mark()
	body:GetPropertyChangedSignal("Visible"):Connect(mark)
	header.Activated:Connect(function()
		body.Visible = not body.Visible
	end)
	return body, header
end

return ui
