--!strict
-- `luau tree_test.luau`: the herdrd parent rules and fold behavior of tree.luau.

local tree = require("./tree")

local function node(key: string, repo: string, linked: boolean, branch: string?, parent: string?, extra: { [string]: any }?): tree.Node
	local n: tree.Node = {
		key = key,
		repo = repo,
		linked = linked,
		branch = branch,
		parent_branch = parent,
		status = nil,
		current = false,
	}
	for k, v in extra or {} do
		(n :: any)[k] = v
	end
	return n
end

local function shape(rows: { tree.Row }): string
	local out = {}
	for _, r in rows do
		table.insert(out, string.rep(".", r.depth) .. r.node .. (if r.revealed then "*" else ""))
	end
	return table.concat(out, " ")
end

local function check(name: string, got: string, want: string)
	assert(got == want, name .. ": got [" .. got .. "], want [" .. want .. "]")
end

-- A linked checkout without herdr-parent hangs under its repo's first main checkout.
local flat = {
	node("/r", "/r/.git", false, "main"),
	node("/w/a", "/r/.git", true, "a"),
	node("/other", "/o/.git", false, "main"),
}
check("fallback", shape(tree.arrange(flat, {})), "1 .2 3")

-- herdr-parent nests stacks; siblings share a parent; an unopened parent falls back to main.
local stack = {
	node("/w/b", "/r/.git", true, "b", "a"),
	node("/r", "/r/.git", false, "main"),
	node("/w/a", "/r/.git", true, "a"),
	node("/w/c", "/r/.git", true, "c", "a"),
	node("/w/d", "/r/.git", true, "d", "gone"),
}
check("stack", shape(tree.arrange(stack, {})), "2 .3 ..1 ..4 .5")

-- A parent must be a linked checkout, and the only open one on that branch.
local ambiguous = {
	node("/r", "/r/.git", false, "main"),
	node("/w/a1", "/r/.git", true, "a"),
	node("/w/a2", "/r/.git", true, "a"),
	node("/w/b", "/r/.git", true, "b", "a"),
	node("/w/x", "/r/.git", true, "x", "main"),
}
check("ambiguous", shape(tree.arrange(ambiguous, {})), "1 .2 .3 .4 .5")

-- A cycle of herdr-parent links loses its lowest index's link.
local cycle = {
	node("/r", "/r/.git", false, "main"),
	node("/w/a", "/r/.git", true, "a", "b"),
	node("/w/b", "/r/.git", true, "b", "a"),
}
check("cycle", shape(tree.arrange(cycle, {})), "1 .2 ..3")

-- Folding hides children, keeps a current descendant visible and rolls status up.
local fold = {
	node("/r", "/r/.git", false, "main", nil, { status = "idle" }),
	node("/w/a", "/r/.git", true, "a", nil, { status = "working" }),
	node("/w/b", "/r/.git", true, "b", "a", { current = true }),
	node("/w/c", "/r/.git", true, "c", nil, { status = "waiting_input" }),
}
local rows = tree.arrange(fold, { ["/r"] = true })
check("fold", shape(rows), "1 .3*")
assert(rows[1].folded and rows[1].status == "waiting_input", "folded root carries its subtree's status")
rows = tree.arrange(fold, { ["/w/a"] = true })
check("fold inner", shape(rows), "1 .2 ..3* .4")
assert(rows[2].status == "working" and rows[1].status == "idle", "only the folded node rolls up")

-- The repo probe: bare and prunable entries drop; the first entry is the main checkout.
local list, parents = tree.parse_worktrees(table.concat({
	"worktree /r",
	"HEAD 1",
	"branch refs/heads/main",
	"",
	"worktree /w/feat.x",
	"HEAD 2",
	"branch refs/heads/feat/x.y",
	"",
	"worktree /w/d",
	"HEAD 3",
	"detached",
	"",
	"worktree /w/gone",
	"HEAD 4",
	"branch refs/heads/gone",
	"prunable gitdir file points to non-existent location",
	"",
	"--",
	"branch.feat/x.y.herdr-parent main",
}, "\n"))
assert(#list == 3, "three live worktrees")
assert(not list[1].linked and list[1].branch == "main", "main checkout first")
assert(list[2].linked and list[2].branch == "feat/x.y" and list[3].branch == nil, "linked and detached")
assert(parents["feat/x.y"] == "main", "herdr-parent with dots and slashes")

print("tree_test: ok")
