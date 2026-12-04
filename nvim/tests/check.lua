-- Headless checks for this config, run by tests/run (which sets up a scratch directory and
-- state dir, and opens first.lua as the startup file). Each check prints PASS, FAIL or SKIP;
-- SKIP means a tool the check needs isn't installed on this machine.
--
-- Add a check when fixing a regression, so it stays fixed.

local results = { pass = 0, fail = 0, skip = 0 }
local filter = vim.env.CHECK_FILTER or ''
-- Checks write and open files by relative path, so they all start from tests/run's scratch directory
local root = vim.fn.getcwd()

local function out(line) io.stdout:write(line .. '\n') end

---@param name string
---@param fn fun(skip: fun(reason: string))
local function check(name, fn)
  if filter ~= '' and not name:find(filter, 1, true) then
    return
  end
  local skipped
  local ok, err = pcall(fn, function(reason)
    skipped = reason
    error('__skip__', 0)
  end)
  if skipped then
    results.skip = results.skip + 1
    out(('SKIP %s (%s)'):format(name, skipped))
  elseif ok then
    results.pass = results.pass + 1
    out('PASS ' .. name)
  else
    results.fail = results.fail + 1
    out(('FAIL %s: %s'):format(name, tostring(err)))
  end
  -- Each check starts from a clean slate. :cd also clears a window-local directory: one left by
  -- :lcd puts the next checks' files in that check's folder, under another project root
  pcall(vim.cmd, 'silent! %bwipeout!')
  vim.cmd.cd(root)
end

local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile(type(lines) == 'string' and vim.split(lines, '\n') or lines, path)
end

local function edit(path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_buf()
end

local function wait_client(buf, name, timeout)
  return vim.wait(timeout, function() return #vim.lsp.get_clients({ bufnr = buf, name = name }) > 0 end, 100)
end

local function feed(keys) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx', false) end

local function has_injection(buf, lang)
  local parser = vim.treesitter.get_parser(buf)
  parser:parse(true)
  for _, child in pairs(parser:children()) do
    if child:lang() == lang and #child:trees() > 0 then
      return true
    end
  end
  return false
end

local function executable(cmd) return vim.fn.executable(cmd) == 1 end

local function run_checks()
  -- Read before any check runs: each one wipes all buffers when it finishes
  local first_buf = vim.fn.bufnr('first.lua')
  local first_ft = vim.bo[first_buf].filetype
  local first_highlighted = vim.treesitter.highlighter.active[first_buf] ~= nil
  local startup_messages = vim.api.nvim_exec2('messages', { output = true }).output

  check('startup: no errors in :messages', function()
    local errors = vim.tbl_filter(
      function(line) return line:match('E%d+:') or line:match('[Ee]rror') end,
      vim.split(startup_messages, '\n')
    )
    assert(#errors == 0, table.concat(errors, ' | '))
  end)

  -- Regression: sessions sourced inside VimEnter left the first buffer without its FileType
  check('treesitter: first file gets its filetype and highlighting', function()
    assert(first_ft == 'lua', 'filetype is ' .. first_ft)
    assert(first_highlighted, 'no treesitter highlighter')
  end)

  check('lsp: lua_ls attaches', function(skip)
    if not executable('lua-language-server') then
      skip('lua-language-server not installed')
    end
    local buf = edit('first.lua')
    assert(wait_client(buf, 'lua_ls', 15000), 'lua_ls did not attach')
  end)

  check('lsp: tsgo attaches to a loose .ts file', function(skip)
    if not executable('tsgo') then
      skip('tsgo not on PATH')
    end
    write('ts/app.ts', 'export const answer: number = 42')
    local buf = edit('ts/app.ts')
    assert(wait_client(buf, 'tsgo', 20000), 'tsgo did not attach')
  end)

  -- Ruby LSP only indexes *.rb by default; scripts are matched by their shebang
  check('lsp: ruby_lsp attaches to an extensionless ruby script', function(skip)
    if not executable('ruby-lsp') then
      skip('ruby-lsp not installed')
    end
    write('bin/tool', { '#!/usr/bin/env ruby', 'puts "hi"' })
    local buf = edit('bin/tool')
    assert(vim.bo[buf].filetype == 'ruby', 'filetype is ' .. vim.bo[buf].filetype)
    -- The first start builds a small bundle, which takes a few seconds
    assert(wait_client(buf, 'ruby_lsp', 30000), 'ruby_lsp did not attach')
  end)

  check('treesitter: SQL inside Prisma raw queries (ts, tsx, js)', function(skip)
    if not pcall(vim.treesitter.language.add, 'sql') then
      skip('sql parser not installed')
    end
    local ts = {
      'const rows = await prisma.$queryRaw<{ id: number }[]>`SELECT id FROM users`;',
      'await prisma.$executeRawUnsafe("DELETE FROM users");',
    }
    for _, file in ipairs({ 'sql/a.ts', 'sql/a.tsx' }) do
      write(file, ts)
      assert(has_injection(edit(file), 'sql'), 'no sql injection in ' .. file)
    end
    write('sql/a.js', 'const rows = await prisma.$queryRaw`SELECT id FROM users`;')
    assert(has_injection(edit('sql/a.js'), 'sql'), 'no sql injection in a.js')
  end)

  check('textobjects: iv/ik (various-textobjs) and ax (treesitter)', function()
    write('obj/a.ts', { 'const config = {', '  timeout: 5000,', '};' })
    edit('obj/a.ts')
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    feed('civ9000<Esc>')
    assert(vim.fn.getline(2) == '  timeout: 9000,', 'civ: ' .. vim.fn.getline(2))
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    feed('cikdelay<Esc>')
    assert(vim.fn.getline(2) == '  delay: 9000,', 'cik: ' .. vim.fn.getline(2))

    write('obj/b.tsx', 'const B = () => <button className="x" disabled>go</button>;')
    edit('obj/b.tsx')
    vim.api.nvim_win_set_cursor(0, { 1, 28 })
    feed('dax')
    assert(not vim.fn.getline(1):find('className'), 'dax: ' .. vim.fn.getline(1))
  end)

  -- Regression: both adapters rooted at any package.json, so jest files could run under vitest
  check('neotest: jest and vitest only claim projects that use them', function()
    write('jest/package.json', '{ "devDependencies": { "jest": "^29.0.0" } }')
    write('vitest/package.json', '{ "devDependencies": { "vitest": "^3.0.0" } }')
    require('neotest')
    local adapters = {}
    for _, adapter in ipairs(require('neotest.config').adapters) do
      adapters[adapter.name] = adapter
    end
    local jest, vitest = assert(adapters['neotest-jest'], 'no jest adapter'), assert(adapters['neotest-vitest'])
    local jest_dir, vitest_dir = vim.fn.getcwd() .. '/jest', vim.fn.getcwd() .. '/vitest'
    assert(jest.root(jest_dir) == jest_dir, 'jest does not claim the jest project')
    assert(not jest.root(vitest_dir), 'jest claims the vitest project')
    assert(vitest.root(vitest_dir) == vitest_dir, 'vitest does not claim the vitest project')
    assert(not vitest.root(jest_dir), 'vitest claims the jest project')
  end)

  check('dap: JavaScript adapter points at an installed js-debug-adapter', function(skip)
    local adapter = require('dap').adapters['pwa-node']
    assert(adapter, 'no pwa-node adapter')
    if executable(adapter.executable.command) then
      return
    end
    assert(
      not require('mason-registry').is_installed('js-debug-adapter'),
      'js-debug-adapter is installed but the adapter runs ' .. adapter.executable.command
    )
    skip('js-debug-adapter not installed')
  end)

  check('autocmd: :w creates missing parent folders', function()
    vim.cmd.edit('new/nested/dir/file.txt')
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'x' })
    vim.cmd('silent write')
    assert(vim.uv.fs_stat('new/nested/dir/file.txt'), 'file was not written')
  end)

  check('autocmd: external edits reload without focus or cursor events', function()
    write('external.txt', 'old')
    local buf = edit('external.txt')
    -- The reload notification would print into this output
    local notify = vim.notify
    vim.notify = function() end
    write('external.txt', 'changed on disk')
    local reloaded = vim.wait(3000, function() return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == 'changed on disk' end, 100)
    vim.notify = notify
    assert(reloaded, 'buffer still has: ' .. vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
  end)

  check('git: <leader>hB reviews the branch against its merge-base, and toggles back', function(skip)
    if not executable('git') then
      skip('git not installed')
    end
    local function sh(cmd)
      local result = vim.system({ 'sh', '-c', cmd }, { cwd = 'review', text = true }):wait()
      assert(result.code == 0, cmd .. ': ' .. result.stderr)
    end
    write('review/a.txt', 'one')
    write('review/b.txt', 'one')
    sh('git init -q -b main && git add . && git -c user.name=t -c user.email=t@t commit -qm base')
    sh([[git checkout -qb feature && echo two >> a.txt && git -c user.name=t -c user.email=t@t commit -qam a]])
    sh('echo two >> b.txt')

    local buf = edit('review/a.txt')
    local gitsigns = require('gitsigns')
    -- The toggle's notifications would print into this output
    local notify = vim.notify
    vim.notify = function() end
    local function hunks() return #(gitsigns.get_hunks(buf) or {}) end
    -- Wait for gitsigns' first diff: a base change made while it runs is overwritten by it
    assert(vim.wait(5000, function() return gitsigns.get_hunks(buf) ~= nil end, 50), 'gitsigns did not attach')
    assert(hunks() == 0, 'a.txt has hunks against the last commit')

    feed(',hB')
    assert(vim.wait(5000, function() return hunks() > 0 end, 50), 'no hunk against the merge-base')
    local files = vim.tbl_map(function(item) return vim.fs.basename(vim.api.nvim_buf_get_name(item.bufnr)) end, vim.fn.getqflist())
    table.sort(files)
    assert(vim.deep_equal(files, { 'a.txt', 'b.txt' }), 'quickfix: ' .. table.concat(files, ', '))

    feed(',hB')
    -- gitsigns stores the new base only after re-diffing every buffer
    assert(
      vim.wait(5000, function() return hunks() == 0 and not require('gitsigns.config').config.base end, 50),
      'still comparing against the merge-base'
    )
    vim.notify = notify
    vim.cmd('cclose')
  end)

  check('git: <leader>dv opens a diffview of the changes and closes it again', function(skip)
    if not executable('git') then
      skip('git not installed')
    end
    write('dv/a.txt', 'one')
    local result = vim
      .system(
        { 'sh', '-c', 'git init -q && git add . && git -c user.name=t -c user.email=t@t commit -qm base && echo two >> a.txt' },
        { cwd = 'dv' }
      )
      :wait()
    assert(result.code == 0, 'repo setup failed')
    edit('dv/a.txt')
    vim.cmd.lcd('dv')
    local tabs = #vim.api.nvim_list_tabpages()
    feed(',dv')
    assert(vim.wait(5000, function() return require('diffview.lib').get_current_view() ~= nil end, 50), 'no diffview opened')
    assert(#vim.api.nvim_list_tabpages() == tabs + 1, 'diffview did not open in its own tab')
    feed(',dv')
    assert(vim.wait(5000, function() return require('diffview.lib').get_current_view() == nil end, 50), 'diffview did not close')
    assert(#vim.api.nvim_list_tabpages() == tabs, 'diffview tab left open')
  end)

  -- The word list only takes effect once compiled to .spl, which isn't committed
  check('spell: shared word list is compiled, markdown skips the capital check', function()
    write('notes.md', 'Files are symlinked from codex/config. base.toml')
    edit('notes.md')
    assert(vim.wo.spell, 'spell is off in markdown')
    assert(vim.uv.fs_stat(vim.o.spellfile .. '.spl'), 'word list not compiled: ' .. vim.o.spellfile)
    local flagged = {}
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    for _ = 1, 5 do
      local word, kind = unpack(vim.fn.spellbadword())
      if word == '' then
        break
      end
      table.insert(flagged, word .. ' (' .. kind .. ')')
      vim.cmd('normal! ' .. #word .. 'l')
    end
    assert(#flagged == 0, 'flagged: ' .. table.concat(flagged, ', '))
  end)

  -- CLAUDE.md: a mapping that is also the prefix of others waits 'timeoutlen' before firing
  -- Includes the buffer-local maps a language server adds. Operators are exempt: after < or gc,
  -- Vim waits for a motion anyway
  check('keymaps: no normal-mode mapping is the prefix of another', function()
    local operators = { ['<lt>'] = true, ['>'] = true, ['='] = true, ['gc'] = true }
    local buf = edit('first.lua')
    wait_client(buf, 'lua_ls', 15000)
    local lhss = {}
    for _, map in ipairs(vim.list_extend(vim.api.nvim_get_keymap('n'), vim.api.nvim_buf_get_keymap(buf, 'n'))) do
      if not operators[map.lhs] then
        lhss[map.lhs] = true
      end
    end
    local clashes = {}
    for lhs in pairs(lhss) do
      for other in pairs(lhss) do
        if other ~= lhs and vim.startswith(other, lhs) then
          table.insert(clashes, lhs .. ' < ' .. other)
          break
        end
      end
    end
    table.sort(clashes)
    assert(#clashes == 0, table.concat(clashes, ', '))
  end)

  -- If live-command's :g wrapper is named G, it takes fugitive's :G (E148) until fugitive loads,
  -- and from then on :g/re/d runs git
  check('commands: :g previews, :G stays fugitive', function()
    require('lazy').load({ plugins = { 'live-command.nvim' } })
    local ok, err = pcall(vim.cmd, 'G')
    assert(ok or not tostring(err):find('E148'), ':G ran :g: ' .. tostring(err))
    vim.cmd('silent! only | enew')
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', 'foo', 'b' })
    feed(':g/foo/d<CR>')
    local got = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert(vim.deep_equal(got, { 'a', 'b' }), ':g/foo/d left ' .. vim.inspect(got))
  end)

  -- Without lsp_format = 'last' on conform's "_" entry, its trims count as formatters and the
  -- 'fallback' language server never formats filetypes that have no formatter of their own
  check('format: language server formats filetypes conform has no formatter for', function(skip)
    if not executable('clangd') then
      skip('clangd not installed')
    end
    write('fmt/a.c', 'int main(){int x=1;return x;}  ')
    local buf = edit('fmt/a.c')
    assert(wait_client(buf, 'clangd', 10000), 'clangd did not attach')
    vim.cmd('silent write')
    local got = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert(#got > 1 and not got[#got]:find('%s$'), 'not formatted: ' .. vim.inspect(got))
  end)

  -- Regression: vim-graphql's indent read regex syntax, which treesitter turns off, so every new
  -- line drifted right; and an empty block parses as an ERROR (after/queries/graphql/indents.scm)
  check('indent: GraphQL blocks indent while typing', function()
    write('gql/schema.graphql', '')
    edit('gql/schema.graphql')
    feed(
      'itype Friend {<CR>id: ID!<CR>name: String<Esc>Go<CR>enum Status {<CR>SENT<Esc>'
        .. 'Go<CR>input NewFriend {<CR>id: ID!<Esc>Go<CR>query Q {<CR>friends {<CR>id<Esc>'
    )
    local want = {
      'type Friend {',
      '  id: ID!',
      '  name: String',
      '}',
      '',
      'enum Status {',
      '  SENT',
      '}',
      '',
      'input NewFriend {',
      '  id: ID!',
      '}',
      '',
      'query Q {',
      '  friends {',
      '    id',
      '  }',
      '}',
    }
    local got = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    assert(vim.deep_equal(got, want), 'got:\n' .. table.concat(got, '\n'))
  end)

  -- blink's lsp transform_items hides emmet outside markup; it used to hide it for a new root
  -- element (no JSX yet) and in every stylesheet
  check('completion: emmet where markup goes, not in JSX {code}', function(skip)
    if not executable('emmet-language-server') then
      skip('emmet-language-server not installed')
    end
    local cases = {
      { 'comp.jsx', 'return (\n    <div>\n      ul>li\n    </div>\n  )', 'ul>li', true },
      { 'comp.tsx', 'return (\n    <div>\n      ul>li\n    </div>\n  )', 'ul>li', true },
      { 'comp.jsx', 'return (\n    div.box\n  )', 'div.box', true },
      { 'comp.tsx', 'return (\n    div.box\n  )', 'div.box', true },
      { 'comp.tsx', 'return <div>{span}</div>', 'span', false },
      { 's.css', nil, 'm10', true },
    }
    local wrong = {}
    for i, case in ipairs(cases) do
      local file, body, abbr, want = unpack(case)
      local path = ('emmet/%d/%s'):format(i, file)
      write(path, body and ('export function A() {\n  ' .. body .. '\n}') or '.box {\n  m10\n}')
      local buf = edit(path)
      wait_client(buf, 'emmet_language_server', 10000)
      for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        local col = line:find(abbr, 1, true)
        if col then
          vim.api.nvim_win_set_cursor(0, { row, col - 1 + #abbr })
        end
      end
      vim.cmd('startinsert!')
      require('blink.cmp').show()
      vim.wait(5000, function() return #require('blink.cmp.completion.list').items > 0 end, 50)
      vim.wait(500)
      local offered = vim
        .iter(require('blink.cmp.completion.list').items)
        :any(function(item) return item.client_name == 'emmet_language_server' end)
      vim.cmd('stopinsert')
      require('blink.cmp').hide()
      vim.wait(200) -- let the menu window close before its buffer is wiped
      if offered ~= want then
        table.insert(wrong, ('%s %q: emmet %s'):format(file, abbr, offered and 'shown' or 'missing'))
      end
      pcall(vim.cmd, 'silent! %bwipeout!')
    end
    assert(#wrong == 0, table.concat(wrong, '; '))
  end)

  -- blink matches fallbacks against provider ids and silently drops any other name
  check('completion: every blink fallback names a provider', function()
    local providers = require('blink.cmp.config').sources.providers
    local unknown = {}
    for id, provider in pairs(providers) do
      for _, fallback in ipairs(type(provider.fallbacks) == 'table' and provider.fallbacks or {}) do
        if not providers[fallback] then
          table.insert(unknown, id .. ' -> ' .. fallback)
        end
      end
    end
    assert(#unknown == 0, 'unknown: ' .. table.concat(unknown, ', '))
  end)

  check('lsp: lua_ls ignores unused _-prefixed locals', function(skip)
    if not executable('lua-language-server') then
      skip('lua-language-server not installed')
    end
    write('luals/u.lua', { 'local _x = 1', 'local y = 1' })
    local buf = edit('luals/u.lua')
    assert(wait_client(buf, 'lua_ls', 15000), 'lua_ls did not attach')
    local unused = function()
      return vim.tbl_map(
        function(d) return d.lnum + 1 end,
        vim.tbl_filter(function(d) return d.code == 'unused-local' end, vim.diagnostic.get(buf))
      )
    end
    assert(vim.wait(15000, function() return #unused() > 0 end, 100), 'no unused-local diagnostics at all')
    assert(vim.deep_equal(unused(), { 2 }), 'unused-local on lines ' .. table.concat(unused(), ', '))
  end)

  check('lazy-lock.json is valid JSON', function()
    local path = vim.fn.stdpath('config') .. '/lazy-lock.json'
    local ok, err = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), '\n'))
    assert(ok, err)
  end)

  out(('\n%d passed, %d failed, %d skipped'):format(results.pass, results.fail, results.skip))
  -- tsgo and ruby-lsp exit with code 1 even on a clean shutdown, and Neovim reports it after
  -- the summary; nothing is checked past this point, so silence it
  vim.notify = function() end
  vim.cmd(('cquit %d'):format(results.fail > 0 and 1 or 0))
end

-- After startup has settled: VimEnter, plus the scheduled session restore and VeryLazy plugins
vim.api.nvim_create_autocmd('VimEnter', {
  once = true,
  callback = function() vim.defer_fn(run_checks, 500) end,
})
