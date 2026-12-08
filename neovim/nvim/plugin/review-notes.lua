-- ~/.config/nvim/plugin/review-notes.lua
-- Review comments, one per line, in quickfix format:  path:line: comment
-- Paths are relative to the buffer's git toplevel.
-- The comments file is chosen with <leader>rf and remembered across restarts
-- (stored in stdpath('state')/review-notes-file).

local state = vim.fn.stdpath('state') .. '/review-notes-file'
local file --- @type string? current comments file (absolute)

local function err(msg) vim.notify('review: ' .. msg, vim.log.levels.ERROR) end

local function load()
  local f = io.open(state, 'r')
  if not f then return end
  file = f:read('l')
  f:close()
end

local function save()
  vim.fn.mkdir(vim.fs.dirname(state), 'p')
  local f = assert(io.open(state, 'w'))
  f:write(file, '\n')
  f:close()
end

--- @return string? toplevel, string? gitdir
local function repo()
  local dir = vim.fn.expand('%:p:h')
  if dir == '' or vim.fn.isdirectory(dir) == 0 then dir = vim.fn.getcwd() end
  local r = vim.system({ 'git', 'rev-parse', '--absolute-git-dir', '--show-toplevel' },
    { cwd = dir, text = true }):wait()
  if r.code ~= 0 then return nil end
  local gitdir, top = unpack(vim.split(vim.trim(r.stdout), '\n'))
  return top, gitdir
end

--- @return string? existing comments file
local function current()
  if not file then load() end
  if file and vim.uv.fs_stat(file) then return file end
end

-- Choose (open or create) the comments file, and remember it
vim.keymap.set('n', '<leader>rf', function()
  local _, gitdir = repo()
  local default = file or (gitdir and gitdir .. '/REVIEW_COMMENTS') or ''
  vim.ui.input({ prompt = 'Comments file: ', default = default, completion = 'file' }, function(path)
    if not path or path == '' then return end -- cancel
    path = vim.fn.fnamemodify(vim.fs.normalize(path), ':p')
    if vim.fn.isdirectory(path) == 1 then return err('is a directory: ' .. path) end

    if not vim.uv.fs_stat(path) then
      local pr = vim.fn.input('New file, PR id: ')
      if not pr:match('^%d+$') then return err('invalid PR id') end
      vim.fn.mkdir(vim.fs.dirname(path), 'p')
      local f, e = io.open(path, 'w')
      if not f then return err(e) end
      f:write('# PR ' .. pr .. '\n')
      f:close()
      vim.notify('review: created ' .. path)
    else
      vim.notify('review: using ' .. path)
    end
    file = path
    save()
  end)
end, { desc = 'Review: choose comments file' })

-- Same, non-interactive (file must exist), for scripts:  nvim -c 'ReviewFile <path>'
-- Without argument: show the current file and where it is remembered.
vim.api.nvim_create_user_command('ReviewFile', function(o)
  if o.args == '' then
    return vim.notify(('review: file = %s (remembered in %s)'):format(current() or '(none)', state))
  end
  local path = vim.fn.fnamemodify(vim.fs.normalize(o.args), ':p')
  if not vim.uv.fs_stat(path) then return err('no such file: ' .. path) end
  file = path
  save()
end, { nargs = '?', complete = 'file', desc = 'Review: use this comments file' })

-- Comment the current line (fails if no comments file chosen)
vim.keymap.set('n', '<leader>rc', function()
  local cf = current()
  if not cf then return err(('no comments file (%s), choose one with <leader>rf'):format(file or state)) end
  local top = repo()
  if not top then return err('not in a git repo') end
  local name = vim.api.nvim_buf_get_name(0)
  local rel = vim.fs.relpath(top, vim.uv.fs_realpath(name) or name)
  if not rel then return err('buffer not in worktree (base side of the diff?)') end
  if vim.bo.modified then return err('buffer modified: line numbers would not match the PR') end

  local loc = rel .. ':' .. vim.fn.line('.')
  local msg = vim.fn.input(loc .. '> ') -- type \n for a line break
  if msg == '' then return end -- <Esc> / empty = cancel
  local f = assert(io.open(cf, 'a'))
  f:write(loc .. ': ' .. msg .. '\n')
  f:close()
end, { desc = 'Review: comment current line' })

-- Open the comments file to fix/delete entries (:cfile % to browse as quickfix)
vim.keymap.set('n', '<leader>ro', function()
  local cf = current()
  if not cf then return err('no comments file, choose one with <leader>rf') end
  vim.cmd.edit(vim.fn.fnameescape(cf))
end, { desc = 'Review: open comments file' })

---------------------------------------------------------------------------
-- Diff against a base revision, the base side in a read-only scratch buffer.
-- Works on any repo, not only for PR reviews.
--   :ReviewBase [rev]   show / set the base (any rev: sha, branch, HEAD~3, …)
--   :ReviewFiles [rev]  set the base and list changed files in the quickfix list
--   <leader>rd          toggle the diff of the current window against the base;
--                       while on, the diff follows the buffers you open there (:cnext, gf, …)

local base --- @type string?

local function git(args, cwd)
  local r = vim.system(vim.list_extend({ 'git' }, args), { cwd = cwd, text = true }):wait()
  if r.code ~= 0 then return nil, vim.trim(r.stderr) end
  return r.stdout
end

--- @return boolean ok
local function set_base(rev)
  local top = repo()
  if not top then err('not in a git repo'); return false end
  if not git({ 'rev-parse', '--verify', '--quiet', rev .. '^{commit}' }, top) then
    err('unknown revision: ' .. rev)
    return false
  end
  base = rev
  return true
end

--- Scratch buffer holding <base>:<path of src>; empty if the file is new
local function make_scratch(src, src_win)
  local top = vim.api.nvim_buf_call(src, repo)
  local name = vim.api.nvim_buf_get_name(src)
  local rel = top and vim.fs.relpath(top, vim.uv.fs_realpath(name) or name)
  local lines = {}
  local out = rel and git({ 'show', base .. ':' .. rel }, top)
  if out then
    lines = vim.split(out, '\n', { plain = true })
    if lines[#lines] == '' then table.remove(lines) end
  end
  local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  vim.bo[b].bufhidden = 'wipe'
  vim.bo[b].filetype = vim.bo[src].filetype
  vim.b[b].review_src_win = src_win
  return b, ('review://%s/%s'):format(base, rel or '?')
end

local function show_scratch(sw, src, win)
  local b, name = make_scratch(src, win)
  vim.api.nvim_win_set_buf(sw, b)
  pcall(vim.api.nvim_buf_set_name, b, name) -- after the old scratch got wiped
  vim.api.nvim_win_call(sw, vim.cmd.diffthis)
  vim.api.nvim_win_call(win, vim.cmd.diffthis)
end

local function diff_on(win)
  local b, name = make_scratch(vim.api.nvim_win_get_buf(win), win)
  local sw = vim.api.nvim_open_win(b, false, { split = 'left', win = win })
  pcall(vim.api.nvim_buf_set_name, b, name)
  vim.w[win].review_scratch = sw
  vim.api.nvim_win_call(sw, vim.cmd.diffthis)
  vim.api.nvim_win_call(win, vim.cmd.diffthis)
end

local function diff_off(win)
  local sw = vim.w[win].review_scratch
  vim.w[win].review_scratch = nil
  if sw and vim.api.nvim_win_is_valid(sw) then vim.api.nvim_win_close(sw, true) end
  if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_call(win, vim.cmd.diffoff) end
end

-- Follow: new buffer in a diffed window -> refresh its scratch
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = vim.api.nvim_create_augroup('review-diff', {}),
  callback = function(a)
    local win = vim.api.nvim_get_current_win()
    local sw = vim.w[win].review_scratch
    if not sw or vim.api.nvim_win_get_buf(win) ~= a.buf then return end
    if not vim.api.nvim_win_is_valid(sw) then return diff_off(win) end
    show_scratch(sw, a.buf, win)
  end,
})

vim.keymap.set('n', '<leader>rd', function()
  local win = vim.api.nvim_get_current_win()
  local src = vim.b.review_src_win -- toggled from the scratch side
  if src then return diff_off(src) end
  if vim.w[win].review_scratch then return diff_off(win) end
  if base then return diff_on(win) end
  vim.ui.input({ prompt = 'Diff base: ', default = 'HEAD' }, function(rev)
    if rev and rev ~= '' and set_base(rev) then diff_on(win) end
  end)
end, { desc = 'Review: toggle diff against base' })

vim.api.nvim_create_user_command('ReviewBase', function(o)
  if o.args == '' then return vim.notify('review: base = ' .. (base or '(none)')) end
  if set_base(o.args) then vim.notify('review: base = ' .. base) end
end, { nargs = '?', desc = 'Review: show / set diff base' })

vim.api.nvim_create_user_command('ReviewFiles', function(o)
  local rev = o.args ~= '' and o.args or base
  if not rev then return err('usage: :ReviewFiles <rev>') end
  if not set_base(rev) then return end
  local top = repo()
  local out, e = git({ 'diff', '--name-status', '-M', rev }, top)
  if not out then return err(e) end
  local items = {}
  for l in out:gmatch('[^\n]+') do
    local f = vim.split(l, '\t') -- M path | R100 old new
    items[#items + 1] = { filename = top .. '/' .. f[#f], lnum = 1,
      text = f[1]:sub(1, 1) .. (f[3] and ' (from ' .. f[2] .. ')' or '') }
  end
  if #items == 0 then return vim.notify('review: no change against ' .. rev) end
  vim.fn.setqflist({}, ' ', { title = 'Review vs ' .. rev, items = items })
  vim.cmd.copen()
end, { nargs = '?', desc = 'Review: changed files vs base in quickfix' })
