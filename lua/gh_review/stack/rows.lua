-- Flatten a built stack graph into display rows, drawing each subtree once.
--
-- A row: { depth, node, edge (call kind from the parent), ref (already drawn
-- above), group (index, on group header rows), kind = "group"|"frame"|"section" }

local M = {}

-- `Module.fun(a, b \\ [])` when the parameters are known, else `Module.fun/2`.
-- opts (all optional):
--   module: the name to show for node.module (see short_modules)
--   params = false: the arity instead of the parameters, `Module.fun/2`. Each
--     parameter counts once, a default one too, and a destructured one is one.
function M.frame_label(node, opts)
  opts = opts or {}
  if node.kind ~= "def" then return node.name end
  local module = opts.module or node.module or "?"
  if node.params and #node.params == node.max_arity then
    if opts.params == false then
      return string.format("%s.%s/%d", module, node.name, #node.params)
    end
    return string.format("%s.%s(%s)", module, node.name, table.concat(node.params, ", "))
  end
  local arity = node.min_arity == node.max_arity and tostring(node.max_arity)
    or string.format("%d..%d", node.min_arity, node.max_arity)
  return string.format("%s.%s/%s", module, node.name, arity)
end

-- The shortest dotted suffix of each module that no other module in `modules`
-- ends with: Data.Action.Assistant.Thread and Schema.Thread become
-- Assistant.Thread and Schema.Thread, a lone Data.Action.Assistant.Quota
-- becomes Quota. A name without dots stays as it is.
-- Returns full name -> short name.
function M.short_modules(modules)
  local split, names = {}, {}
  for _, m in ipairs(modules) do
    if not split[m] then
      split[m] = vim.split(m, ".", { plain = true })
      names[#names + 1] = m
    end
  end
  local function suffix(parts, k)
    return table.concat(parts, ".", math.max(1, #parts - k + 1))
  end
  local short = {}
  for _, m in ipairs(names) do
    local parts = split[m]
    local k = 1
    while k < #parts do
      local s, taken = suffix(parts, k), false
      for _, other in ipairs(names) do
        if other ~= m and suffix(split[other], k) == s then taken = true break end
      end
      if not taken then break end
      k = k + 1
    end
    short[m] = suffix(parts, k)
  end
  return short
end

-- Every module named on a row (frames, entries and their grouped roots).
function M.modules(rows)
  local out = {}
  for _, row in ipairs(rows) do
    if row.node and row.node.module then out[#out + 1] = row.node.module end
    for _, root in ipairs(row.roots or {}) do
      if root.module then out[#out + 1] = root.module end
    end
  end
  return out
end

-- "via Tool": the behaviour a dispatched call reached this function through.
function M.via(node)
  local names = {}
  for _, b in ipairs(node.behaviours or {}) do names[#names + 1] = b:match("[^.]+$") end
  return #names > 0 and ("via " .. table.concat(names, "/")) or "via a module value"
end

-- A module body that references functions with captures (Absinthe's
-- `resolve &Resolver.f/2`, router plugs) wires them up for runtime; one that
-- calls them runs them at compile time.
function M.wires(result, key)
  for _, callee in ipairs(result.callees[key] or {}) do
    if callee.kind == "capture" then return true end
  end
  return false
end

function M.build(result)
  local rows = {}
  local drawn = {}

  local function walk(key, depth, edge)
    local node = result.nodes[key]
    if drawn[key] then
      rows[#rows + 1] = { kind = "frame", depth = depth, node = node, edge = edge, ref = true }
      return
    end
    drawn[key] = true
    rows[#rows + 1] = { kind = "frame", depth = depth, node = node, edge = edge }
    for _, callee in ipairs(result.callees[key] or {}) do
      walk(callee.key, depth + 1, callee.kind)
    end
  end

  local function group_row(gi, group, depth)
    rows[#rows + 1] = { kind = "group", group = gi, roots = group.roots, node = group.roots[1],
      truncated = group.truncated, depth = depth or 0 }
  end

  local function draw_group(gi, group)
    local first = group.roots[1]
    group_row(gi, group)
    drawn[first.key] = true
    if #group.roots > 1 then
      -- Grouped roots converge on one frame: draw from there, once.
      walk(group.converge, 1, group.converge_edge)
    else
      for _, callee in ipairs(result.callees[first.key] or {}) do
        walk(callee.key, 1, callee.kind)
      end
    end
  end

  -- Sort the groups into the change itself and the sections after it.
  local main, isolated, bodies, outside_groups, tests = {}, {}, {}, {}, {}
  for gi, group in ipairs(result.groups) do
    local first = group.roots[1]
    if group.tests then
      tests[#tests + 1] = gi
    elseif first.kind == "body" and not M.wires(result, first.key) then
      bodies[#bodies + 1] = gi
    elseif group.primary and #group.roots == 1 and first.status ~= "context"
      and #(result.callees[first.key] or {}) == 0 then
      isolated[#isolated + 1] = gi
    elseif group.primary then
      main[#main + 1] = gi
    else
      outside_groups[#outside_groups + 1] = gi
    end
  end

  for _, gi in ipairs(main) do draw_group(gi, result.groups[gi]) end

  if #isolated > 0 then
    -- Public functions nothing calls statically: called at runtime by name,
    -- from tests only, or not yet.
    rows[#rows + 1] = { kind = "section", title = "Changed, no callers found" }
    for _, gi in ipairs(isolated) do
      local node = result.groups[gi].roots[1]
      drawn[node.key] = true
      rows[#rows + 1] = { kind = "frame", depth = 0, node = node }
    end
  end

  if #outside_groups > 0 then
    -- Existing code reaching the change, summed up where it crosses in: one
    -- row per crossing frame, with the entry points reaching it under it.
    rows[#rows + 1] = { kind = "section", title = "Other entry points into changed code" }
    local by_crossing, order, leftover = {}, {}, {}
    for _, gi in ipairs(outside_groups) do
      local crossed = false
      for key, node in pairs(result.nodes) do
        if node.shared_from and node.shared_from[gi] then
          if not by_crossing[key] then
            by_crossing[key] = {}
            order[#order + 1] = key
          end
          table.insert(by_crossing[key], gi)
          crossed = true
        end
      end
      if not crossed then leftover[#leftover + 1] = gi end
    end
    table.sort(order, function(a, b)
      if #by_crossing[a] ~= #by_crossing[b] then return #by_crossing[a] > #by_crossing[b] end
      return a < b
    end)
    local shown = {}
    for _, key in ipairs(order) do
      rows[#rows + 1] = { kind = "frame", depth = 0, node = result.nodes[key], ref = drawn[key] or nil }
      for _, gi in ipairs(by_crossing[key]) do
        local group = result.groups[gi]
        group_row(gi, group, 1)
        if not shown[gi] then
          -- Its own path down, which may hold changed code only it reaches;
          -- anything already drawn shows as a reference.
          shown[gi] = true
          local first = group.roots[1]
          drawn[first.key] = true
          if #group.roots > 1 then
            walk(group.converge, 2, group.converge_edge)
          else
            for _, callee in ipairs(result.callees[first.key] or {}) do walk(callee.key, 2, callee.kind) end
          end
        end
      end
    end
    for _, gi in ipairs(leftover) do draw_group(gi, result.groups[gi]) end
  end

  if #bodies > 0 then
    rows[#rows + 1] = { kind = "section", title = "Compile time (module bodies)" }
    for _, gi in ipairs(bodies) do draw_group(gi, result.groups[gi]) end
  end

  if #tests > 0 then
    rows[#rows + 1] = { kind = "section", title = "Reached only from tests" }
    for _, gi in ipairs(tests) do draw_group(gi, result.groups[gi]) end
  end

  if #(result.unreached or {}) > 0 then
    rows[#rows + 1] = { kind = "section", title = "Changed, not reached from an entry point" }
    for _, key in ipairs(result.unreached) do
      if not drawn[key] then walk(key, 0) end
    end
  end
  if #(result.outside or {}) > 0 then
    rows[#rows + 1] = { kind = "section", title = "Changes outside functions" }
    for _, hunk in ipairs(result.outside) do
      rows[#rows + 1] = { kind = "hunk", depth = 0, hunk = hunk }
    end
  end
  if #result.removed > 0 then
    rows[#rows + 1] = { kind = "section", title = "Removed" }
    for _, node in ipairs(result.removed) do
      rows[#rows + 1] = { kind = "frame", depth = 0, node = node }
    end
  end
  if #(result.tests or {}) > 0 then
    rows[#rows + 1] = { kind = "section", title = "Changed tests" }
    for _, f in ipairs(result.tests) do
      rows[#rows + 1] = { kind = "file", depth = 0, file = f }
    end
  end
  if #result.other > 0 then
    rows[#rows + 1] = { kind = "section", title = "Other changed files" }
    for _, f in ipairs(result.other) do
      rows[#rows + 1] = { kind = "file", depth = 0, file = f }
    end
  end
  return rows
end

-- Tree guides for the stack view: per row index, the text drawn between the
-- mark column and the label of a frame or entry row at depth >= 1. Each level
-- is three columns: "│  " under an ancestor that has more siblings below,
-- "   " under one that has none, then "├─ " (more siblings follow) or "└─ "
-- (the last child) on the row's own level, so a label starts at a column set
-- by its depth alone and its caller is the row the guide climbs to.
-- Section, file and hunk rows end every tree.
M.GUIDE_WIDTH = 3

local function is_tree_row(row)
  return row.kind == "frame" or row.kind == "group"
end

function M.guides(rows)
  -- Whether each row has a later sibling under the same parent.
  local has_next, seen = {}, {}
  for i = #rows, 1, -1 do
    local row = rows[i]
    if is_tree_row(row) then
      local d = row.depth or 0
      has_next[i] = seen[d] or false
      seen[d] = true
      for k in pairs(seen) do
        if k > d then seen[k] = nil end
      end
    else
      seen = {}
    end
  end
  local guides, open = {}, {}
  for i, row in ipairs(rows) do
    if is_tree_row(row) then
      local d = row.depth or 0
      local parts = {}
      for k = 1, d - 1 do parts[#parts + 1] = open[k] and "│  " or "   " end
      if d >= 1 then parts[#parts + 1] = has_next[i] and "├─ " or "└─ " end
      open[d] = has_next[i]
      guides[i] = table.concat(parts)
    else
      open = {}
    end
  end
  return guides
end

local MARK = { new = "+", changed = "!", deleted = "-", context = " " }

-- Plain text with a status marker in column 0 (+ new, ! changed, - deleted,
-- > async hop, @ header), for debugging and the colorizer script.
function M.to_text(result)
  local data_by_node = {}
  for _, e in ipairs(result.data_edges or {}) do
    -- No direction: a key in a multi-line pattern match reads like a write.
    data_by_node[e.from] = data_by_node[e.from] or {}
    data_by_node[e.from]["◆ " .. e.key] = true
    data_by_node[e.to] = data_by_node[e.to] or {}
    data_by_node[e.to]["◆ " .. e.key] = true
  end

  local lines = {}
  for _, row in ipairs(M.build(result)) do
    if row.kind == "section" then
      lines[#lines + 1] = "@ " .. row.title
    elseif row.kind == "group" then
      local node = row.node
      local label = M.frame_label(node)
      if #row.roots > 1 then
        label = string.format("entered from %d: %s, …", #row.roots, label)
      end
      lines[#lines + 1] = string.format("@ %s%s  %s:%d%s", string.rep("  ", row.depth or 0), label, node.path,
        node.line, row.truncated and "  ↑ climb stopped here" or "")
    elseif row.kind == "file" then
      lines[#lines + 1] = string.format("  %s (%s)", row.file.path, row.file.changeType)
    elseif row.kind == "hunk" then
      lines[#lines + 1] = string.format("! %s:%d  %s", row.hunk.path, row.hunk.line, row.hunk.text)
    else
      local node = row.node
      local async = row.edge == "dynamic" or row.edge == "dispatch"
      local mark = async and ">" or MARK[node.status] or " "
      local notes = {}
      if row.edge == "dynamic" then notes[#notes + 1] = "⇢" end
      if row.edge == "dispatch" then notes[#notes + 1] = "⇉ " .. M.via(node) end
      if node.shared then
        notes[#notes + 1] = string.format("⚠ also entered from %d other entr%s", node.shared,
          node.shared == 1 and "y" or "ies")
      end
      local data = vim.tbl_keys(data_by_node[node.key] or {})
      table.sort(data)
      if #data > 3 then
        data = { data[1], data[2], data[3], string.format("◆ +%d", #data - 3) }
      end
      vim.list_extend(notes, data)
      local text = string.format("%s%s%s%s  %s:%d", mark, string.rep("  ", row.depth),
        row.ref and "↪ " or "", M.frame_label(node), node.path, node.jump_line or node.line)
      if row.ref then text = text .. " (see above)" end
      if node.truncated then text = text .. "  ↑ more callers" end
      if #notes > 0 then text = text .. "  " .. table.concat(notes, " ") end
      lines[#lines + 1] = text
    end
  end
  lines[#lines + 1] = string.format("@ %d changed · %d frames visited · %d files parsed · %d ms%s",
    #result.changed, result.stats.visited, result.stats.files, result.stats.ms,
    result.stats.truncated and " · TRUNCATED" or "")
  return lines
end

return M
