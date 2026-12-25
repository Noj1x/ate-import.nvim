local M = {}

local defaults = {
  width = 38,
  ignore_dirs = { ".git", "node_modules", "dist", "build", ".next" },
}

M.options = vim.deepcopy(defaults)

local state = {
  win_imp = nil,
  buf_imp = nil,
  win_used = nil,
  buf_used = nil,
  augroup = nil,
  closing = false,
}

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", {}, defaults, opts or {})
end

local function setup_highlights()
  vim.api.nvim_set_hl(0, "AteImportWinbar", { fg = "#f7768e", bg = "#2a1b24", bold = true })
  vim.api.nvim_set_hl(0, "AteUsedByWinbar", { fg = "#9ece6a", bg = "#1c2621", bold = true })
end

-- Chuẩn hóa đường dẫn trên Windows để tránh lỗi tự nhận chính mình
local function norm_path(path)
  if not path or path == "" then return "" end
  return vim.fn.fnamemodify(path, ":p"):gsub("\\", "/"):lower()
end

-- Trích xuất danh sách import/include/require trong 1 file
local function extract_imports(filepath)
  local imports = {}
  local ok, lines = pcall(vim.fn.readfile, filepath)
  if not ok then return imports end

  for _, line in ipairs(lines) do
    local lua_req = line:match([[require%s*%(?%s*["']([^"']+)["']%s*%)?]])
    if lua_req then table.insert(imports, lua_req) end

    local js_imp = line:match([=[from%s+["']([^"']+)["']]=])
    if js_imp and js_imp ~= lua_req then table.insert(imports, js_imp) end

    local py_from = line:match([[^%s*from%s+([%w%.]+)%s+import]])
    if py_from then table.insert(imports, py_from) end

    local cpp_inc = line:match([=[^%s*#include%s+["<]([^">]+)[">]]=])
    if cpp_inc then table.insert(imports, cpp_inc) end
  end

  local seen, result = {}, {}
  for _, item in ipairs(imports) do
    if not seen[item] then
      seen[item] = true
      table.insert(result, item)
    end
  end
  return result
end

-- Quét nhanh các file trong thư mục gốc hiện tại
local function scan_project_files(root)
  local files = {}
  local function walk(dir)
    local handle = vim.uv.fs_scandir(dir)
    if not handle then return end
    while true do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then break end
      local skip = false
      for _, ig in ipairs(M.options.ignore_dirs) do
        if name == ig then skip = true break end
      end
      if not skip then
        local full = dir .. "/" .. name
        if ftype == "directory" then
          walk(full)
        elseif ftype == "file" then
          local ext = name:match("%.([^%.]+)$")
          if ext and vim.tbl_contains({ "lua", "js", "ts", "jsx", "tsx", "py", "c", "cpp", "h", "hpp" }, ext) then
            table.insert(files, full)
          end
        end
      end
    end
  end
  walk(root)
  return files
end

-- Tìm đường dẫn thật của một chuỗi import trong dự án
local function resolve_import(imp, cur_file, project_files)
  local cur_dir = vim.fn.fnamemodify(cur_file, ":h")
  local cur_norm = norm_path(cur_file)
  local normalized = imp:gsub("^%./", "")

  for _, candidate in ipairs({
    cur_dir .. "/" .. imp,
    cur_dir .. "/" .. normalized,
  }) do
    if vim.fn.filereadable(candidate) == 1 and norm_path(candidate) ~= cur_norm then
      return candidate
    end
  end

  local as_path = imp:gsub("%.", "/")
  local stem = imp:match("([^/\\]+)$") or imp
  for _, file in ipairs(project_files) do
    if norm_path(file) ~= cur_norm then
      local f_norm = file:gsub("\\", "/")
      if f_norm:find(as_path .. "%.lua$")
        or f_norm:find(as_path .. "/init%.lua$")
        or f_norm:find(as_path .. "%.[^%.]+$")
        or vim.fn.fnamemodify(file, ":t") == imp
        or vim.fn.fnamemodify(file, ":t:r") == stem then
        return file
      end
    end
  end
  return nil
end

local function is_open()
  return (state.win_imp and vim.api.nvim_win_is_valid(state.win_imp))
    or (state.win_used and vim.api.nvim_win_is_valid(state.win_used))
end

local function set_buf_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

local function setup_panel_win(win)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].wrap = false
  vim.wo[win].winfixwidth = true
  vim.wo[win].fillchars = "eob: "
  pcall(function()
    vim.wo[win].winfixbuf = true
  end)
end

local function restore_code_win(win)
  if not win or not vim.api.nvim_win_is_valid(win) then return end
  vim.wo[win].number = true
  vim.wo[win].relativenumber = true -- đổi thành false nếu bạn không dùng số dòng tương đối
  vim.wo[win].signcolumn = "yes"
  vim.wo[win].winfixwidth = false
  vim.wo[win].winbar = ""
  pcall(function()
    vim.wo[win].winfixbuf = false
  end)
end

local function ensure_panel_bufs()
  if state.win_imp and vim.api.nvim_win_is_valid(state.win_imp)
    and state.buf_imp and vim.api.nvim_buf_is_valid(state.buf_imp)
    and vim.api.nvim_win_get_buf(state.win_imp) ~= state.buf_imp then
    vim.api.nvim_win_set_buf(state.win_imp, state.buf_imp)
  end
  if state.win_used and vim.api.nvim_win_is_valid(state.win_used)
    and state.buf_used and vim.api.nvim_buf_is_valid(state.buf_used)
    and vim.api.nvim_win_get_buf(state.win_used) ~= state.buf_used then
    vim.api.nvim_win_set_buf(state.win_used, state.buf_used)
  end
end

local function bind_keys(buf, jump_map)
  local opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set("n", "q", function() M.close() end, opts)
  vim.keymap.set("n", "<CR>", function()
    local row = vim.api.nvim_win_get_cursor(0)[1]
    local target = jump_map[row]
    if not target then return end

    local code_win = nil
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if win ~= state.win_imp and win ~= state.win_used and vim.api.nvim_win_is_valid(win) then
        code_win = win
        break
      end
    end

    if code_win then
      vim.api.nvim_set_current_win(code_win)
      vim.cmd("edit " .. vim.fn.fnameescape(target))
      restore_code_win(code_win)
    end
  end, opts)
end

function M.refresh(target_buf)
  if not is_open() or state.closing then return end
  ensure_panel_bufs()

  target_buf = target_buf or vim.api.nvim_get_current_buf()
  if target_buf == state.buf_imp or target_buf == state.buf_used then return end

  local cur_file = vim.api.nvim_buf_get_name(target_buf)
  if cur_file == "" then return end

  local cur_name = vim.fn.fnamemodify(cur_file, ":t")
  local cur_stem = vim.fn.fnamemodify(cur_file, ":t:r")
  local cur_norm = norm_path(cur_file)
  local root = vim.fn.getcwd()

  local outgoing = extract_imports(cur_file)
  local project_files = scan_project_files(root)
  local incoming = {}

  for _, file in ipairs(project_files) do
    if norm_path(file) ~= cur_norm then
      for _, imp in ipairs(extract_imports(file)) do
        if imp:find(cur_stem, 1, true) or imp:find(cur_name, 1, true) then
          local rel = vim.fn.fnamemodify(file, ":~:.")
          table.insert(incoming, { label = rel, path = file })
          break
        end
      end
    end
  end

  setup_highlights()

  -- Khung trên: IMPORTS (Đỏ)
  local imp_lines, imp_jumps = {}, {}
  if #outgoing == 0 then
    table.insert(imp_lines, "  (không có)")
  else
    for _, imp in ipairs(outgoing) do
      local target = resolve_import(imp, cur_file, project_files)
      if target then
        table.insert(imp_lines, "  → " .. imp)
        imp_jumps[#imp_lines] = target
      else
        table.insert(imp_lines, "  • " .. imp)
      end
    end
  end
  if state.buf_imp and vim.api.nvim_buf_is_valid(state.buf_imp) then
    set_buf_lines(state.buf_imp, imp_lines)
    bind_keys(state.buf_imp, imp_jumps)
  end
  if state.win_imp and vim.api.nvim_win_is_valid(state.win_imp) then
    vim.wo[state.win_imp].winbar = "%#AteImportWinbar#  ↓ IMPORTS (" .. #outgoing .. ") " .. cur_name .. " %*"
  end

  -- Khung dưới: USED BY (Xanh lá)
  local used_lines, used_jumps = {}, {}
  if #incoming == 0 then
    table.insert(used_lines, "  (không tìm thấy)")
  else
    for _, item in ipairs(incoming) do
      table.insert(used_lines, "  → " .. item.label)
      used_jumps[#used_lines] = item.path
    end
  end
  if state.buf_used and vim.api.nvim_buf_is_valid(state.buf_used) then
    set_buf_lines(state.buf_used, used_lines)
    bind_keys(state.buf_used, used_jumps)
  end
  if state.win_used and vim.api.nvim_win_is_valid(state.win_used) then
    vim.wo[state.win_used].winbar = "%#AteUsedByWinbar#  ↑ USED BY (" .. #incoming .. ") %*"
  end
end

function M.open()
  if is_open() then
    M.refresh()
    return
  end

  state.closing = false
  local code_win = vim.api.nvim_get_current_win()
  local code_buf = vim.api.nvim_get_current_buf()

  -- Khung trên: IMPORTS
  vim.cmd("botright vsplit")
  vim.cmd("vertical resize " .. M.options.width)
  state.win_imp = vim.api.nvim_get_current_win()
  state.buf_imp = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(state.win_imp, state.buf_imp)
  vim.bo[state.buf_imp].bufhidden = "wipe"
  setup_panel_win(state.win_imp)

  -- Khung dưới: USED BY
  vim.cmd("belowright split")
  state.win_used = vim.api.nvim_get_current_win()
  state.buf_used = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(state.win_used, state.buf_used)
  vim.bo[state.buf_used].bufhidden = "wipe"
  setup_panel_win(state.win_used)

  vim.api.nvim_set_current_win(code_win)

  state.augroup = vim.api.nvim_create_augroup("AteRadarAutoRefresh", { clear = true })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = state.augroup,
    callback = function(ev)
      M.refresh(ev.buf)
    end,
  })

  -- Tự động đóng cả 2 khung nếu đóng 1 trong 2 khung sidebar
  vim.api.nvim_create_autocmd("WinClosed", {
    group = state.augroup,
    callback = function(ev)
      if state.closing then return end
      local closed = tonumber(ev.match)
      if closed == state.win_imp or closed == state.win_used then
        state.closing = true
        vim.schedule(function()
          M.close()
        end)
      end
    end,
  })

  -- Nếu đóng hết cửa sổ code chính, chỉ còn lại ate-radar thì nhường lại cửa sổ cho file khác hoặc thoát
  vim.api.nvim_create_autocmd("WinEnter", {
    group = state.augroup,
    callback = function()
      if state.closing then return end
      local wins = vim.api.nvim_list_wins()
      local only_radar = true
      for _, w in ipairs(wins) do
        if w ~= state.win_imp and w ~= state.win_used then
          only_radar = false
          break
        end
      end
      if only_radar then
        state.closing = true
        vim.schedule(function()
          for _, w in ipairs({ state.win_imp, state.win_used }) do
            if w and vim.api.nvim_win_is_valid(w) then
              pcall(function()
                vim.wo[w].winfixbuf = false
              end)
            end
          end

          local other_buf = nil
          for _, b in ipairs(vim.api.nvim_list_bufs()) do
            if vim.bo[b].buflisted and b ~= state.buf_imp and b ~= state.buf_used then
              other_buf = b
              break
            end
          end

          if other_buf then
            local keep_win = vim.api.nvim_get_current_win()
            vim.api.nvim_win_set_buf(keep_win, other_buf)
            restore_code_win(keep_win)
            for _, w in ipairs({ state.win_imp, state.win_used }) do
              if w and w ~= keep_win and vim.api.nvim_win_is_valid(w) then
                pcall(vim.api.nvim_win_close, w, true)
              end
            end
            if state.augroup then
              pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
              state.augroup = nil
            end
            state.win_imp, state.buf_imp = nil, nil
            state.win_used, state.buf_used = nil, nil
            state.closing = false
          else
            pcall(vim.cmd, "qa")
          end
        end)
      end
    end,
  })

  M.refresh(code_buf)
end

function M.close()
  state.closing = true

  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
  for _, win in ipairs({ state.win_imp, state.win_used }) do
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(function()
        vim.wo[win].winfixbuf = false
      end)
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  state.win_imp, state.buf_imp = nil, nil
  state.win_used, state.buf_used = nil, nil
  state.closing = false
end

function M.toggle()
  if is_open() then
    M.close()
  else
    M.open()
  end
end

vim.api.nvim_create_user_command("AteRadar", function()
  M.toggle()
end, {})

return M