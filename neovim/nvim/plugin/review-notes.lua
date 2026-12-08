-- ~/.config/nvim/plugin/review-notes.lua
-- Review comments, one per line, in quickfix format:  path:line: comment
-- (a reply to an existing thread:  path:line: @<thread id> comment)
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

local load_threads -- defined in the threads section below

local function use(path)
  file = path
  save()
  load_threads()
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
    use(path)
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
  use(path)
end, { nargs = '?', complete = 'file', desc = 'Review: use this comments file' })

-- Append 'path:line: <prefix><input>' to the comments file (fails if none chosen)
local function add_line(prefix, label)
  local cf = current()
  if not cf then return err(('no comments file (%s), choose one with <leader>rf'):format(file or state)) end
  local top = repo()
  if not top then return err('not in a git repo') end
  local name = vim.api.nvim_buf_get_name(0)
  local rel = vim.fs.relpath(top, vim.uv.fs_realpath(name) or name)
  if not rel then return err('buffer not in worktree (base side of the diff?)') end
  if vim.bo.modified then return err('buffer modified: line numbers would not match the PR') end

  local loc = rel .. ':' .. vim.fn.line('.')
  local msg = vim.fn.input(loc .. (label or '') .. '> ') -- type \n for a line break
  if msg == '' then return end -- <Esc> / empty = cancel
  local f = assert(io.open(cf, 'a'))
  f:write(loc .. ': ' .. prefix .. msg .. '\n')
  f:close()
end

vim.keymap.set('n', '<leader>rc', function() add_line('') end, { desc = 'Review: comment current line' })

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

---------------------------------------------------------------------------
-- PR comment threads (review-fetch.sh -> <comments file>.threads, JSON Lines),
-- shown as diagnostics in their own namespace: <leader>dn/dp + float show a thread.
--   :ReviewFetch     re-fetch the threads (needs BB_URL / BB_TOKEN in nvim's env)
--   :ReviewComments  all threads in a new quickfix list (back to the files: :colder)
--   <leader>rr       reply to the thread under the cursor (goes to the comments file)
--   <leader>rh       show / hide the threads

local ns = vim.api.nvim_create_namespace('review')
local S = vim.diagnostic.severity
local threads, threads_top = {}, nil -- threads of the PR, and the worktree they apply to

-- Own display, whatever the global toggles: one-line virtual text, comment sign
local c = '\u{f075}' -- nerd font: comment
vim.diagnostic.config({
  virtual_lines = false,
  virtual_text = { prefix = '', format = function(d) return d.user_data.summary end },
  signs = { text = { [S.ERROR] = c, [S.WARN] = c, [S.INFO] = c, [S.HINT] = c } },
  underline = false,
}, ns)

local function severity(t)
  if t.resolved then return S.HINT end
  return t.severity == 'BLOCKER' and S.WARN or S.INFO
end

local function tags(t)
  local s = {}
  if t.severity == 'BLOCKER' then s[#s + 1] = 'blocker' end
  if t.resolved then s[#s + 1] = 'resolved' end
  if t.orphaned then s[#s + 1] = 'outdated' end
  if t.path and t.fileType ~= 'TO' then s[#s + 1] = 'base side' end
  return #s > 0 and '[' .. table.concat(s, ', ') .. '] ' or ''
end

local function summary(t) -- one line: virtual text, quickfix, select
  local n = #t.replies
  return ('%s#%d %s: %s%s'):format(tags(t), t.id, t.author, (t.text:gsub('\n.*', '')),
    n > 0 and (' (+%d)'):format(n) or '')
end

local function message(t) -- whole thread: float
  local function indent(s, pad) return (s:gsub('\n', '\n' .. pad)) end
  local out = { ('%s#%d %s: %s'):format(tags(t), t.id, t.author, indent(t.text, '  ')) }
  for _, r in ipairs(t.replies) do
    local pad = ('  '):rep(r.depth)
    out[#out + 1] = ('%s↳ %s: %s'):format(pad, r.author, indent(r.text, pad .. '  '))
  end
  return table.concat(out, '\n')
end

local function attach(buf)
  if not threads_top or vim.bo[buf].buftype ~= '' then return end
  local name = vim.api.nvim_buf_get_name(buf)
  local rel = name ~= '' and vim.fs.relpath(threads_top, vim.uv.fs_realpath(name) or name)
  if not rel then return end
  local diags = {}
  for _, t in ipairs(threads) do -- comments on removed lines / outdated: :ReviewComments only
    if t.path == rel and t.line and t.fileType == 'TO' and not t.orphaned then
      diags[#diags + 1] = { lnum = t.line - 1, col = 0, severity = severity(t), source = 'review',
        message = message(t), user_data = { id = t.id, summary = summary(t) } }
    end
  end
  vim.diagnostic.set(ns, buf, diags)
end

load_threads = function()
  threads, threads_top = {}, repo()
  vim.diagnostic.reset(ns)
  local cf = current()
  local f = cf and io.open(cf .. '.threads', 'r')
  if not f then return end
  for l in f:lines() do
    local ok, t = pcall(vim.json.decode, l, { luanil = { object = true, array = true } })
    if ok then threads[#threads + 1] = t end
  end
  f:close()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then attach(b) end
  end
  vim.notify(('review: %d thread(s)'):format(#threads))
end

vim.api.nvim_create_autocmd('BufReadPost', {
  group = vim.api.nvim_create_augroup('review-threads', {}),
  callback = function(a) attach(a.buf) end,
})

vim.api.nvim_create_user_command('ReviewFetch', function()
  local cf = current()
  if not cf then return err('no comments file, choose one with <leader>rf') end
  local ok, e = pcall(vim.system, { 'review-fetch.sh', cf }, { text = true }, vim.schedule_wrap(function(r)
    if r.code ~= 0 then return err('fetch failed: ' .. vim.trim(r.stderr)) end
    load_threads()
  end))
  if not ok then err(e) end
end, { desc = 'Review: re-fetch PR threads' })

vim.api.nvim_create_user_command('ReviewComments', function()
  if #threads == 0 then return vim.notify('review: no thread (:ReviewFetch ?)') end
  local items = {}
  for _, t in ipairs(threads) do
    items[#items + 1] = { filename = t.path and threads_top .. '/' .. t.path, lnum = t.line or 0,
      valid = t.path and 1 or 0, type = severity(t) == S.WARN and 'W' or 'I', text = summary(t) }
  end
  table.sort(items, function(a, b)
    if a.filename ~= b.filename then return (a.filename or '') < (b.filename or '') end
    return a.lnum < b.lnum
  end)
  vim.fn.setqflist({}, ' ', { title = 'Review comments', items = items })
  vim.cmd.copen()
end, { desc = 'Review: PR threads in a new quickfix list' })

vim.keymap.set('n', '<leader>rr', function()
  local ds = vim.diagnostic.get(0, { namespace = ns, lnum = vim.fn.line('.') - 1 })
  if #ds == 0 then return err('no thread on this line') end
  local function reply(d) add_line('@' .. d.user_data.id .. ' ', ' ↳ #' .. d.user_data.id) end
  if #ds == 1 then return reply(ds[1]) end
  vim.ui.select(ds, { prompt = 'Reply to:', format_item = function(d) return d.user_data.summary end },
    function(d) if d then reply(d) end end)
end, { desc = 'Review: reply to thread' })

vim.keymap.set('n', '<leader>rh', function()
  local on = not vim.diagnostic.is_enabled({ ns_id = ns })
  vim.diagnostic.enable(on, { ns_id = ns })
  vim.notify('review threads: ' .. (on and 'shown' or 'hidden'))
end, { desc = 'Review: show / hide threads' })
