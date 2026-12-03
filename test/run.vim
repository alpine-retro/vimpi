" Headless test suite for vimpi.  Run with test/run.sh.
" Every test is plain Vim script so it works on Vim 7.4, Vim 9 and Neovim.

set nocompatible
set nomore
set shortmess+=I
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' . fnameescape(s:root)

let g:failures = []
let g:checks = 0

function! Check(name, cond) abort
  let g:checks += 1
  if !a:cond
    call add(g:failures, a:name)
  endif
endfunction

function! CheckEq(name, expected, actual) abort
  let g:checks += 1
  if a:expected !=# a:actual
    call add(g:failures, a:name . ' (expected ' . string(a:expected) . ', got ' . string(a:actual) . ')')
  endif
endfunction

" ---------------------------------------------------------------------------
" environment
" ---------------------------------------------------------------------------

let s:tmp = tempname()
call mkdir(s:tmp . '/home/.vimpi', 'p')
let s:home = s:tmp . '/home'
let $VIMPI_HOME = s:home
let s:work = s:tmp . '/work'
call mkdir(s:work, 'p')

" ---------------------------------------------------------------------------
" json
" ---------------------------------------------------------------------------

let s:json = '{"a":[1,2.5,true,false,null,"x\ny"],"b":{"c":"\u4e2d\u6587 \ud83d\ude00"}}'
let s:v = vimpi#json#DecodeFallback(s:json)
call CheckEq('json fallback number', 1, s:v.a[0])
call CheckEq('json fallback float', 2.5, s:v.a[1])
call CheckEq('json fallback true', 1, s:v.a[2])
call CheckEq('json fallback false', 0, s:v.a[3])
call CheckEq('json fallback null', '', s:v.a[4])
call CheckEq('json fallback newline', "x\ny", s:v.a[5])
call CheckEq('json fallback unicode', "中文 😀", s:v.b.c)
let s:round = vimpi#json#DecodeFallback(vimpi#json#EncodeFallback(s:v))
call CheckEq('json fallback roundtrip', s:v.b.c, s:round.b.c)
call CheckEq('json builtin decode', 1, vimpi#json#Decode('{"x": true}').x)
call CheckEq('json escape encode', '"a\nb"', vimpi#json#EncodeFallback("a\nb"))

" ---------------------------------------------------------------------------
" util
" ---------------------------------------------------------------------------

call CheckEq('trim', 'hi', vimpi#util#Trim(" \t hi \n"))
call CheckEq('format size bytes', '512B', vimpi#util#FormatSize(512))
call CheckEq('format size kb', '2.0KB', vimpi#util#FormatSize(2048))
let s:h = vimpi#util#TruncateHead(['a', 'b', 'c'], 2, 100)
call CheckEq('head lines', 2, len(s:h.lines))
call Check('head truncated', s:h.truncated)
let s:t = vimpi#util#TruncateTail(['a', 'b', 'c'], 2, 100)
call CheckEq('tail keeps end', 'c', s:t.lines[1])
call CheckEq('path relative', s:work . '/a/b', vimpi#util#AbsPath('a/b', s:work))
call CheckEq('shorten', 'abc...', vimpi#util#Shorten('abcdefgh', 6))

" ---------------------------------------------------------------------------
" config
" ---------------------------------------------------------------------------

call writefile(['{"provider":"deepseek","api_key":"${VIMPI_TEST_KEY}","temperature":0.4}'], s:home . '/.vimpi/config.json')
call writefile(['{"model":"override","auto_approve":["bash"],"tools":["read","bash"]}'], s:work . '/.vimpi.json')
let $VIMPI_TEST_KEY = 'sekret'
let s:cfg = vimpi#config#Load(s:work)
call CheckEq('config provider', 'deepseek', s:cfg.provider)
call CheckEq('config preset base', 'https://api.deepseek.com/v1', s:cfg.base_url)
call CheckEq('config project model', 'override', s:cfg.model)
call CheckEq('config env key', 'sekret', s:cfg.api_key)
call CheckEq('config temperature', 0.4, s:cfg.temperature)
call CheckEq('config approve', 'bash', join(s:cfg.auto_approve, ','))
call Check('config files loaded', index(s:cfg.loaded_files, s:work . '/.vimpi.json') >= 0)
let s:r = vimpi#config#SetProvider(s:cfg, 'anthropic')
call Check('set provider ok', s:r.ok)
call CheckEq('set provider name', 'anthropic', s:cfg.provider)
call Check('unknown provider rejected', !vimpi#config#SetProvider(s:cfg, 'nope').ok)

" A fresh config for tool tests.
let s:toolcfg = {'cwd': s:work, 'auto_approve_all': 1, 'tools': vimpi#tools#Names()}

" ---------------------------------------------------------------------------
" tools
" ---------------------------------------------------------------------------

let s:w = vimpi#tools#Run('write', {'path': 'dir/a.txt', 'content': "hello\nworld\n"}, s:toolcfg)
call Check('write ok', s:w.ok)
call Check('write made directory', filereadable(s:work . '/dir/a.txt'))
let s:r = vimpi#tools#Run('read', {'path': 'dir/a.txt'}, s:toolcfg)
call CheckEq('read content', "hello\nworld", s:r.output)

let s:e = vimpi#tools#Run('edit', {'path': 'dir/a.txt', 'edits': [
      \ {'oldText': 'hello', 'newText': 'goodbye'},
      \ {'oldText': 'world', 'newText': 'vim'},
      \ ]}, s:toolcfg)
call Check('edit ok', s:e.ok)
call CheckEq('edit applied', "goodbye\nvim\n", vimpi#util#ReadText(s:work . '/dir/a.txt').content)

let s:e2 = vimpi#tools#Run('edit', {'path': 'dir/a.txt', 'edits': [{'oldText': 'o', 'newText': '0'}]}, s:toolcfg)
call Check('edit rejects non-unique', !s:e2.ok)
call Check('edit mentions unique', s:e2.output =~# 'not unique')

let s:e3 = vimpi#tools#Run('edit', {'path': 'dir/a.txt', 'edits': [{'oldText': 'nope', 'newText': 'x'}]}, s:toolcfg)
call Check('edit rejects missing', !s:e3.ok)

let s:crlf = "a\r\nb\r\n"
call vimpi#util#WriteText(s:work . '/crlf.txt', s:crlf)
let s:e4 = vimpi#tools#Run('edit', {'path': 'crlf.txt', 'edits': [{'oldText': "a\nb", 'newText': "a\nc"}]}, s:toolcfg)
call Check('edit crlf ok', s:e4.ok)
call CheckEq('edit crlf preserved', "a\r\nc\r\n", vimpi#util#ReadText(s:work . '/crlf.txt').content)

let s:b = vimpi#tools#Run('bash', {'command': 'echo out; echo err >&2; exit 4'}, s:toolcfg)
call Check('bash nonzero fails', !s:b.ok)
call Check('bash captures stderr', s:b.output =~# 'err')
call Check('bash reports code', s:b.output =~# 'code 4')

let s:g = vimpi#tools#Run('grep', {'pattern': 'vim', 'path': 'dir'}, s:toolcfg)
call Check('grep ok', s:g.ok)
call Check('grep no ./ prefix', s:g.output !~# '^\./')
call CheckEq('grep line', 'dir/a.txt:2:vim', s:g.output)

let s:f = vimpi#tools#Run('find', {'pattern': '*.txt', 'path': '.'}, s:toolcfg)
call Check('find ok', s:f.ok)
call Check('find found a', s:f.output =~# 'a.txt')

let s:l = vimpi#tools#Run('ls', {'path': 'dir'}, s:toolcfg)
call CheckEq('ls entries', 'a.txt', s:l.output)

" ---------------------------------------------------------------------------
" providers
" ---------------------------------------------------------------------------

let s:p = vimpi#providers#NewParser('openai')
let s:ev = []
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: {"choices":[{"delta":{"content":"Hel"}}]}'))
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: {"choices":[{"delta":{"content":"lo"}}]}'))
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"bash","arguments":"{\"command\":"}}]}}]}'))
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"ls\"}"}}]}}]}'))
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}'))
call extend(s:ev, vimpi#providers#HandleLine(s:p, 'data: [DONE]'))
call CheckEq('sse text', 'Hello', get(s:ev[0], 'text', '') . get(s:ev[1], 'text', ''))
let s:tool = s:ev[2]
call CheckEq('sse tool name', 'bash', s:tool.name)
call CheckEq('sse tool id', 'c1', s:tool.id)
call CheckEq('sse tool args', '{"command":"ls"}', s:ev[3].text . s:ev[4].text)
call CheckEq('sse done', 'tool_calls', s:ev[5].reason)
call Check('sse finalize no duplicate done', empty(vimpi#providers#Finalize(s:p, '', 200)))

let s:a = vimpi#providers#NewParser('anthropic')
let s:aev = []
call extend(s:aev, vimpi#providers#HandleLine(s:a, 'event: content_block_start'))
call extend(s:aev, vimpi#providers#HandleLine(s:a, 'data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}'))
call extend(s:aev, vimpi#providers#HandleLine(s:a, 'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hi"}}'))
call extend(s:aev, vimpi#providers#HandleLine(s:a, 'data: {"type":"message_stop"}'))
call CheckEq('anthropic text', 'hi', s:aev[0].text)
call CheckEq('anthropic done', 'stop', s:aev[1].reason)

let s:msgs = [
      \ {'role': 'user', 'content': 'hi'},
      \ {'role': 'assistant', 'content': '', 'tool_calls': [{'id': 't1', 'type': 'function', 'function': {'name': 'bash', 'arguments': '{"command":"ls"}'}}]},
      \ {'role': 'tool', 'tool_call_id': 't1', 'name': 'bash', 'content': 'a'},
      \ {'role': 'tool', 'tool_call_id': 't2', 'name': 'read', 'content': 'b'},
      \ ]
let s:acfg = {'provider': 'anthropic', 'api': 'anthropic', 'base_url': 'https://x/v1', 'model': 'm', 'api_key': 'k', 'headers': {}, 'temperature': 0.2, 'max_tokens': 10, 'tools': ['read'], 'history_limit': 100}
let s:areq = vimpi#providers#BuildRequest(s:acfg, s:msgs, {'system': 's', 'stream': 1})
let s:abody = vimpi#json#Decode(s:areq.body)
call CheckEq('anthropic grouped tool results', 2, len(s:abody.messages[2].content))
call CheckEq('anthropic tool input', 'ls', s:abody.messages[1].content[0].input.command)

" ---------------------------------------------------------------------------
" sessions
" ---------------------------------------------------------------------------

let g:vimpi = {}
call vimpi#agent#Init(s:work)
call vimpi#session#AddUser(g:vimpi.session, 'first question')
call vimpi#session#AddAssistant(g:vimpi.session, 'answer', [])
call vimpi#agent#Save()
let s:sid = g:vimpi.session.id
let g:vimpi = {}
call vimpi#agent#Init(s:work)
call CheckEq('session resume', s:sid, g:vimpi.session.id)
call CheckEq('session messages', 2, len(g:vimpi.session.messages))
let s:slist = vimpi#session#List(s:work)
call Check('session title', !empty(s:slist) && s:slist[0].title ==# 'first question')
let s:trimmed = vimpi#session#Trim([
      \ {'role': 'assistant', 'content': 'x', 'tool_calls': [{'id': 'c'}]},
      \ {'role': 'tool', 'content': 'r'},
      \ {'role': 'user', 'content': 'u'},
      \ ], 2)
call CheckEq('trim starts at user', 'user', s:trimmed[0].role)

" ---------------------------------------------------------------------------
" ui (offline)
" ---------------------------------------------------------------------------

let $VIMPI_HOME = s:tmp . '/ui-home'
call mkdir($VIMPI_HOME . '/.vimpi', 'p')
execute 'cd ' . fnameescape(s:work)
let g:vimpi = {}
call vimpi#agent#Init(s:work)
let g:vimpi.cfg.base_url = ''
call vimpi#ui#Open()
call setline(line('$'), '❯ hello there')
call vimpi#ui#Submit()
let s:lines = getline(1, '$')
call Check('ui renders user', index(s:lines, '❯ hello there') >= 0)
call Check('ui reports missing base_url', join(s:lines, "\n") =~# 'No base_url')
call Check('ui restores prompt', s:lines[-1] ==# '❯ ')

" ---------------------------------------------------------------------------
" prompt
" ---------------------------------------------------------------------------

call writefile(['Project rules: use tabs.'], s:work . '/AGENTS.md')
let s:prompt = vimpi#prompt#System(vimpi#config#Load(s:work))
call Check('prompt mentions cwd', s:prompt =~# s:work)
call Check('prompt includes AGENTS', s:prompt =~# 'use tabs')
call Check('prompt lists tools', s:prompt =~# 'read')

" ---------------------------------------------------------------------------
" report
" ---------------------------------------------------------------------------

if empty(g:failures)
  call writefile(['OK ' . g:checks . ' checks'], s:root . '/test/last-result.txt')
  qall!
else
  let s:report = ['FAIL ' . len(g:failures) . '/' . g:checks . ' checks'] + g:failures
  call writefile(s:report, s:root . '/test/last-result.txt')
  cquit
endif
