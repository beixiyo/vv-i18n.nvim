-- 真实场景在独立子进程中执行；收集阶段仅注册具名用例
local H = dofile(vim.env.VV_TEST_REPO .. '/tests/helpers.lua')
local T, child = H.new_set({ icons = true, fixtures = true, setup = 'bootstrap.lua' })

T["项目根探测、配置归一化与重配置生命周期"] = function()
  child.lua_func(function()
    -- vv-i18n init：单源 + 多源(mono-repo) + display.compute + preferred_langs

    local H = dofile(vim.env.VV_TEST_REPO .. '/tests/helper.lua')
    local i18n = require('vv-i18n')
    local display = require('vv-i18n.display')

    local check = H.checker()

    --------------------------------------------------------------------------------
    -- 连续 setup 的 scheduled 生命周期
    --------------------------------------------------------------------------------
    local enabled_config = vim.tbl_deep_extend('force', H.ns_config(), {
      display = { enable = true },
    })
    i18n.setup(enabled_config)
    i18n.setup(H.ns_config())
    vim.wait(50)

    check('旧 setup 的 scheduled enable 不穿透 display.enable=false', not display.is_enabled())

    --------------------------------------------------------------------------------
    -- setup A→B 必须重建 production index
    --------------------------------------------------------------------------------
    i18n.setup(H.ns_config())
    i18n.reload()
    check('A 配置索引已建立', i18n.lookup('app.hero.title') ~= nil)

    i18n.setup(H.file_ns_config())
    check('B setup 后 lookup 立即使用 B 索引', i18n.lookup('common.ok') ~= nil)
    check('B setup 后旧 A 索引已失效', i18n.lookup('app.hero.title') == nil)

    --------------------------------------------------------------------------------
    -- project config 生效时，fallback display 重配不得重建索引
    --------------------------------------------------------------------------------
    local project_root = vim.fn.tempname()
    vim.fn.mkdir(vim.fs.joinpath(project_root, 'locales'), 'p')
    vim.fn.mkdir(vim.fs.joinpath(project_root, 'src'), 'p')
    vim.fn.writefile({
      "export default { greeting: { hello: 'Hello' } }",
    }, vim.fs.joinpath(project_root, 'locales', 'en-US.ts'))
    vim.fn.writefile({
      "const value = t('greeting.hello')",
    }, vim.fs.joinpath(project_root, 'src', 'App.ts'))
    vim.fn.writefile({
      'return {',
      "  root = " .. string.format('%q', project_root) .. ',',
      '  sources = { {',
      "    discover = function(root)",
      "      _G.VV_I18N_PROJECT_DISCOVER = (_G.VV_I18N_PROJECT_DISCOVER or 0) + 1",
      "      return { root .. '/locales' }",
      "    end,",
      "    mount = 'flat', namespace = 'flat', lang = '{lang}.ts',",
      '  } },',
      '  display = { enable = false },',
      '}',
    }, vim.fs.joinpath(project_root, '.vv-i18n.lua'))
    local project_buf = vim.fn.bufadd(vim.fs.joinpath(project_root, 'src', 'App.ts'))
    vim.fn.bufload(project_buf)
    vim.api.nvim_set_current_buf(project_buf)

    local original_secure_read = vim.secure.read
    vim.secure.read = function(path)
      return table.concat(vim.fn.readfile(path), '\n')
    end
    _G.VV_I18N_PROJECT_DISCOVER = 0
    i18n.setup(H.ns_config())
    _G.VV_I18N_PROJECT_DISCOVER = 0
    i18n.reload()
    check('trusted project fixture 使用项目配置建立索引',
      i18n.lookup('greeting.hello') ~= nil and _G.VV_I18N_PROJECT_DISCOVER == 1,
      vim.inspect({ count = _G.VV_I18N_PROJECT_DISCOVER, value = i18n.lookup('greeting.hello') }))

    local display_only = H.ns_config()
    display_only.display.max_width = 73
    i18n.setup(display_only)
    vim.wait(50)
    check('active project 下 display-only fallback setup 不重建索引',
      _G.VV_I18N_PROJECT_DISCOVER == 1, _G.VV_I18N_PROJECT_DISCOVER)

    local disable_project = H.ns_config()
    disable_project.project_config = false
    i18n.setup(disable_project)
    vim.wait(50)
    check('影响项目选择的 setup 会失效并重建 fallback 索引',
      i18n.lookup('app.hero.title') ~= nil and i18n.lookup('greeting.hello') == nil)
    vim.secure.read = original_secure_read
    _G.VV_I18N_PROJECT_DISCOVER = nil
    vim.fn.delete(project_root, 'rf')

    --------------------------------------------------------------------------------
    -- 单源（top-key 布局）
    --------------------------------------------------------------------------------
    i18n.setup(H.ns_config())
    check('命令 VVI18nKeys 注册', vim.fn.exists(':VVI18nKeys') == 2)
    check('命令 VVI18nMissing 注册', vim.fn.exists(':VVI18nMissing') == 2)
    check('命令 VVI18nUnused 注册', vim.fn.exists(':VVI18nUnused') == 2)
    check('命令 VVI18nEdit 注册', vim.fn.exists(':VVI18nEdit') == 2)

    i18n.reload()
    local References = require('vv-i18n.references.index')
    check('reload 不再触发全量引用扫描', not References.is_scanning())
    References.ensure(i18n)
    vim.wait(3000, function() return not References.is_scanning() end, 10)
    local unused_scan = References.snapshot()
    check('unused 删除门禁获得完整扫描快照', unused_scan.scan.status == 'complete'
      and unused_scan.scan.generation == unused_scan.generation)
    vim.cmd('VVI18nUnused')
    local unused_buf = vim.api.nvim_get_current_buf()
    check('VVI18nUnused 打开潜在无用 key 面板', vim.bo[unused_buf].filetype == 'vv-i18n-unused')
    local unused_text = table.concat(vim.api.nvim_buf_get_lines(unused_buf, 0, -1, false), '\n')
    local unused_toolbar_buf = vim.fn.bufnr('vv-tree-panel-toolbar://vv-i18n-unused')
    local unused_toolbar_text = unused_toolbar_buf > 0
        and table.concat(vim.api.nvim_buf_get_lines(unused_toolbar_buf, 0, -1, false), '\n') or ''
    check('unused 快捷键帮助固定在独立 toolbar 而非滚动内容',
      unused_toolbar_text:find('Filter /', 1, true) ~= nil
      and unused_text:find('x select', 1, true) == nil)
    check('unused 快捷键使用 vv-utils 图标并完整换行',
      unused_toolbar_text:find('Copy all ⇧C', 1, true) ~= nil
        and unused_toolbar_text:find('Delete all ⇧D', 1, true) ~= nil
        and #vim.api.nvim_buf_get_lines(unused_toolbar_buf, 0, -1, false) > 1)
    local unused_maps = {}
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(unused_buf, 'n')) do unused_maps[map.lhs] = true end
    check('unused 使用 / 过滤及 c/C/d/D 复制和删除', unused_maps['/'] and unused_maps.c
      and unused_maps.C and unused_maps.d and unused_maps.D and not unused_maps.a)
    local start_unused_filter = vim.fn.maparg('/', 'n', false, true).callback
    start_unused_filter()
    local unused_filter_buf = vim.api.nvim_get_current_buf()
    check('unused / 打开 vv-utils 底部过滤输入框', vim.bo[unused_filter_buf].filetype == 'vv-i18n-unused-filter')
    vim.api.nvim_buf_set_lines(unused_filter_buf, 1, 2, false, { '__NO_UNUSED_MATCH__' })
    vim.api.nvim_exec_autocmds('TextChangedI', { buffer = unused_filter_buf })
    vim.wait(100, function()
      return table.concat(vim.api.nvim_buf_get_lines(unused_buf, 0, -1, false), '\n')
        :find("No matches for '__NO_UNUSED_MATCH__'", 1, true) ~= nil
    end, 10)
    local filtered_unused_text = table.concat(vim.api.nvim_buf_get_lines(unused_buf, 0, -1, false), '\n')
    check('unused 输入时实时过滤面板', filtered_unused_text:find(
      "No matches for '__NO_UNUSED_MATCH__'", 1, true) ~= nil)
    vim.fn.maparg('<Esc>', 'i', false, true).callback()
    require('vv-i18n.unused.panel').close()
    check('lookup app.common.ok=确定', (i18n.lookup('app.common.ok') or {})['zh-CN']
      and i18n.lookup('app.common.ok')['zh-CN'].value == '确定')
    local files = i18n.files_for('app.hero.title')
    check('files_for 2 文件', files and #files == 2, files and #files)
    check('has_keys 真', i18n.has_keys())

    -- references 计数默认契约：refs 标签 + 图标独立高亮组（对齐 vv-symbols）
    local refs_cfg = i18n.get_config().references
    check('references 默认 label=refs', refs_cfg.label == 'refs' and refs_cfg.icon_hl == 'VVI18nReferenceIcon', refs_cfg.label)
    check('references 图标高亮组已定义', vim.fn.hlexists('VVI18nReferenceIcon') == 1)
    check('references 数字高亮与图标统一为 Special', (function()
      local count = vim.api.nvim_get_hl(0, { name = refs_cfg.count_hl })
      return type(count) == 'table' and count.link == 'Special'
    end)())
    check('classify 命中', (i18n.classify('app.hero.title')) == 'hit')
    check('classify 缺键=missing', (i18n.classify('app.hero.NOPE')) == 'missing')
    check('classify 越界=out', (i18n.classify('zzz.foo')) == 'out')

    -- display.compute（挂真实 Home.tsx，走 collect_buffer 多源）
    local buf = vim.fn.bufadd(H.fixture('ns-app/src/pages/Home.tsx'))
    vim.fn.bufload(buf)
    vim.bo[buf].filetype = 'typescriptreact'
    local items = display.compute(i18n, i18n.get_config(), buf)
    check('compute 有预览项', #items > 0, #items)
    local hit
    for _, it in ipairs(items) do if it.full_key == 'app.hero.title' then hit = it end end
    check('compute 命中 app.hero.title', hit ~= nil and not hit.missing)

    vim.api.nvim_set_current_buf(buf)
    local src_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    for i, line in ipairs(src_lines) do
      local col = line:find('hero.title', 1, true)
      if col then
        vim.api.nvim_win_set_cursor(0, { i, col - 1 })
        break
      end
    end
    -- 查看与编辑是同一个浮窗：打开即可读到各语言译文，标题带当前 key
    vim.cmd('VVI18nEdit')
    local edit_buf = vim.api.nvim_get_current_buf()
    local edit_lines = vim.api.nvim_buf_get_lines(edit_buf, 0, -1, false)
    local edit_text = table.concat(edit_lines, '\n')
    local edit_title, edit_footer = '', ''
    for _, chunk in ipairs(vim.api.nvim_win_get_config(0).title or {}) do edit_title = edit_title .. chunk[1] end
    for _, chunk in ipairs(vim.api.nvim_win_get_config(0).footer or {}) do edit_footer = edit_footer .. chunk[1] end
    check('VVI18nEdit 打开窗口', vim.bo[edit_buf].filetype == 'vv-i18n-editor')
    check('VVI18nEdit 标题含当前 key', edit_title:find('app.hero.title', 1, true) ~= nil, edit_title)
    check('VVI18nEdit 含译文', edit_text:find('Hero', 1, true) ~= nil and edit_text:find('英雄', 1, true) ~= nil)
    local value_cols = {}
    for _, line in ipairs(edit_lines) do
      local col = line:find('Hero', 1, true) or line:find('英雄', 1, true)
      if col then value_cols[#value_cols + 1] = col end
    end
    check('VVI18nEdit 各语言译文列对齐', #value_cols == 2 and value_cols[1] == value_cols[2], vim.inspect(value_cols))
    check('VVI18nEdit 页脚含复制与重载', edit_footer:find('gy Copy key', 1, true) ~= nil
      and edit_footer:find('gr Reload', 1, true) ~= nil and edit_footer:find('q Close', 1, true) ~= nil, edit_footer)
    vim.fn.setreg('+', '')
    vim.api.nvim_feedkeys('gy', 'mx', false)
    check('gy 复制当前 key', vim.fn.getreg('+') == 'app.hero.title', vim.fn.getreg('+'))
    check('已无单独的预览命令', vim.fn.exists(':VVI18nInfo') == 0)
    pcall(vim.api.nvim_win_close, 0, true)

    -- S6 preferred_langs
    check('默认 preferred_lang = 字典序首个 en-US', i18n.preferred_lang({ 'zh-CN', 'en-US' }) == 'en-US')
    i18n.setup(vim.tbl_deep_extend('force', H.ns_config(), { display = { preferred_langs = { 'zh-CN' } } }))
    i18n.reload()
    check('首选语言配置为 zh-CN 后选择中文', i18n.preferred_lang({ 'zh-CN', 'en-US' }) == 'zh-CN')

    --------------------------------------------------------------------------------
    -- 多源（mono-repo）：top-key 源 + filename 源 共存
    --------------------------------------------------------------------------------
    i18n.setup({
      root = H.FIXTURES,
      display = { enable = false },
      sources = {
        { prefix = 'app', root = 'ns-app/src', discover = { 'components/*/locales', 'i18n/common' },
          mount = 'top-key', namespace = 'two-level', lang = '{lang}.ts', hooks = { 'useT' } },
        { prefix = '', root = 'file-ns/src', discover = { 'locales' },
          mount = 'filename', namespace = 'hook-arg', lang = '{lang}/{ns}.json', hooks = { 'useTranslation' } },
      },
    })
    local idxs = i18n.reload()
    check('多源建 2 索引', #idxs == 2, #idxs)
    check('多源 lookup 源1 app.hero.title', i18n.lookup('app.hero.title') ~= nil)
    check('多源 lookup 源2 common.ok', i18n.lookup('common.ok') ~= nil)
    check('多源 files_for 源2', (function() local f = i18n.files_for('common.ok'); return f and #f == 2 end)())

    -- 回归：路径作用域全链路。修复前：两个互斥 root 的源各自对对方包内的调用凭
    -- no-binding 前缀造出竞争 key，collect_buffer 整体判 ambiguous，display/引用计数全部丢失
    local function buffer_at(path)
      local b = vim.fn.bufadd(path)
      vim.fn.bufload(b)
      vim.bo[b].filetype = 'typescriptreact'
      return b
    end

    local ns_buf = buffer_at(H.fixture('ns-app/src/pages/Home.tsx'))
    local ns_hits = {}
    for _, r in ipairs(i18n.collect_buffer(ns_buf)) do
      if r.kind == 'hit' then ns_hits[#ns_hits + 1] = r.full_key end
    end
    check('多源下 ns-app 文件命中自身键', vim.tbl_contains(ns_hits, 'app.hero.title'), vim.inspect(ns_hits))
    check('多源下 ns-app 文件不再判歧义', (function()
      for _, r in ipairs(i18n.collect_buffer(ns_buf)) do
        if r.kind == 'ambiguous' then return false end
      end
      return true
    end)())

    local file_ns_buf = buffer_at(H.fixture('file-ns/src/App.tsx'))
    local file_ns_first = i18n.collect_buffer(file_ns_buf)[1]
    check('多源下 file-ns 文件命中 common.ok', file_ns_first and file_ns_first.kind == 'hit'
      and file_ns_first.full_key == 'common.ok', file_ns_first and file_ns_first.kind)

    -- 回归：root 尾斜杠归一化后仍按辖区解析（不静默回退全 source）
    i18n.setup({
      root = H.FIXTURES,
      display = { enable = false },
      sources = {
        { prefix = 'app', root = 'ns-app/src', discover = { 'components/*/locales', 'i18n/common' },
          mount = 'top-key', namespace = 'two-level', lang = '{lang}.ts', hooks = { 'useT' } },
        { prefix = '', root = 'file-ns/src/', discover = { 'locales' },
          mount = 'filename', namespace = 'hook-arg', lang = '{lang}/{ns}.json', hooks = { 'useTranslation' } },
      },
    })
    i18n.reload()
    local slash_first = i18n.collect_buffer(file_ns_buf)[1]
    check('root 尾斜杠归一化后仍按辖区命中', slash_first and slash_first.kind == 'hit'
      and slash_first.full_key == 'common.ok', slash_first and slash_first.kind)

    local scanner_config = H.ns_config()
    scanner_config.references = {
      scanners = { {
        id = 'python',
        extensions = { 'py' },
        names = { 'gettext' },
        collect = function() return {} end,
      } },
    }
    i18n.setup(scanner_config)
    local reference_autocmds = vim.api.nvim_get_autocmds({ group = 'VVI18nReferencesIndex', event = 'BufWritePost' })
    local has_python_pattern = false
    for _, autocmd in ipairs(reference_autocmds) do
      if autocmd.pattern == '*.py' then has_python_pattern = true end
    end
    check('外部 scanner 扩展保存时的增量扫描监听', has_python_pattern)
  end)
end

return T
