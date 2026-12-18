--!strict
-- Pure worktree tree: the herdrd Spaces rules (src/workspace.rs `resolve_worktree_parents`,
-- src/client/shell/sidebar.rs `workspace_parents` and `space_projection`) over open checkouts.
-- No tern globals, so tree_test.luau runs it under plain `luau`.

local tree = {}

export type Status = "waiting_input" | "working" | "idle"

export type Node = {
	--- Checkout root; also the fold key.
	key: string,
	--- Shared git dir: every checkout of one repository has the same one.
	repo: string,
	linked: boolean,
	branch: string?,
	--- `branch.<branch>.herdr-parent` from the repository's local config.
	parent_branch: string?,
	status: Status?,
	current: boolean,
}

export type Row = {
	node: number,
	depth: number,
	has_children: boolean,
	folded: boolean,
	--- The node's own status, or its subtree's while folded.
	status: Status?,
	--- A current node shown under its folded ancestor.
	revealed: boolean,
}

local RANK: { [string]: number } = { waiting_input = 3, working = 2, idle = 1 }

local function stronger(a: Status?, b: Status?): Status?
	if a == nil then
		return b
	end
	if b == nil then
		return a
	end
	return if RANK[b] > RANK[a] then b else a
end
tree.stronger = stronger

export type Worktree = { root: string, branch: string?, linked: boolean }

--- Parses the repo probe: `git worktree list --porcelain`, a `--` line, then
--- `git config --get-regexp` lines `branch.<b>.herdr-parent <parent>`. Bare and prunable
--- entries are left out; the first entry is the main checkout.
function tree.parse_worktrees(stdout: string): ({ Worktree }, { [string]: string })
	local list: { Worktree } = {}
	local parents: { [string]: string } = {}
	local cur: { root: string, branch: string?, skip: boolean }? = nil
	local first = true
	local in_config = false
	local function flush()
		if cur and not cur.skip then
			table.insert(list, { root = cur.root, branch = cur.branch, linked = not first })
		end
		if cur then
			first = false
		end
		cur = nil
	end
	for _, line in string.split(stdout, "\n") do
		if in_config then
			local child, parent = string.match(line, "^branch%.(.+)%.herdr%-parent (.+)$")
			if child and parent then
				parents[child] = parent
			end
		elseif line == "--" then
			flush()
			in_config = true
		elseif string.sub(line, 1, 9) == "worktree " then
			flush()
			cur = { root = string.sub(line, 10), branch = nil, skip = false }
		elseif cur then
			local ref = string.match(line, "^branch refs/heads/(.+)$")
			if ref then
				cur.branch = ref
			elseif line == "bare" or string.sub(line, 1, 8) == "prunable" then
				cur.skip = true
			end
		end
	end
	flush()
	return list, parents
end

--- Parent index per node. A `herdr-parent` names the only open linked checkout of that branch in
--- the same repository; a cycle of such links loses its lowest index's link. Otherwise a linked
--- checkout hangs under its repository's first main checkout.
function tree.parents(nodes: { Node }): { number? }
	local by_branch: { [string]: number | false } = {}
	local primary: { [string]: number } = {}
	for i, n in nodes do
		if n.linked and n.branch then
			local k = n.repo .. "\0" .. n.branch
			by_branch[k] = if by_branch[k] == nil then i else false
		elseif not n.linked and primary[n.repo] == nil then
			primary[n.repo] = i
		end
	end

	local parents: { number? } = {}
	for i, n in nodes do
		local hit = if n.parent_branch then by_branch[n.repo .. "\0" .. n.parent_branch] else nil
		parents[i] = if type(hit) == "number" and hit ~= i then hit else nil
	end

	local visited: { boolean } = {}
	for start = 1, #nodes do
		local path: { number } = {}
		local cursor: number? = start
		while cursor do
			if visited[cursor] then
				local first = table.find(path, cursor)
				if first then
					local cut = path[first]
					for j = first, #path do
						cut = math.min(cut, path[j])
					end
					parents[cut] = nil
				end
				break
			end
			visited[cursor] = true
			table.insert(path, cursor)
			cursor = parents[cursor]
		end
	end

	for i, n in nodes do
		if parents[i] == nil and n.linked then
			local p = primary[n.repo]
			parents[i] = if p ~= i then p else nil
		end
	end
	return parents
end

--- Rows in display order: each root, then its children depth-first. Children of a folded node
--- hide, except a current one, which shows under it; a folded node carries its subtree's status.
function tree.arrange(nodes: { Node }, folded: { [string]: boolean }): { Row }
	local count = #nodes
	local parents = tree.parents(nodes)
	local children: { { number } } = {}
	for i = 1, count do
		children[i] = {}
	end
	for i = 1, count do
		local p = parents[i]
		if p then
			table.insert(children[p], i)
		end
	end

	local rows: { Row } = {}
	local seen: { boolean } = {}

	-- Returns the subtree's strongest status and its current node, if any.
	local function visit(i: number, depth: number, hidden: boolean): (Status?, number?)
		if seen[i] then
			return nil, nil
		end
		seen[i] = true
		local kids = children[i]
		local is_folded = #kids > 0 and folded[nodes[i].key] == true
		local row: Row = {
			node = i,
			depth = depth,
			has_children = #kids > 0,
			folded = is_folded,
			status = nodes[i].status,
			revealed = false,
		}
		if not hidden then
			table.insert(rows, row)
		end
		local status: Status? = nil
		local current: number? = nil
		for _, k in kids do
			local s, c = visit(k, depth + 1, hidden or is_folded)
			status = stronger(status, s)
			current = current or c
		end
		if is_folded then
			row.status = stronger(status, nodes[i].status)
			if not hidden and current then
				table.insert(rows, {
					node = current,
					depth = depth + 1,
					has_children = #children[current] > 0,
					folded = false,
					status = nodes[current].status,
					revealed = true,
				})
			end
		end
		return stronger(status, nodes[i].status), if nodes[i].current then i else current
	end

	for start = 1, count do
		if not seen[start] then
			-- Climb to the root; a cycle stops after `count` hops on one of its members.
			local root = start
			for _ = 1, count do
				local p = parents[root]
				if p == nil then
					break
				end
				root = p
			end
			visit(root, 0, false)
		end
	end
	return rows
end

return tree
