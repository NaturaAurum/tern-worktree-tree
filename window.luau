--!strict
-- Window half: every repository with an open tab lists all its worktrees (`git worktree list`),
-- arranged as herdrd does, in the sidebar. A row opens its checkout's tab, or a new tab there.

local tree = require("./tree")

local MOUNT = "tree"
-- ponytail: open cwds and repos are probed again on this period; watch .git files if it ever costs.
local REFRESH_MS = 5000
local SETTLE_MS = 120

-- Per tab cwd: checkout root and shared git dir.
local CWD_PROBE = [[cd "$1" || exit 1
exec git rev-parse --path-format=absolute --show-toplevel --git-common-dir]]

-- Per repository: its worktrees with physical paths (to match rev-parse), then herdr-parent.
local REPO_PROBE = [[cd "$1" || exit 1
git worktree list --porcelain | while IFS= read -r line; do
  case $line in
    "worktree "*) p=${line#worktree }; printf 'worktree %s\n' "$(cd "$p" 2>/dev/null && pwd -P || printf '%s' "$p")" ;;
    *) printf '%s\n' "$line" ;;
  esac
done
echo --
git config --local --get-regexp '^branch\..*\.herdr-parent$'
exit 0]]

type Checkout = { root: string, repo: string }
type Repo = { list: { tree.Worktree }, parents: { [string]: string } }
type Probe<T> = { at: number, value: T | false }

type TabRef = { tab: number, session: number, pane: number }
type Entry = { key: string, label: string, branch: string?, tabs: { TabRef } }

local cwd_probes: { [string]: Probe<Checkout> } = {}
local repo_probes: { [string]: Probe<Repo> } = {}
local inflight: { [string]: boolean } = {}
local entries: { Entry } = {}
local settle_pending = false

local function basename(path: string): string
	return string.match(path, "([^/]+)/*$") or path
end

local function folded(): { [string]: boolean }
	local value = tern.kv.get("folded")
	return if type(value) == "table" then value else {}
end

local render: (cx: WindowCx) -> ()

-- Runs `script` for `arg` once per REFRESH_MS; `parse` turns stdout into the cached value.
local function probe<T>(cache: { [string]: Probe<T> }, script: string, arg: string, parse: (string) -> T?)
	local p = cache[arg]
	local id = script .. arg
	if (p and tern.now() - p.at <= REFRESH_MS) or inflight[id] then
		return
	end
	inflight[id] = true
	local ok = pcall(tern.process.run, { "/bin/sh", "-c", script, "sh", arg }, {
		env = { LC_ALL = "C" },
		timeout_ms = 5000,
	}, function(result: ProcessResult, cx: WindowCx?)
		inflight[id] = nil
		local value = if result.status == 0 then parse(result.stdout) else nil
		cache[arg] = { at = tern.now(), value = if value == nil then false else value }
		if cx then
			render(cx)
		end
	end)
	if not ok then
		inflight[id] = nil
		cache[arg] = { at = tern.now(), value = false }
	end
end

local function parse_cwd(stdout: string): Checkout?
	local root, repo = string.match(stdout, "^([^\n]+)\n([^\n]+)")
	return if root and repo then { root = root, repo = repo } else nil
end

local function parse_repo(stdout: string): Repo?
	local list, parents = tree.parse_worktrees(stdout)
	return { list = list, parents = parents }
end

render = function(cx: WindowCx)
	local session_order: { [number]: number } = {}
	local current_session: number? = nil
	for i, s in cx.session:sessions() do
		session_order[s.id] = i
		if s.current then
			current_session = s.id
		end
	end
	local tabs = cx.session:tabs()
	table.sort(tabs, function(a, b)
		local sa, sb = session_order[a.session] or 0, session_order[b.session] or 0
		return if sa ~= sb then sa < sb else a.position < b.position
	end)

	local agents: { [number]: tree.Status } = {}
	for _, agent in cx.agents:list() do
		if agent.state ~= "exited" then
			agents[agent.pane] = agent.state :: tree.Status
		end
	end
	local tab_status: { [number]: tree.Status } = {}
	for _, p in cx.session:panes() do
		local s = agents[p.pane]
		if s and p.tab then
			tab_status[p.tab] = tree.stronger(tab_status[p.tab], s)
		end
	end
	local focused = cx.session:focused()

	-- Repositories in order of their first tab, and the tabs of each checkout.
	local repos: { string } = {}
	local tabs_by_root: { [string]: { TabRef } } = {}
	local status_by_root: { [string]: tree.Status } = {}
	local current_root: string? = nil
	for _, t in tabs do
		local cwd = t.cwd or ""
		if cwd ~= "" then
			probe(cwd_probes, CWD_PROBE, cwd, parse_cwd)
			local p = cwd_probes[cwd]
			local c = if p and p.value then p.value else nil
			if c then
				if not table.find(repos, c.repo) then
					table.insert(repos, c.repo)
				end
				local list = tabs_by_root[c.root] or {}
				tabs_by_root[c.root] = list
				table.insert(list, { tab = t.id, session = t.session, pane = t.pane })
				status_by_root[c.root] = tree.stronger(status_by_root[c.root], tab_status[t.id])
				if t.session == current_session and t.pane == focused then
					current_root = c.root
				end
			end
		end
	end

	local nodes: { tree.Node } = {}
	local next_entries: { Entry } = {}
	for _, repo in repos do
		probe(repo_probes, REPO_PROBE, repo, parse_repo)
		local p = repo_probes[repo]
		local r = if p and p.value then p.value else nil
		if r then
			for _, w in r.list do
				table.insert(nodes, {
					key = w.root,
					repo = repo,
					linked = w.linked,
					branch = w.branch,
					parent_branch = if w.branch then r.parents[w.branch] else nil,
					status = status_by_root[w.root],
					current = w.root == current_root,
				})
				table.insert(next_entries, {
					key = w.root,
					label = basename(w.root),
					branch = w.branch,
					tabs = tabs_by_root[w.root] or {},
				})
			end
		end
	end
	entries = next_entries

	local rows = {}
	for _, r in tree.arrange(nodes, folded()) do
		local n, e = nodes[r.node], next_entries[r.node]
		-- herdrd names a nested checkout by its branch, without a `worktree/` prefix.
		local label, meta = e.label, e.branch
		if r.depth > 0 and n.branch then
			label, meta = string.gsub(n.branch, "^worktree/", ""), nil
		elseif meta == label then
			meta = nil
		end
		table.insert(rows, {
			id = r.node,
			depth = r.depth,
			label = label,
			meta = meta,
			tabs = #e.tabs,
			fold = if r.has_children and not r.revealed then (if r.folded then "closed" else "open") else nil,
			status = r.status,
			current = n.current,
		})
	end
	tern.ui.update(MOUNT, { rows = rows })
end

local function settle()
	if settle_pending then
		return
	end
	settle_pending = true
	tern.timer(SETTLE_MS, function(cx)
		settle_pending = false
		if cx then
			render(cx)
		end
	end)
end

local function tick(cx: WindowCx?)
	if cx then
		render(cx)
	end
	tern.timer(REFRESH_MS, tick)
end

-- A row opens its checkout: the first of its tabs, the next one when a tab of it is in front,
-- or a new tab there when none is open.
local function open(cx: WindowCx, e: Entry)
	if #e.tabs == 0 then
		cx.layout:new_tab({ cwd = e.key })
		return
	end
	local current_session = cx.sessions:current().id
	local focused = cx.session:focused()
	local pick = e.tabs[1]
	for i, t in e.tabs do
		if t.session == current_session and t.pane == focused then
			pick = e.tabs[i % #e.tabs + 1]
			break
		end
	end
	if pick.session ~= current_session then
		cx.sessions:switch(pick.session)
	end
	cx.layout:focus(pick.pane)
end

tern.ui.mount(MOUNT, {
	ui = "side",
	slot = "sidebar.panel",
	model = { rows = {} },
	event = function(ev, cx)
		local kind, id = string.match(ev.key, "^(%a+):(%d+):")
		local e = entries[tonumber(id) or 0]
		if not e then
			return
		end
		if kind == "fold" then
			local f = folded()
			f[e.key] = if f[e.key] then nil else true
			tern.kv.set("folded", f)
			render(cx)
		elseif kind == "open" then
			open(cx, e)
		end
	end,
})

for _, name in { "focus", "cwd", "tab_created", "tab_closed", "pane_created", "pane_closed", "session_ended", "agent_state", "agent_finished" } do
	tern.on(name, function(_ev, _cx)
		settle()
	end)
end
tern.timer(0, tick)
