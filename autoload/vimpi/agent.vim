" vimpi/agent.vim - the conversation loop: request, stream, tools, repeat.
"
" State lives in g:vimpi so the UI, commands and tests can inspect it.  The
" loop mirrors pi: append the user message, request a streaming completion,
" render text as it arrives, execute any tool calls (asking first for mutating
" tools), append tool results, and request again until the model stops calling
" tools or the round limit is reached.

let s:save_cpo = &cpo
set cpo&vim

if !exists('g:vimpi')
  let g:vimpi = {}
endif

function! s:ResetStream() abort
  let g:vimpi.stream = {
        \ 'text': '',
        \ 'calls': {},
        \ 'order': [],
        \ 'reason': '',
        \ 'usage': {},
        \ 'error': '',
        \ 'parser': {},
        \ }
endfunction

function! s:ResetTools() abort
  let g:vimpi.tool_queue = []
  let g:vimpi.tool_pos = 0
endfunction

function! vimpi#agent#Init(cwd) abort
  let l:cwd = vimpi#util#NormalizeDir(a:cwd)
  let g:vimpi.cwd = l:cwd
  let g:vimpi.cfg = vimpi#config#Load(l:cwd)
  let g:vimpi.busy = 0
  let g:vimpi.aborted = 0
  let g:vimpi.round = 0
  let g:vimpi.last_error = ''
  let g:vimpi.last_user_text = ''
  let g:vimpi.ui_ready = get(g:vimpi, 'ui_ready', 0)
  let g:vimpi.session = {}
  let g:vimpi.stats = {'requests': 0, 'tool_calls': 0}

  let l:session = {}
  if g:vimpi.cfg.resume
    let l:r = vimpi#session#Latest(l:cwd)
    if l:r.ok
      let l:session = l:r.session
    endif
  endif
  if empty(l:session)
    let l:session = vimpi#session#New(l:cwd, g:vimpi.cfg.model)
  endif
  let g:vimpi.session = l:session
  call s:ResetStream()
  call s:ResetTools()
  return g:vimpi
endfunction

function! vimpi#agent#UseSession(session, cfg) abort
  let g:vimpi.session = a:session
  if !empty(a:cfg)
    let g:vimpi.cfg = a:cfg
  endif
  let g:vimpi.busy = 0
  let g:vimpi.aborted = 0
  let g:vimpi.round = 0
  let g:vimpi.last_error = ''
  call s:ResetStream()
  call s:ResetTools()
  return g:vimpi
endfunction

function! vimpi#agent#NewSession() abort
  let g:vimpi.session = vimpi#session#New(g:vimpi.cwd, g:vimpi.cfg.model)
  let g:vimpi.busy = 0
  let g:vimpi.stats = {'requests': 0, 'tool_calls': 0}
  call s:ResetStream()
  call s:ResetTools()
  return g:vimpi.session
endfunction

function! vimpi#agent#Config() abort
  return g:vimpi.cfg
endfunction

function! vimpi#agent#Session() abort
  return g:vimpi.session
endfunction

function! vimpi#agent#Busy() abort
  return get(g:vimpi, 'busy', 0)
endfunction

function! vimpi#agent#Save() abort
  if !empty(get(g:vimpi, 'session', {}))
    let g:vimpi.session.model = g:vimpi.cfg.model
    let l:r = vimpi#session#Save(g:vimpi.session)
    if !l:r.ok
      call vimpi#util#EchoError(l:r.error)
    endif
  endif
endfunction

" ---------------------------------------------------------------------------
" UI bridge (soft dependency: works headless for tests)
" ---------------------------------------------------------------------------

function! s:Ui(name, args) abort
  if !get(g:vimpi, 'ui_ready', 0)
    return 0
  endif
  try
    return call(function('vimpi#ui#' . a:name), a:args)
  catch
    call vimpi#util#EchoError('ui.' . a:name . ': ' . v:exception)
    return 0
  endtry
endfunction

" ---------------------------------------------------------------------------
" sending
" ---------------------------------------------------------------------------

function! vimpi#agent#Send(text) abort
  let l:text = a:text
  if vimpi#util#Trim(l:text) ==# ''
    return 0
  endif
  if get(g:vimpi, 'busy', 0)
    call vimpi#util#EchoError('still working; use :PiAbort to stop')
    return 0
  endif
  if empty(get(g:vimpi, 'session', {}))
    call vimpi#agent#Init(getcwd())
  endif

  call vimpi#session#AddUser(g:vimpi.session, l:text)
  call vimpi#agent#Save()
  let g:vimpi.last_user_text = l:text
  let g:vimpi.busy = 1
  let g:vimpi.aborted = 0
  let g:vimpi.round = 0
  let g:vimpi.last_error = ''
  call s:ResetTools()
  call s:StartRequest()
  return 1
endfunction

" Re-run the last user turn after an error.
function! vimpi#agent#Retry() abort
  if get(g:vimpi, 'busy', 0)
    call vimpi#util#EchoError('still working')
    return 0
  endif
  let l:msgs = g:vimpi.session.messages
  let l:i = len(l:msgs) - 1
  while l:i >= 0 && get(l:msgs[l:i], 'role', '') !=# 'user'
    let l:i -= 1
  endwhile
  if l:i < 0
    call vimpi#util#EchoError('nothing to retry')
    return 0
  endif
  " Drop the failed assistant/tool tail but keep the user message.
  if l:i < len(l:msgs) - 1
    call remove(l:msgs, l:i + 1, -1)
  endif
  let g:vimpi.last_user_text = get(l:msgs[l:i], 'content', '')
  let g:vimpi.busy = 1
  let g:vimpi.aborted = 0
  let g:vimpi.round = 0
  let g:vimpi.last_error = ''
  call s:ResetTools()
  call s:StartRequest()
  return 1
endfunction

function! s:StartRequest() abort
  let l:cfg = g:vimpi.cfg
  let l:system = vimpi#prompt#System(l:cfg)
  let l:req = vimpi#providers#BuildRequest(l:cfg, g:vimpi.session.messages, {'system': l:system, 'stream': 1})
  if l:req.url ==# ''
    call s:Fail('No base_url configured. Run :PiInit or set provider/base_url in ~/.vimpi/config.json')
    return
  endif
  if l:cfg.api_key ==# '' && l:cfg.provider !=# 'ollama' && l:cfg.provider !=# 'lmstudio'
    call vimpi#util#EchoError('no API key: set api_key or export ' . (l:cfg.api_key_env ==# '' ? 'OPENAI_API_KEY' : l:cfg.api_key_env))
  endif

  call s:ResetStream()
  let g:vimpi.stream.parser = vimpi#providers#NewParser(l:req.api)
  let g:vimpi.stats.requests += 1
  call s:Ui('BeginAssistant', [])
  call s:Ui('Status', [])
  let l:ok = vimpi#http#Start(l:req, function('vimpi#agent#OnLine'), function('vimpi#agent#OnDone'))
  if !l:ok && get(g:vimpi, 'busy', 0)
    " Start() reports failures through OnDone synchronously; nothing else to do.
  endif
endfunction

function! vimpi#agent#OnLine(line) abort
  if empty(get(g:vimpi, 'stream', {}))
    return
  endif
  let l:parser = g:vimpi.stream.parser
  let l:events = vimpi#providers#HandleLine(l:parser, a:line)
  for l:event in l:events
    call s:HandleEvent(l:event)
  endfor
  if !empty(l:parser.usage)
    let g:vimpi.stream.usage = l:parser.usage
  endif
endfunction

function! s:HandleEvent(event) abort
  let l:type = get(a:event, 'type', '')
  if l:type ==# 'text'
    let l:text = get(a:event, 'text', '')
    if l:text !=# ''
      let g:vimpi.stream.text .= l:text
      call s:Ui('StreamText', [l:text])
    endif
  elseif l:type ==# 'tool'
    let l:idx = get(a:event, 'index', 0)
    if !has_key(g:vimpi.stream.calls, l:idx)
      let g:vimpi.stream.calls[l:idx] = {'index': l:idx, 'id': '', 'name': '', 'args': ''}
      call add(g:vimpi.stream.order, l:idx)
    endif
    let l:call = g:vimpi.stream.calls[l:idx]
    if get(a:event, 'id', '') !=# ''
      let l:call.id = a:event.id
    endif
    if get(a:event, 'name', '') !=# ''
      let l:call.name = a:event.name
    endif
  elseif l:type ==# 'tool_args'
    let l:idx = get(a:event, 'index', 0)
    if !has_key(g:vimpi.stream.calls, l:idx)
      let g:vimpi.stream.calls[l:idx] = {'index': l:idx, 'id': '', 'name': '', 'args': ''}
      call add(g:vimpi.stream.order, l:idx)
    endif
    let g:vimpi.stream.calls[l:idx].args .= get(a:event, 'text', '')
  elseif l:type ==# 'error'
    let g:vimpi.stream.error = get(a:event, 'message', 'unknown error')
  elseif l:type ==# 'done'
    let g:vimpi.stream.reason = get(a:event, 'reason', 'stop')
  endif
endfunction

function! vimpi#agent#OnDone(result) abort
  if empty(get(g:vimpi, 'stream', {}))
    return
  endif
  let l:parser = g:vimpi.stream.parser
  let l:events = vimpi#providers#Finalize(l:parser, get(a:result, 'body', ''), get(a:result, 'code', 0))
  for l:event in l:events
    call s:HandleEvent(l:event)
  endfor
  if !empty(l:parser.usage)
    let g:vimpi.stream.usage = l:parser.usage
  endif

  if get(a:result, 'aborted', 0) || get(g:vimpi, 'aborted', 0)
    call s:Fail('aborted', 1)
    return
  endif
  if get(a:result, 'stderr', '') !=# '' && get(a:result, 'code', 0) == 0
    call s:Fail('request failed: ' . vimpi#util#Trim(a:result.stderr))
    return
  endif
  if get(a:result, 'code', 0) >= 400 && g:vimpi.stream.error ==# ''
    let g:vimpi.stream.error = 'HTTP ' . a:result.code
  endif
  if g:vimpi.stream.error !=# ''
    call s:Fail(g:vimpi.stream.error)
    return
  endif
  if l:parser.done_sent == 0
    call s:Fail('stream ended without a completion marker')
    return
  endif

  call s:FinishAssistant()
endfunction

function! s:FinishAssistant() abort
  let l:text = g:vimpi.stream.text
  let l:calls = []
  for l:idx in g:vimpi.stream.order
    let l:call = g:vimpi.stream.calls[l:idx]
    if l:call.name ==# ''
      continue
    endif
    let l:id = l:call.id ==# '' ? 'call_' . len(l:calls) : l:call.id
    let l:args = vimpi#util#Trim(l:call.args)
    if l:args ==# ''
      let l:args = '{}'
    endif
    call add(l:calls, {
          \ 'id': l:id,
          \ 'type': 'function',
          \ 'function': {'name': l:call.name, 'arguments': l:args},
          \ })
  endfor

  if l:text ==# '' && empty(l:calls)
    call s:Fail('the model returned an empty response')
    return
  endif

  call vimpi#session#AddAssistant(g:vimpi.session, l:text, l:calls)
  call vimpi#agent#Save()
  call s:Ui('EndAssistant', [g:vimpi.stream.reason, g:vimpi.stream.usage])

  if g:vimpi.stream.reason ==# 'length'
    call s:Ui('Notice', ['output truncated by max_tokens; continue or raise max_tokens'])
  endif

  if empty(l:calls)
    let g:vimpi.busy = 0
    let g:vimpi.round = 0
    call s:ResetStream()
    call s:Ui('EndTurn', [])
    return
  endif

  if g:vimpi.round >= g:vimpi.cfg.max_tool_rounds
    call s:Fail('stopped after ' . g:vimpi.round . ' tool rounds (max_tool_rounds=' . g:vimpi.cfg.max_tool_rounds . ')')
    return
  endif

  let g:vimpi.tool_queue = l:calls
  let g:vimpi.tool_pos = 0
  call s:ExecuteNextTool()
endfunction

" ---------------------------------------------------------------------------
" tool execution
" ---------------------------------------------------------------------------

function! s:NeedsApproval(name) abort
  let l:cfg = g:vimpi.cfg
  if get(l:cfg, 'auto_approve_all', 0)
    return 0
  endif
  if index(l:cfg.auto_approve, a:name) >= 0
    return 0
  endif
  " Read-only tools never need approval.
  if a:name ==# 'read' || a:name ==# 'ls' || a:name ==# 'grep' || a:name ==# 'find'
    return 0
  endif
  return 1
endfunction

function! s:Approve(name, summary) abort
  if !s:NeedsApproval(a:name)
    return 'yes'
  endif
  let l:choice = s:Ui('Approve', [a:name, a:summary])
  if l:choice ==# 'all'
    let g:vimpi.cfg.auto_approve_all = 1
    return 'yes'
  endif
  return l:choice ==# 'yes' ? 'yes' : 'no'
endfunction

function! s:ExecuteNextTool() abort
  if get(g:vimpi, 'aborted', 0)
    call s:Fail('aborted', 1)
    return
  endif
  if g:vimpi.tool_pos >= len(g:vimpi.tool_queue)
    let g:vimpi.round += 1
    call s:ResetTools()
    call s:Ui('Status', [])
    call s:StartRequest()
    return
  endif

  let l:call = g:vimpi.tool_queue[g:vimpi.tool_pos]
  let l:name = get(l:call.function, 'name', '')
  let l:args_text = get(l:call.function, 'arguments', '{}')
  let l:args = {}
  try
    let l:decoded = vimpi#json#Decode(l:args_text)
    if type(l:decoded) == type({})
      let l:args = l:decoded
    else
      throw 'arguments must be a JSON object'
    endif
  catch
    let l:output = 'Error: invalid JSON arguments for ' . l:name . ': ' . v:exception
    call s:Ui('ToolResult', [l:name, l:output, 0, {}])
    call vimpi#session#AddToolResult(g:vimpi.session, l:call.id, l:name, l:output)
    call vimpi#agent#Save()
    let g:vimpi.tool_pos += 1
    call s:ExecuteNextTool()
    return
  endtry

  let l:summary = vimpi#tools#Summary(l:name, l:args)
  call s:Ui('ToolStart', [l:name, l:summary, l:args_text])
  let l:approval = s:Approve(l:name, l:summary)
  if l:approval !=# 'yes'
    let l:output = 'Tool call denied by user.'
    let g:vimpi.stats.tool_calls += 1
    call s:Ui('ToolResult', [l:name, l:output, 0, {}])
    call vimpi#session#AddToolResult(g:vimpi.session, l:call.id, l:name, l:output)
    call vimpi#agent#Save()
    let g:vimpi.tool_pos += 1
    call s:ExecuteNextTool()
    return
  endif

  let l:result = vimpi#tools#Run(l:name, l:args, g:vimpi.cfg)
  let g:vimpi.stats.tool_calls += 1
  call s:Ui('ToolResult', [l:name, get(l:result, 'output', ''), get(l:result, 'ok', 0), get(l:result, 'details', {})])
  call vimpi#session#AddToolResult(g:vimpi.session, l:call.id, l:name, get(l:result, 'output', ''))
  call vimpi#agent#Save()
  let g:vimpi.tool_pos += 1
  call s:ExecuteNextTool()
endfunction

" ---------------------------------------------------------------------------
" failure / abort
" ---------------------------------------------------------------------------

function! s:Fail(message, ...) abort
  let l:aborted = a:0 ? a:1 : 0
  let g:vimpi.last_error = a:message
  let g:vimpi.busy = 0
  let g:vimpi.round = 0
  call s:ResetTools()
  if l:aborted
    call s:Ui('Notice', ['aborted'])
  else
    call s:Ui('Error', [a:message])
    call vimpi#util#EchoError(a:message)
  endif
  call s:ResetStream()
  call s:Ui('EndTurn', [])
endfunction

function! vimpi#agent#Abort() abort
  if !get(g:vimpi, 'busy', 0)
    return 0
  endif
  let g:vimpi.aborted = 1
  call vimpi#http#Abort()
  call s:Ui('Notice', ['aborting...'])
  return 1
endfunction

function! vimpi#agent#SetModel(model) abort
  if a:model ==# ''
    return g:vimpi.cfg.model
  endif
  let g:vimpi.cfg.model = a:model
  let g:vimpi.session.model = a:model
  call vimpi#agent#Save()
  return g:vimpi.cfg.model
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
