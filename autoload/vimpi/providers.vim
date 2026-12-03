" vimpi/providers.vim - request building and streaming SSE parsing.
"
" Two wire formats are supported:
"   openai    chat/completions streaming (OpenAI, OpenRouter, DeepSeek,
"             Groq, Mistral, xAI, Ollama, LM Studio, Google's OpenAI endpoint,
"             and any compatible gateway)
"   anthropic /v1/messages streaming
"
" Everything is normalised into events consumed by vimpi/agent.vim:
"   {'type':'text', 'text': '...'}
"   {'type':'tool', 'index': 0, 'id': '...', 'name': 'bash'}
"   {'type':'tool_args', 'index': 0, 'text': '...'}
"   {'type':'done', 'reason': 'stop'}
"   {'type':'error', 'message': '...'}

let s:save_cpo = &cpo
set cpo&vim

function! vimpi#providers#Api(cfg) abort
  let l:api = tolower(get(a:cfg, 'api', ''))
  if l:api ==# ''
    let l:api = a:cfg.provider ==# 'anthropic' ? 'anthropic' : 'openai'
  endif
  return l:api ==# 'anthropic' ? 'anthropic' : 'openai'
endfunction

function! s:Headers(cfg, api) abort
  let l:h = {'Content-Type': 'application/json'}
  let l:key = a:cfg.api_key
  if l:key !=# ''
    if a:api ==# 'anthropic'
      let l:h['x-api-key'] = l:key
      let l:h['anthropic-version'] = '2023-06-01'
      let l:h['Authorization'] = 'Bearer ' . l:key
    else
      let l:h['Authorization'] = 'Bearer ' . l:key
    endif
  endif
  for l:pair in items(a:cfg.headers)
    let l:h[l:pair[0]] = type(l:pair[1]) == type('') ? l:pair[1] : string(l:pair[1])
  endfor
  return l:h
endfunction

function! s:Url(cfg, api) abort
  let l:base = substitute(a:cfg.base_url, '/\+$', '', '')
  if l:base ==# ''
    return ''
  endif
  if a:api ==# 'anthropic'
    if l:base =~# '/messages$'
      return l:base
    endif
    return l:base . '/messages'
  endif
  if l:base =~# '/chat/completions$'
    return l:base
  endif
  return l:base . '/chat/completions'
endfunction

function! s:OpenAITools(cfg) abort
  let l:out = []
  for l:def in vimpi#tools#Definitions(a:cfg)
    call add(l:out, {
          \ 'type': 'function',
          \ 'function': {
          \   'name': l:def.name,
          \   'description': l:def.description,
          \   'parameters': l:def.parameters,
          \ },
          \ })
  endfor
  return l:out
endfunction

function! s:AnthropicTools(cfg) abort
  let l:out = []
  for l:def in vimpi#tools#Definitions(a:cfg)
    call add(l:out, {
          \ 'name': l:def.name,
          \ 'description': l:def.description,
          \ 'input_schema': l:def.parameters,
          \ })
  endfor
  return l:out
endfunction

function! s:DecodeArgs(text) abort
  if type(a:text) == type({})
    return a:text
  endif
  if type(a:text) != type('') || vimpi#util#Trim(a:text) ==# ''
    return {}
  endif
  try
    let l:val = vimpi#json#Decode(a:text)
    return type(l:val) == type({}) ? l:val : {}
  catch
    return {}
  endtry
endfunction

" Convert canonical messages into Anthropic's block format.  Consecutive tool
" results are merged into a single user message, which the API requires.
function! s:AnthropicMessages(messages) abort
  let l:out = []
  let l:i = 0
  let l:n = len(a:messages)
  while l:i < l:n
    let l:msg = a:messages[l:i]
    let l:role = get(l:msg, 'role', '')
    if l:role ==# 'user'
      let l:content = get(l:msg, 'content', '')
      if type(l:content) == type('')
        if l:content !=# ''
          call add(l:out, {'role': 'user', 'content': l:content})
        endif
      else
        call add(l:out, {'role': 'user', 'content': l:content})
      endif
      let l:i += 1
    elseif l:role ==# 'assistant'
      let l:blocks = []
      let l:text = get(l:msg, 'content', '')
      if type(l:text) == type('') && l:text !=# ''
        call add(l:blocks, {'type': 'text', 'text': l:text})
      endif
      for l:call in get(l:msg, 'tool_calls', [])
        let l:fn = get(l:call, 'function', {})
        call add(l:blocks, {
              \ 'type': 'tool_use',
              \ 'id': get(l:call, 'id', 'call_' . len(l:blocks)),
              \ 'name': get(l:fn, 'name', ''),
              \ 'input': s:DecodeArgs(get(l:fn, 'arguments', '{}')),
              \ })
      endfor
      if !empty(l:blocks)
        call add(l:out, {'role': 'assistant', 'content': l:blocks})
      endif
      let l:i += 1
    elseif l:role ==# 'tool'
      let l:blocks = []
      while l:i < l:n && get(a:messages[l:i], 'role', '') ==# 'tool'
        call add(l:blocks, {
              \ 'type': 'tool_result',
              \ 'tool_use_id': get(a:messages[l:i], 'tool_call_id', ''),
              \ 'content': get(a:messages[l:i], 'content', ''),
              \ })
        let l:i += 1
      endwhile
      call add(l:out, {'role': 'user', 'content': l:blocks})
    else
      let l:i += 1
    endif
  endwhile
  return l:out
endfunction

" Build the HTTP request.  opts: {'system': '...', 'stream': 1}
function! vimpi#providers#BuildRequest(cfg, messages, opts) abort
  let l:api = vimpi#providers#Api(a:cfg)
  let l:system = get(a:opts, 'system', '')
  let l:messages = vimpi#session#Trim(a:messages, a:cfg.history_limit)
  let l:headers = s:Headers(a:cfg, l:api)
  let l:url = s:Url(a:cfg, l:api)
  let l:body = {}

  if l:api ==# 'anthropic'
    let l:body = {
          \ 'model': a:cfg.model,
          \ 'max_tokens': a:cfg.max_tokens,
          \ 'temperature': a:cfg.temperature,
          \ 'stream': a:opts.stream ? 1 : 0,
          \ 'messages': s:AnthropicMessages(l:messages),
          \ }
    if l:system !=# ''
      let l:body.system = l:system
    endif
    if index(a:cfg.tools, 'read') >= 0 || !empty(a:cfg.tools)
      let l:body.tools = s:AnthropicTools(a:cfg)
    endif
  else
    let l:msgs = []
    if l:system !=# ''
      call add(l:msgs, {'role': 'system', 'content': l:system})
    endif
    call extend(l:msgs, l:messages)
    let l:body = {
          \ 'model': a:cfg.model,
          \ 'messages': l:msgs,
          \ 'stream': a:opts.stream ? 1 : 0,
          \ 'temperature': a:cfg.temperature,
          \ 'max_tokens': a:cfg.max_tokens,
          \ }
    if !empty(a:cfg.tools)
      let l:body.tools = s:OpenAITools(a:cfg)
    endif
  endif

  let l:key = get(a:cfg, 'max_tokens_param', '')
  if l:key !=# '' && l:key !=# 'max_tokens'
    let l:body[l:key] = remove(l:body, 'max_tokens')
  endif

  return {
        \ 'api': l:api,
        \ 'url': l:url,
        \ 'headers': l:headers,
        \ 'body': vimpi#json#Encode(l:body),
        \ 'timeout': get(a:cfg, 'timeout', 300),
        \ }
endfunction

" ---------------------------------------------------------------------------
" streaming parser
" ---------------------------------------------------------------------------

function! vimpi#providers#NewParser(api) abort
  return {
        \ 'api': a:api,
        \ 'event': '',
        \ 'saw': 0,
        \ 'reason': '',
        \ 'usage': {},
        \ 'done_sent': 0,
        \ 'blocks': {},
        \ }
endfunction

function! s:TextEvent(text) abort
  return {'type': 'text', 'text': a:text}
endfunction

function! s:OpenAIDispatch(p, payload) abort
  let l:events = []
  let a:p.saw += 1
  if a:payload ==# '[DONE]'
    let a:p.done_sent = 1
    call add(l:events, {'type': 'done', 'reason': a:p.reason ==# '' ? 'stop' : a:p.reason})
    return l:events
  endif
  try
    let l:obj = vimpi#json#Decode(a:payload)
  catch
    return l:events
  endtry
  if type(l:obj) != type({})
    return l:events
  endif
  if has_key(l:obj, 'error')
    let l:err = l:obj.error
    let l:msg = type(l:err) == type({}) ? get(l:err, 'message', vimpi#json#Encode(l:err)) : s:AsText(l:err)
    call add(l:events, {'type': 'error', 'message': l:msg})
    return l:events
  endif
  if has_key(l:obj, 'usage') && type(l:obj.usage) == type({})
    let a:p.usage = l:obj.usage
  endif
  let l:choices = get(l:obj, 'choices', [])
  if type(l:choices) != type([]) || empty(l:choices)
    return l:events
  endif
  let l:choice = l:choices[0]
  let l:delta = get(l:choice, 'delta', {})
  if type(l:delta) != type({})
    let l:delta = {}
  endif
  let l:content = get(l:delta, 'content', '')
  if type(l:content) == type('')
    if l:content !=# ''
      call add(l:events, s:TextEvent(l:content))
    endif
  elseif type(l:content) == type([])
    for l:part in l:content
      if type(l:part) == type({}) && get(l:part, 'type', '') ==# 'text'
        call add(l:events, s:TextEvent(get(l:part, 'text', '')))
      endif
    endfor
  endif
  let l:calls = get(l:delta, 'tool_calls', [])
  if type(l:calls) == type([])
    for l:call in l:calls
      if type(l:call) != type({})
        continue
      endif
      let l:idx = get(l:call, 'index', 0)
      let l:id = get(l:call, 'id', '')
      let l:fn = get(l:call, 'function', {})
      let l:name = type(l:fn) == type({}) ? get(l:fn, 'name', '') : ''
      let l:args = type(l:fn) == type({}) ? get(l:fn, 'arguments', '') : ''
      if l:id !=# '' || l:name !=# ''
        call add(l:events, {'type': 'tool', 'index': l:idx, 'id': l:id, 'name': l:name})
      endif
      if type(l:args) == type('') && l:args !=# ''
        call add(l:events, {'type': 'tool_args', 'index': l:idx, 'text': l:args})
      endif
    endfor
  endif
  let l:finish = get(l:choice, 'finish_reason', '')
  if type(l:finish) == type('') && l:finish !=# ''
    let a:p.reason = l:finish
  endif
  return l:events
endfunction

function! s:AsText(v) abort
  if type(a:v) == type('')
    return a:v
  endif
  return vimpi#json#Encode(a:v)
endfunction

function! s:AnthropicDispatch(p, obj) abort
  let l:events = []
  if type(a:obj) != type({})
    return l:events
  endif
  let l:type = get(a:obj, 'type', a:p.event)
  if l:type ==# 'message_start'
    let l:msg = get(a:obj, 'message', {})
    if type(l:msg) == type({}) && has_key(l:msg, 'usage')
      let a:p.usage = l:msg.usage
    endif
  elseif l:type ==# 'content_block_start'
    let l:idx = get(a:obj, 'index', 0)
    let l:block = get(a:obj, 'content_block', {})
    let l:btype = type(l:block) == type({}) ? get(l:block, 'type', '') : ''
    let a:p.blocks[l:idx] = l:btype
    if l:btype ==# 'tool_use'
      call add(l:events, {
            \ 'type': 'tool',
            \ 'index': l:idx,
            \ 'id': get(l:block, 'id', ''),
            \ 'name': get(l:block, 'name', ''),
            \ })
      let l:input = get(l:block, 'input', {})
      if type(l:input) == type({}) && !empty(l:input)
        call add(l:events, {'type': 'tool_args', 'index': l:idx, 'text': vimpi#json#Encode(l:input)})
      endif
    endif
  elseif l:type ==# 'content_block_delta'
    let l:idx = get(a:obj, 'index', 0)
    let l:delta = get(a:obj, 'delta', {})
    let l:dtype = type(l:delta) == type({}) ? get(l:delta, 'type', '') : ''
    if l:dtype ==# 'text_delta'
      let l:text = get(l:delta, 'text', '')
      if l:text !=# ''
        call add(l:events, s:TextEvent(l:text))
      endif
    elseif l:dtype ==# 'input_json_delta'
      let l:partial = get(l:delta, 'partial_json', '')
      if l:partial !=# ''
        call add(l:events, {'type': 'tool_args', 'index': l:idx, 'text': l:partial})
      endif
    endif
  elseif l:type ==# 'message_delta'
    let l:delta = get(a:obj, 'delta', {})
    if type(l:delta) == type({})
      let l:reason = get(l:delta, 'stop_reason', '')
      if l:reason !=# ''
        let a:p.reason = l:reason
      endif
    endif
    if has_key(a:obj, 'usage') && type(a:obj.usage) == type({})
      if empty(a:p.usage)
        let a:p.usage = {}
      endif
      for l:pair in items(a:obj.usage)
        let a:p.usage[l:pair[0]] = l:pair[1]
      endfor
    endif
  elseif l:type ==# 'message_stop'
    let a:p.done_sent = 1
    call add(l:events, {'type': 'done', 'reason': a:p.reason ==# '' ? 'stop' : a:p.reason})
  elseif l:type ==# 'error'
    let l:err = get(a:obj, 'error', {})
    let l:msg = type(l:err) == type({}) ? get(l:err, 'message', vimpi#json#Encode(l:err)) : s:AsText(l:err)
    call add(l:events, {'type': 'error', 'message': l:msg})
  endif
  return l:events
endfunction

" Feed one raw output line (SSE or a blank line).  Returns a list of events.
function! vimpi#providers#HandleLine(p, line) abort
  let l:line = substitute(a:line, '\r$', '', '')
  if l:line ==# '' || l:line =~# '^:'
    return []
  endif
  if l:line =~# '^event:'
    let a:p.event = vimpi#util#Trim(strpart(l:line, 6))
    return []
  endif
  if l:line !~# '^data:'
    return []
  endif
  let l:payload = vimpi#util#Trim(strpart(l:line, 5))
  if a:p.api ==# 'openai'
    return s:OpenAIDispatch(a:p, l:payload)
  endif

  " anthropic: every data line carries its own type; the preceding event: is
  " only a hint.  Skip payloads that are not JSON.
  try
    let l:obj = vimpi#json#Decode(l:payload)
  catch
    return []
  endtry
  let a:p.saw += 1
  let l:events = s:AnthropicDispatch(a:p, l:obj)
  let a:p.event = ''
  return l:events
endfunction

" Convert a non-streaming JSON body into events.  Used when a provider ignores
" stream=true, or when curl produced a single JSON error document.
function! s:NonStream(p, body) abort
  let l:events = []
  if vimpi#util#Trim(a:body) ==# ''
    return l:events
  endif
  try
    let l:obj = vimpi#json#Decode(a:body)
  catch
    call add(l:events, {'type': 'error', 'message': 'Invalid JSON response: ' . vimpi#util#Shorten(a:body, 500)})
    return l:events
  endtry
  if type(l:obj) != type({})
    return l:events
  endif
  if has_key(l:obj, 'error')
    let l:err = l:obj.error
    let l:msg = type(l:err) == type({}) ? get(l:err, 'message', vimpi#json#Encode(l:err)) : s:AsText(l:err)
    call add(l:events, {'type': 'error', 'message': l:msg})
    return l:events
  endif
  if a:p.api ==# 'anthropic'
    if has_key(l:obj, 'usage') && type(l:obj.usage) == type({})
      let a:p.usage = l:obj.usage
    endif
    let l:content = get(l:obj, 'content', [])
    if type(l:content) == type([])
      let l:ti = 0
      for l:block in l:content
        if type(l:block) != type({})
          continue
        endif
        let l:btype = get(l:block, 'type', '')
        if l:btype ==# 'text'
          call add(l:events, s:TextEvent(get(l:block, 'text', '')))
        elseif l:btype ==# 'tool_use'
          call add(l:events, {'type': 'tool', 'index': l:ti, 'id': get(l:block, 'id', ''), 'name': get(l:block, 'name', '')})
          let l:input = get(l:block, 'input', {})
          call add(l:events, {'type': 'tool_args', 'index': l:ti, 'text': vimpi#json#Encode(l:input)})
          let l:ti += 1
        endif
      endfor
    endif
    let a:p.reason = get(l:obj, 'stop_reason', 'stop')
  else
    if has_key(l:obj, 'usage') && type(l:obj.usage) == type({})
      let a:p.usage = l:obj.usage
    endif
    let l:choices = get(l:obj, 'choices', [])
    if type(l:choices) == type([]) && !empty(l:choices)
      let l:choice = l:choices[0]
      let l:msg = get(l:choice, 'message', {})
      if type(l:msg) == type({})
        let l:text = get(l:msg, 'content', '')
        if type(l:text) == type('') && l:text !=# ''
          call add(l:events, s:TextEvent(l:text))
        endif
        let l:calls = get(l:msg, 'tool_calls', [])
        let l:ti = 0
        if type(l:calls) == type([])
          for l:call in l:calls
            let l:fn = get(l:call, 'function', {})
            call add(l:events, {
                  \ 'type': 'tool',
                  \ 'index': l:ti,
                  \ 'id': get(l:call, 'id', 'call_' . l:ti),
                  \ 'name': get(l:fn, 'name', ''),
                  \ })
            call add(l:events, {'type': 'tool_args', 'index': l:ti, 'text': get(l:fn, 'arguments', '{}')})
            let l:ti += 1
          endfor
        endif
      endif
      let a:p.reason = get(l:choice, 'finish_reason', 'stop')
    endif
  endif
  return l:events
endfunction

" Finish a response.  Handles: JSON error bodies, providers that ignored
" streaming, and streams that ended without a [DONE]/message_stop marker.
function! vimpi#providers#Finalize(p, body, http_code) abort
  let l:events = []
  let l:trimmed = vimpi#util#Trim(a:body)
  if a:p.saw == 0 && l:trimmed !=# ''
    let l:events = s:NonStream(a:p, l:trimmed)
  elseif a:p.saw == 0 && l:trimmed ==# '' && a:http_code >= 400
    call add(l:events, {'type': 'error', 'message': 'HTTP ' . a:http_code . ' with an empty response'})
  endif
  if a:http_code >= 400 && empty(filter(copy(l:events), 'v:val.type ==# "error"'))
    call add(l:events, {'type': 'error', 'message': 'HTTP ' . a:http_code . ': ' . vimpi#util#Shorten(l:trimmed, 800)})
  endif
  if empty(filter(copy(l:events), 'v:val.type ==# "error"')) && !a:p.done_sent
    let a:p.done_sent = 1
    call add(l:events, {'type': 'done', 'reason': a:p.reason ==# '' ? 'stop' : a:p.reason})
  endif
  return l:events
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
