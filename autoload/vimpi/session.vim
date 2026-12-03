" vimpi/session.vim - conversation persistence.
"
" A session is a JSON object:
"   {version, id, cwd, created, updated, title, model, messages}
" Messages use pi's canonical OpenAI-style shape:
"   {'role': 'user', 'content': '...'}
"   {'role': 'assistant', 'content': '...', 'tool_calls': [...]}
"   {'role': 'tool', 'tool_call_id': '...', 'name': 'bash', 'content': '...'}
" Providing canonical messages at rest keeps exports readable and lets other
" tools consume vimpi sessions without knowing about the active provider.

let s:save_cpo = &cpo
set cpo&vim

function! s:Checksum(s) abort
  let l:sum = 5381
  let l:i = 0
  while l:i < strlen(a:s)
    let l:sum = (l:sum * 33 + char2nr(strpart(a:s, l:i, 1))) % 2147483647
    let l:i += 1
  endwhile
  return l:sum
endfunction

function! vimpi#session#ProjectDir(cwd) abort
  let l:cwd = vimpi#util#NormalizeDir(a:cwd)
  let l:name = vimpi#util#SanitizeName(l:cwd)
  if strlen(l:name) > 60
    let l:name = strpart(l:name, 0, 60)
  endif
  if l:name ==# ''
    let l:name = 'root'
  endif
  let l:name = l:name . '-' . s:Checksum(l:cwd)
  return vimpi#util#DataDir() . '/sessions/' . l:name
endfunction

function! vimpi#session#New(cwd, model) abort
  let l:cwd = vimpi#util#NormalizeDir(a:cwd)
  let l:dir = vimpi#session#ProjectDir(l:cwd)
  call vimpi#util#MkdirP(l:dir)
  let l:id = vimpi#util#UniqueId()
  return {
        \ 'version': 1,
        \ 'id': l:id,
        \ 'cwd': l:cwd,
        \ 'created': vimpi#util#Now(),
        \ 'updated': vimpi#util#Now(),
        \ 'title': '',
        \ 'model': a:model,
        \ 'messages': [],
        \ 'path': vimpi#util#PathJoin(l:dir, l:id . '.json'),
        \ }
endfunction

function! vimpi#session#Save(session) abort
  let a:session.updated = vimpi#util#Now()
  if a:session.title ==# ''
    for l:msg in a:session.messages
      if get(l:msg, 'role', '') ==# 'user'
        let a:session.title = vimpi#util#Shorten(substitute(get(l:msg, 'content', ''), '[\r\n]\+', ' ', 'g'), 60)
        break
      endif
    endfor
  endif
  let l:out = copy(a:session)
  if has_key(l:out, 'path')
    call remove(l:out, 'path')
  endif
  let l:out.messages = a:session.messages
  return vimpi#util#WriteJson(a:session.path, l:out)
endfunction

function! vimpi#session#Load(path) abort
  let l:r = vimpi#util#ReadJson(a:path)
  if !l:r.ok
    return {'ok': 0, 'error': l:r.error, 'session': {}}
  endif
  let l:s = l:r.value
  if type(l:s) != type({}) || type(get(l:s, 'messages', 0)) != type([])
    return {'ok': 0, 'error': 'not a vimpi session: ' . a:path, 'session': {}}
  endif
  if !has_key(l:s, 'created')
    let l:s.created = vimpi#util#Now()
  endif
  if !has_key(l:s, 'title')
    let l:s.title = ''
  endif
  if !has_key(l:s, 'model')
    let l:s.model = ''
  endif
  let l:s.path = a:path
  return {'ok': 1, 'error': '', 'session': l:s}
endfunction

function! vimpi#session#Files(cwd) abort
  let l:dir = vimpi#session#ProjectDir(a:cwd)
  if !isdirectory(l:dir)
    return []
  endif
  let l:files = glob(l:dir . '/*.json', 1, 1)
  return sort(l:files, 's:ByMtimeDesc')
endfunction

function! s:ByMtimeDesc(a, b) abort
  let l:ta = getftime(a:a)
  let l:tb = getftime(a:b)
  if l:ta == l:tb
    return a:a ==# a:b ? 0 : (a:a ># a:b ? -1 : 1)
  endif
  return l:ta > l:tb ? -1 : 1
endfunction

function! vimpi#session#Latest(cwd) abort
  let l:files = vimpi#session#Files(a:cwd)
  if empty(l:files)
    return {'ok': 0, 'session': {}}
  endif
  return vimpi#session#Load(l:files[0])
endfunction

function! vimpi#session#List(cwd) abort
  let l:out = []
  for l:path in vimpi#session#Files(a:cwd)
    let l:r = vimpi#session#Load(l:path)
    if l:r.ok
      let l:s = l:r.session
      call add(l:out, {
            \ 'path': l:path,
            \ 'id': get(l:s, 'id', fnamemodify(l:path, ':t:r')),
            \ 'title': get(l:s, 'title', ''),
            \ 'updated': get(l:s, 'updated', ''),
            \ 'model': get(l:s, 'model', ''),
            \ 'messages': len(l:s.messages),
            \ 'mtime': getftime(l:path),
            \ })
    endif
  endfor
  return l:out
endfunction

" Keep the transcript bounded without orphaning tool results.  The cut always
" starts at a user message so the provider never sees a tool result whose
" assistant tool_call was dropped.
function! vimpi#session#Trim(messages, limit) abort
  if a:limit <= 0 || len(a:messages) <= a:limit
    return a:messages
  endif
  let l:start = len(a:messages) - a:limit
  while l:start < len(a:messages) && get(a:messages[l:start], 'role', '') !=# 'user'
    let l:start += 1
  endwhile
  if l:start >= len(a:messages)
    " No user message in the tail; keep the last user turn by walking back.
    let l:start = len(a:messages) - 1
    while l:start > 0 && get(a:messages[l:start], 'role', '') !=# 'user'
      let l:start -= 1
    endwhile
  endif
  return a:messages[l:start :]
endfunction

function! vimpi#session#AddUser(session, text) abort
  call add(a:session.messages, {'role': 'user', 'content': a:text})
endfunction

function! vimpi#session#AddAssistant(session, text, tool_calls) abort
  let l:msg = {'role': 'assistant', 'content': a:text}
  if !empty(a:tool_calls)
    let l:msg.tool_calls = a:tool_calls
  endif
  call add(a:session.messages, l:msg)
  return l:msg
endfunction

function! vimpi#session#AddToolResult(session, call_id, name, text) abort
  call add(a:session.messages, {
        \ 'role': 'tool',
        \ 'tool_call_id': a:call_id,
        \ 'name': a:name,
        \ 'content': a:text,
        \ })
endfunction

function! vimpi#session#Export(session) abort
  let l:out = []
  call add(l:out, '# ' . (a:session.title ==# '' ? 'vimpi session' : a:session.title))
  call add(l:out, '')
  call add(l:out, '- cwd: `' . a:session.cwd . '`')
  call add(l:out, '- model: `' . a:session.model . '`')
  call add(l:out, '- created: ' . a:session.created)
  call add(l:out, '- updated: ' . a:session.updated)
  call add(l:out, '')
  for l:msg in a:session.messages
    let l:role = get(l:msg, 'role', '')
    if l:role ==# 'user'
      call add(l:out, '## User')
      call add(l:out, '')
      call extend(l:out, split(get(l:msg, 'content', ''), "\n", 1))
      call add(l:out, '')
    elseif l:role ==# 'assistant'
      if get(l:msg, 'content', '') !=# ''
        call add(l:out, '## Assistant')
        call add(l:out, '')
        call extend(l:out, split(l:msg.content, "\n", 1))
        call add(l:out, '')
      endif
      for l:call in get(l:msg, 'tool_calls', [])
        let l:fn = get(l:call, 'function', {})
        call add(l:out, '### Tool call: ' . get(l:fn, 'name', '?'))
        call add(l:out, '')
        call add(l:out, '```json')
        call extend(l:out, split(get(l:fn, 'arguments', '{}'), "\n", 1))
        call add(l:out, '```')
        call add(l:out, '')
      endfor
    elseif l:role ==# 'tool'
      call add(l:out, '### Tool result: ' . get(l:msg, 'name', '?'))
      call add(l:out, '')
      call add(l:out, '```')
      call extend(l:out, split(get(l:msg, 'content', ''), "\n", 1))
      call add(l:out, '```')
      call add(l:out, '')
    endif
  endfor
  return join(l:out, "\n") . "\n"
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
