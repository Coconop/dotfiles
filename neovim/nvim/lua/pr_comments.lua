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

-- Comment the current line (fails if no comments file chosen)
vim.keymap.set('n', '<leader>rc', function()
  local cf = current()
  if not cf then return err('no comments file, choose one with <leader>rf') end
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

