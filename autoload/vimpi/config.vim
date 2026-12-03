" vimpi/config.vim - layered configuration.
"
" Lookup order (later wins):
"   1. built-in defaults
"   2. $VIMPI_CONFIG, or ~/.vimpi/config.json
"   3. ./.vimpi.json
"   4. ./.pi/vimpi.json       (so a pi project can carry vimpi settings)
"
" Config files are JSON objects; unknown keys are kept, so extensions can read
" them later.  Environment variables referenced as ${NAME} inside string values
" are expanded (handy for api_key).

let s:save_cpo = &cpo
set cpo&vim

let s:defaults = {
      \ 'provider': 'openai',
      \ 'model': '',
      \ 'base_url': '',
      \ 'api_key': '',
      \ 'api_key_env': '',
      \ 'headers': {},
      \ 'temperature': 0.2,
      \ 'max_tokens': 4096,
      \ 'timeout': 300,
      \ 'max_tool_rounds': 50,
      \ 'auto_approve': [],
      \ 'auto_approve_all': 0,
      \ 'tools': ['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls'],
      \ 'system_prompt': '',
      \ 'system_prompt_override': '',
      \ 'context_files': ['AGENTS.md', '.pi/AGENTS.md'],
      \ 'skills_dirs': ['.pi/skills', '~/.vimpi/skills'],
      \ 'resume': 1,
      \ 'show_tool_output_lines': 16,
      \ 'history_limit': 200,
      \ 'debug': 0,
      \ }

" Provider presets.  A preset only supplies base_url/model/api_key_env and
" headers when the user has not set them explicitly.
let s:presets = {
      \ 'openai': {
      \   'base_url': 'https://api.openai.com/v1',
      \   'model': 'gpt-4o-mini',
      \   'api_key_env': 'OPENAI_API_KEY',
      \ },
      \ 'anthropic': {
      \   'base_url': 'https://api.anthropic.com/v1',
      \   'model': 'claude-sonnet-4-5',
      \   'api_key_env': 'ANTHROPIC_API_KEY',
      \ },
      \ 'openrouter': {
      \   'base_url': 'https://openrouter.ai/api/v1',
      \   'model': 'anthropic/claude-sonnet-4.5',
      \   'api_key_env': 'OPENROUTER_API_KEY',
      \   'headers': {'HTTP-Referer': 'https://github.com/vimpi', 'X-Title': 'vimpi'},
      \ },
      \ 'deepseek': {
      \   'base_url': 'https://api.deepseek.com/v1',
      \   'model': 'deepseek-chat',
      \   'api_key_env': 'DEEPSEEK_API_KEY',
      \ },
      \ 'google': {
      \   'base_url': 'https://generativelanguage.googleapis.com/v1beta/openai',
      \   'model': 'gemini-2.0-flash',
      \   'api_key_env': 'GEMINI_API_KEY',
      \ },
      \ 'groq': {
      \   'base_url': 'https://api.groq.com/openai/v1',
      \   'model': 'llama-3.3-70b-versatile',
      \   'api_key_env': 'GROQ_API_KEY',
      \ },
      \ 'mistral': {
      \   'base_url': 'https://api.mistral.ai/v1',
      \   'model': 'mistral-large-latest',
      \   'api_key_env': 'MISTRAL_API_KEY',
      \ },
      \ 'xai': {
      \   'base_url': 'https://api.x.ai/v1',
      \   'model': 'grok-2-latest',
      \   'api_key_env': 'XAI_API_KEY',
      \ },
      \ 'ollama': {
      \   'base_url': 'http://localhost:11434/v1',
      \   'model': 'qwen2.5-coder:7b',
      \   'api_key_env': '',
      \ },
      \ 'lmstudio': {
      \   'base_url': 'http://localhost:1234/v1',
      \   'model': 'local-model',
      \   'api_key_env': '',
      \ },
      \ 'custom': {
      \   'base_url': '',
      \   'model': '',
      \   'api_key_env': '',
      \ },
      \ }

function! s:DeepCopy(v) abort
  if exists('*deepcopy')
    return deepcopy(a:v)
  endif
  if type(a:v) == type({})
    let l:out = {}
    for l:pair in items(a:v)
      let l:out[l:pair[0]] = s:DeepCopy(l:pair[1])
    endfor
    return l:out
  elseif type(a:v) == type([])
    let l:out = []
    for l:val in a:v
      call add(l:out, s:DeepCopy(l:val))
    endfor
    return l:out
  endif
  return a:v
endfunction

function! s:Merge(base, over) abort
  for l:pair in items(a:over)
    let l:k = l:pair[0]
    let l:val = l:pair[1]
    if type(l:val) == type({}) && has_key(a:base, l:k) && type(a:base[l:k]) == type({})
      call s:Merge(a:base[l:k], l:val)
    else
      let a:base[l:k] = s:DeepCopy(l:val)
    endif
  endfor
  return a:base
endfunction

function! s:ExpandEnv(s) abort
  let l:out = a:s
  let l:guard = 0
  while l:out =~# '\${[A-Za-z_][A-Za-z0-9_]*}'
    let l:name = matchstr(l:out, '\${[A-Za-z_][A-Za-z0-9_]*}')
    let l:name = substitute(l:name, '^\${', '', '')
    let l:name = substitute(l:name, '}$', '', '')
    let l:value = ''
    if exists('$' . l:name)
      let l:value = eval('$' . l:name)
    endif
    let l:out = substitute(l:out, '\${' . l:name . '}', escape(l:value, '\&~'), 'g')
    let l:guard += 1
    if l:guard > 100
      break
    endif
  endwhile
  return l:out
endfunction

function! s:ExpandTree(v) abort
  if type(a:v) == type('')
    return s:ExpandEnv(a:v)
  elseif type(a:v) == type([])
    let l:out = []
    for l:item in a:v
      call add(l:out, s:ExpandTree(l:item))
    endfor
    return l:out
  elseif type(a:v) == type({})
    let l:out = {}
    for l:pair in items(a:v)
      let l:out[l:pair[0]] = s:ExpandTree(l:pair[1])
    endfor
    return l:out
  endif
  return a:v
endfunction

function! vimpi#config#GlobalPath() abort
  if exists('$VIMPI_CONFIG') && $VIMPI_CONFIG !=# ''
    return expand($VIMPI_CONFIG)
  endif
  return vimpi#util#DataDir() . '/config.json'
endfunction

function! vimpi#config#ProjectPaths(cwd) abort
  return [vimpi#util#PathJoin(a:cwd, '.vimpi.json'), vimpi#util#PathJoin(a:cwd, '.pi/vimpi.json')]
endfunction

function! vimpi#config#ReadInto(cfg, path) abort
  if !filereadable(a:path)
    return {'ok': 0, 'error': 'not found'}
  endif
  let l:r = vimpi#util#ReadJson(a:path)
  if !l:r.ok
    return {'ok': 0, 'error': a:path . ': ' . l:r.error}
  endif
  if type(l:r.value) != type({})
    return {'ok': 0, 'error': a:path . ': top-level value must be an object'}
  endif
  call s:Merge(a:cfg, s:ExpandTree(l:r.value))
  return {'ok': 1, 'error': '', 'path': a:path}
endfunction

function! vimpi#config#Presets() abort
  return s:DeepCopy(s:presets)
endfunction

function! vimpi#config#Load(cwd) abort
  let l:cfg = s:DeepCopy(s:defaults)
  let l:loaded = []

  let l:r = vimpi#config#ReadInto(l:cfg, vimpi#config#GlobalPath())
  if l:r.ok
    call add(l:loaded, l:r.path)
  elseif l:r.error !=# 'not found'
    call vimpi#util#EchoError(l:r.error)
  endif

  for l:path in vimpi#config#ProjectPaths(a:cwd)
    let l:r = vimpi#config#ReadInto(l:cfg, l:path)
    if l:r.ok
      call add(l:loaded, l:r.path)
    elseif l:r.error !=# 'not found'
      call vimpi#util#EchoError(l:r.error)
    endif
  endfor

  " Apply provider preset without overwriting explicit values.
  let l:provider = tolower(l:cfg.provider)
  if has_key(s:presets, l:provider)
    let l:preset = s:presets[l:provider]
    if l:cfg.base_url ==# ''
      let l:cfg.base_url = l:preset.base_url
    endif
    if l:cfg.model ==# ''
      let l:cfg.model = l:preset.model
    endif
    if l:cfg.api_key_env ==# ''
      let l:cfg.api_key_env = l:preset.api_key_env
    endif
    if has_key(l:preset, 'headers')
      for l:pair in items(l:preset.headers)
        if !has_key(l:cfg.headers, l:pair[0])
          let l:cfg.headers[l:pair[0]] = l:pair[1]
        endif
      endfor
    endif
  endif

  let l:cfg.provider = l:provider
  let l:cfg.cwd = a:cwd
  let l:cfg.loaded_files = l:loaded

  " Normalise auto approval: number -> all, string/list -> tool names.
  if type(l:cfg.auto_approve) == type(0)
    let l:cfg.auto_approve_all = l:cfg.auto_approve ? 1 : 0
    let l:cfg.auto_approve = []
  elseif type(l:cfg.auto_approve) == type('')
    let l:cfg.auto_approve = split(l:cfg.auto_approve, '[, ]\+')
  elseif type(l:cfg.auto_approve) != type([])
    let l:cfg.auto_approve = []
  endif

  " API key: explicit config first, then its configured environment variable,
  " then the common variables for the provider.
  if l:cfg.api_key ==# ''
    let l:env = l:cfg.api_key_env
    if l:env !=# '' && exists('$' . l:env)
      let l:cfg.api_key = eval('$' . l:env)
    endif
  endif
  if l:cfg.api_key ==# ''
    for l:env in ['OPENAI_API_KEY', 'ANTHROPIC_API_KEY', 'OPENROUTER_API_KEY', 'DEEPSEEK_API_KEY', 'GEMINI_API_KEY', 'GROQ_API_KEY']
      if exists('$' . l:env) && eval('$' . l:env) !=# ''
        let l:cfg.api_key = eval('$' . l:env)
        break
      endif
    endfor
  endif

  if type(l:cfg.tools) != type([])
    let l:cfg.tools = s:DeepCopy(s:defaults.tools)
  endif
  if !has_key(s:presets, l:cfg.provider) && l:cfg.base_url ==# ''
    call vimpi#util#EchoError('Unknown provider "' . l:cfg.provider . '" and no base_url configured')
  endif

  return l:cfg
endfunction

function! vimpi#config#WriteExample(path) abort
  let l:example = {
        \ 'provider': 'openai',
        \ 'model': 'gpt-4o-mini',
        \ 'api_key': '${OPENAI_API_KEY}',
        \ 'base_url': '',
        \ 'temperature': 0.2,
        \ 'max_tokens': 4096,
        \ 'auto_approve': [],
        \ 'tools': ['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls'],
        \ }
  let l:dir = fnamemodify(a:path, ':h')
  if l:dir !=# '' && !isdirectory(l:dir)
    call vimpi#util#MkdirP(l:dir)
  endif
  let l:lines = [
        \ '{',
        \ '  "provider": "openai",',
        \ '  "model": "gpt-4o-mini",',
        \ '  "api_key": "${OPENAI_API_KEY}",',
        \ '  "base_url": "",',
        \ '  "temperature": 0.2,',
        \ '  "max_tokens": 4096,',
        \ '  "auto_approve": [],',
        \ '  "tools": ["read", "bash", "edit", "write", "grep", "find", "ls"]',
        \ '}',
        \ ]
  call writefile(l:lines, a:path)
  return l:example
endfunction

function! vimpi#config#ProviderNames(arglead, cmdline, cursorpos) abort
  let l:names = sort(keys(s:presets))
  return filter(l:names, 'stridx(v:val, a:arglead) == 0')
endfunction

function! vimpi#config#Describe(cfg) abort
  let l:lines = []
  call add(l:lines, 'provider:   ' . a:cfg.provider)
  call add(l:lines, 'model:      ' . a:cfg.model)
  call add(l:lines, 'base_url:   ' . a:cfg.base_url)
  call add(l:lines, 'api_key:    ' . (a:cfg.api_key ==# '' ? '(none)' : '***'))
  call add(l:lines, 'tools:      ' . join(a:cfg.tools, ', '))
  call add(l:lines, 'approve:    ' . (a:cfg.auto_approve_all ? 'all' : (empty(a:cfg.auto_approve) ? 'mutating tools ask' : join(a:cfg.auto_approve, ', '))))
  call add(l:lines, 'config:     ' . join(a:cfg.loaded_files, ', '))
  return l:lines
endfunction

" Switch provider at runtime (used by /provider and :PiProvider).  Presets reset
" the transport fields; a custom provider keeps the current base_url/model.
function! vimpi#config#SetProvider(cfg, name) abort
  let l:name = tolower(vimpi#util#Trim(a:name))
  if !has_key(s:presets, l:name)
    return {'ok': 0, 'error': 'unknown provider: ' . l:name . ' (known: ' . join(sort(keys(s:presets)), ', ') . ')'}
  endif
  let l:preset = s:presets[l:name]
  let a:cfg.provider = l:name
  if l:name !=# 'custom'
    let a:cfg.base_url = l:preset.base_url
    let a:cfg.model = l:preset.model
    let a:cfg.api_key_env = l:preset.api_key_env
    let a:cfg.headers = {}
    if has_key(l:preset, 'headers')
      let a:cfg.headers = s:DeepCopy(l:preset.headers)
    endif
    let a:cfg.api_key = ''
    if l:preset.api_key_env !=# '' && exists('$' . l:preset.api_key_env)
      let a:cfg.api_key = eval('$' . l:preset.api_key_env)
    endif
  endif
  return {'ok': 1, 'error': ''}
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
