--!strict
-- The sidebar panel: one row per open checkout, indented under its parent. Clicks go to the
-- window half unchanged (no `event` here), keyed `open:<id>:<row>` and `fold:<id>:<row>`.

type Row = {
	id: number,
	depth: number,
	label: string,
	meta: string?,
	tabs: number,
	fold: ("open" | "closed")?,
	status: string?,
	current: boolean,
}

type Model = { rows: { Row } }

local function span(ui: PaneUI, key: string, parent: string, class: string, text: string?)
	ui.el(key, parent, "span")
	ui.classes(key, class)
	if text then
		ui.text(key, text)
	end
end

local function draw(ui: PaneUI, model: Model)
	ui.remove("list")
	ui.el("list", "", "div")
	ui.classes("list", "wt-list")
	if #model.rows == 0 then
		span(ui, "empty", "list", "wt-empty", "열린 Git 체크아웃 없음")
		return
	end
	for pos, r in model.rows do
		local suffix = r.id .. ":" .. pos
		local row = "row:" .. suffix
		ui.el(row, "list", "div")
		-- ponytail: depth classes stop at 8; deeper rows keep that indent.
		ui.classes(
			row,
			"wt-row wt-d" .. math.min(r.depth, 8) .. (if r.current then " wt-current" elseif r.tabs == 0 then " wt-closed" else "")
		)

		local fold = "fold:" .. suffix
		span(ui, fold, row, "wt-fold", if r.fold == "closed" then "▸" elseif r.fold then "▾" else nil)
		if r.fold then
			ui.bind(fold, "click")
		end

		local open = "open:" .. suffix
		span(ui, open, row, "wt-open")
		ui.bind(open, "click")
		span(ui, open .. ":label", open, "wt-label", r.label)
		if r.meta then
			span(ui, open .. ":meta", open, "wt-meta", r.meta)
		end
		if r.tabs > 1 then
			span(ui, open .. ":tabs", open, "wt-tabs", "×" .. r.tabs)
		end
		if r.status then
			span(ui, open .. ":status", open, "wt-status wt-" .. r.status)
		end
	end
end

return {
	mount = draw,
	update = draw,
}
