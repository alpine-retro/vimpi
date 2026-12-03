" vimpi/ui.vim - a small REPL inside one Vim buffer.
"
" Layout:
"   ❯ user message
"
"   ⏺ assistant text, streamed in place
"     ⚙ bash ls -la
"     │ command output
"
"   ❯ <cursor here>
"
" The buffer is nomodifiable while a request runs, so appends from the timer
" are safe.  A timer never switches windows except for the approval prompt,
" which is user interaction by definition.

let s:save_cpo = &cpo
set cpo&vim

let s:buf = -1
let s:input_line = 0
let s:stream_line = 0
let s:assistant_open = 0
let s:history = []
let s:hist_idx = 0
let s:last_tool_output = ''
let s:last_tool_name = ''
let s:sessions_buf = -1
let s:hidden_dirty = 0

function! s:G() abort
  if &encoding ==? 'utf-8'
    return {'user': '❯', 'assistant': '⏺', 'tool': '⚙', 'out': '│', 'err': '✖', 'note': '·', 'rule': '─'}
  endif
  return {'user': '>', 'assistant': '*', 'tool': '$', 'out': '|', 'err': 'x', 'note': '-', 'rule': '-'}
endfunction

function! s:Blank() abort
  if s:buf == -1 || !bufexists(s:buf)
    return 1
  endif
  return getbufline(s:buf, 1) ==# ['']
endfunction

" ---------------------------------------------------------------------------
" buffer primitives that work when the chat buffer is not current
" ---------------------------------------------------------------------------

function! s:LineCount() abort
  if s:buf == -1
    return 0
  endif
  if bufnr('%') == s:buf
    return line('$')
  endif
  if exists('*getbufinfo')
    let l:info = getbufinfo(s:buf)
    return empty(l:info) ? 0 : len(l:info[0].lines)
  endif
  let l:win = bufwinnr(s:buf)
  if l:win > 0
    return len(getbufline(s:buf, 1, '$'))
  endif
  return 0
endfunction

function! s:GetLine(lnum) abort
  if s:buf == -1
    return ''
  endif
  if bufnr('%') == s:buf
    return getline(a:lnum)
  endif
  let l:lines = getbufline(s:buf, a:lnum)
  return empty(l:lines) ? '' : l:lines[0]
endfunction

function! s:SetLine(lnum, text) abort
  if s:buf == -1
    return 0
  endif
  if bufnr('%') == s:buf
    let l:m = &l:modifiable
    if !l:m
      setlocal modifiable
    endif
    try
      call setline(a:lnum, a:text)
    finally
      if !l:m
        setlocal nomodifiable
      endif
    endtry
    return 1
  endif
  if exists('*setbufline')
    let l:m = getbufvar(s:buf, '&modifiable')
    if !l:m
      call setbufvar(s:buf, '&modifiable', 1)
    endif
    call setbufline(s:buf, a:lnum, a:text)
    if !l:m
      call setbufvar(s:buf, '&modifiable', 0)
    endif
    return 1
  endif
  return s:WithBuf('s:SetLineFallback', [a:lnum, a:text])
endfunction

function! s:Append(lines) abort
  if s:buf == -1
    return 0
  endif
  if bufnr('%') == s:buf
    let l:m = &l:modifiable
    if !l:m
      setlocal modifiable
    endif
    try
      call append(line('$'), a:lines)
    finally
      if !l:m
        setlocal nomodifiable
      endif
    endtry
    return 1
  endif
  if exists('*appendbufline')
    let l:m = getbufvar(s:buf, '&modifiable')
    if !l:m
      call setbufvar(s:buf, '&modifiable', 1)
    endif
    call appendbufline(s:buf, '$', a:lines)
    if !l:m
      call setbufvar(s:buf, '&modifiable', 0)
    endif
    return 1
  endif
  return s:WithBuf('s:AppendFallback', [a:lines])
endfunction

function! s:DeleteAll() abort
  if s:buf == -1
    return
  endif
  if bufnr('%') == s:buf
    let l:m = &l:modifiable
    if !l:m
      setlocal modifiable
    endif
    silent! %delete _
    if !l:m
      setlocal nomodifiable
    endif
    call setline(1, '')
  elseif exists('*deletebufline')
    if !getbufvar(s:buf, '&modifiable')
      call setbufvar(s:buf, '&modifiable', 1)
      call deletebufline(s:buf, 1, '$')
      call setbufvar(s:buf, '&modifiable', 0)
    else
      call deletebufline(s:buf, 1, '$')
      call appendbufline(s:buf, 1, '')
    endif
  else
    let s:hidden_dirty = 1
  endif
endfunction

function! s:Modifiable(on) abort
  if s:buf == -1
    return
  endif
  if bufnr('%') == s:buf
    let &l:modifiable = a:on
  elseif exists('*setbufvar')
    call setbufvar(s:buf, '&modifiable', a:on)
  endif
endfunction

function! s:Scroll() abort
  if s:buf == -1 || bufnr('%') != s:buf
    return
  endif
  if line('.') >= line('$') - 4
    silent! call cursor(line('$'), 1)
  endif
endfunction

" Vim 7.4 lacks appendbufline()/setbufline().  When the chat buffer is visible
" in another window we can still update it by hopping over, as long as the user
" is not in Insert mode somewhere else.
function! s:WithBuf(cmd, args) abort
  let l:win = bufwinnr(s:buf)
  if l:win < 0 || mode() =~# '^[iR]'
    let s:hidden_dirty = 1
    return 0
  endif
  let l:cur = winnr()
  execute l:win . 'wincmd w'
  try
    call call(a:cmd, a:args)
  finally
    execute l:cur . 'wincmd w'
  endtry
  return 1
endfunction

function! s:AppendFallback(lines) abort
  let l:m = &l:modifiable
  if !l:m
    setlocal modifiable
  endif
  try
    call append(line('$'), a:lines)
  finally
    if !l:m
      setlocal nomodifiable
    endif
  endtry
endfunction

function! s:SetLineFallback(lnum, text) abort
  let l:m = &l:modifiable
  if !l:m
    setlocal modifiable
  endif
  try
    call setline(a:lnum, a:text)
  finally
    if !l:m
      setlocal nomodifiable
    endif
  endtry
endfunction

" ---------------------------------------------------------------------------
" open / close / focus
" ---------------------------------------------------------------------------

function! vimpi#ui#ChatBuf() abort
  return s:buf
endfunction

function! s:SetupBuffer() abort
  setlocal buftype=nofile
  setlocal bufhidden=hide
  setlocal noswapfile
  setlocal nobuflisted
  setlocal filetype=vimpi
  setlocal nonumber
  setlocal norelativenumber
  setlocal wrap
  setlocal linebreak
  setlocal nolist
  setlocal nospell
  setlocal foldcolumn=0
  if exists('+signcolumn')
    setlocal signcolumn=no
  endif
  setlocal colorcolumn=
  setlocal statusline=%{vimpi#ui#Statusline()}
  setlocal nocursorline
  let &l:undolevels = -1
endfunction

function! s:Mappings() abort
  nnoremap <buffer> <silent> <CR> :call vimpi#ui#FocusInput()<CR>
  nnoremap <buffer> <silent> <C-c> :call vimpi#agent#Abort()<CR>
  inoremap <buffer> <silent> <CR> <C-o>:call vimpi#ui#Submit()<CR>
  inoremap <buffer> <silent> <C-j> <C-v><C-j>
  inoremap <buffer> <silent> <C-c> <C-o>:call vimpi#agent#Abort()<CR>
  inoremap <buffer> <silent> <C-p> <C-o>:call vimpi#ui#History(-1)<CR>
  inoremap <buffer> <silent> <C-n> <C-o>:call vimpi#ui#History(1)<CR>
endfunction

function! vimpi#ui#Open() abort
  if s:buf != -1 && bufexists(s:buf) && bufwinnr(s:buf) > 0
    call vimpi#ui#Focus()
    return
  endif

  if s:buf == -1 || !bufexists(s:buf)
    execute 'tabnew'
    let s:buf = bufnr('%')
    call s:SetupBuffer()
    call s:Mappings()
    silent! file vimpi-chat
  else
    execute 'tabnew'
    execute 'buffer ' . s:buf
  endif

  let l:reinit = empty(get(g:vimpi, 'session', {})) || (get(g:vimpi, 'cwd', '') !=# vimpi#util#NormalizeDir(getcwd()) && !get(g:vimpi, 'busy', 0))
  if l:reinit
    call vimpi#agent#Init(getcwd())
  endif
  let g:vimpi.ui_ready = 1
  if l:reinit || s:hidden_dirty || s:Blank()
    call vimpi#ui#RenderHistory()
  else
    call vimpi#ui#EnsurePrompt()
  endif
  call vimpi#ui#FocusInput()
  redraw
endfunction

function! vimpi#ui#Close() abort
  if s:buf == -1
    return
  endif
  let l:win = bufwinnr(s:buf)
  if l:win > 0
    execute l:win . 'wincmd w'
    if winnr('$') == 1 && tabpagenr('$') > 1
      tabclose
    else
      close
    endif
  endif
endfunction

function! vimpi#ui#Toggle(...) abort
  let l:text = a:0 ? a:1 : ''
  if s:buf != -1 && bufwinnr(s:buf) > 0 && l:text ==# ''
    call vimpi#ui#Close()
    return
  endif
  call vimpi#ui#Open()
  if l:text !=# ''
    call vimpi#ui#Ask(l:text)
  endif
endfunction

function! vimpi#ui#Focus() abort
  if s:buf == -1 || !bufexists(s:buf)
    return 0
  endif
  let l:tab = 0
  let l:tabs = tabpagenr('$')
  let l:i = 1
  while l:i <= l:tabs
    if index(tabpagebuflist(l:i), s:buf) >= 0
      let l:tab = l:i
      break
    endif
    let l:i += 1
  endwhile
  if l:tab == 0
    call vimpi#ui#Open()
    return 1
  endif
  if tabpagenr() != l:tab
    execute 'tabnext ' . l:tab
  endif
  let l:win = bufwinnr(s:buf)
  if l:win > 0
    execute l:win . 'wincmd w'
  endif
  return 1
endfunction

function! vimpi#ui#FocusInput() abort
  if s:input_line > 0 && s:input_line <= line('$')
    call cursor(s:input_line, col([s:input_line, '$']))
    startinsert!
  endif
endfunction

" ---------------------------------------------------------------------------
" transcript rendering
" ---------------------------------------------------------------------------

function! s:Header() abort
  let l:g = s:G()
  let l:cfg = get(g:vimpi, 'cfg', {})
  let l:title = 'vimpi  ·  ' . get(l:cfg, 'model', '?') . '  ·  ' . get(g:vimpi, 'cwd', getcwd())
  let l:width = winwidth(0) > 20 ? winwidth(0) - 1 : 60
  let l:rule = repeat(l:g.rule, l:width)
  if s:LineCount() == 1 && s:GetLine(1) ==# ''
    call s:SetLine(1, l:title)
    call s:Append(['Press <CR> to send, <C-j> for a newline, /help for commands.', l:rule, ''])
  else
    call s:Append([l:title, 'Press <CR> to send, <C-j> for a newline, /help for commands.', l:rule, ''])
  endif
endfunction

function! vimpi#ui#RenderHistory() abort
  if s:buf == -1
    return
  endif
  call s:DeleteAll()
  let s:input_line = 0
  let s:stream_line = 0
  call s:Header()
  let l:session = get(g:vimpi, 'session', {})
  let l:msgs = get(l:session, 'messages', [])
  let l:names = {}
  for l:msg in l:msgs
    if get(l:msg, 'role', '') ==# 'assistant'
      for l:call in get(l:msg, 'tool_calls', [])
        let l:names[get(l:call, 'id', '')] = get(get(l:call, 'function', {}), 'name', '?')
      endfor
    endif
  endfor
  for l:msg in l:msgs
    let l:role = get(l:msg, 'role', '')
    if l:role ==# 'user'
      call s:RenderUser(get(l:msg, 'content', ''))
    elseif l:role ==# 'assistant'
      call s:RenderAssistant(get(l:msg, 'content', ''), get(l:msg, 'tool_calls', []))
    elseif l:role ==# 'tool'
      let l:name = get(l:msg, 'name', get(l:names, get(l:msg, 'tool_call_id', ''), 'tool'))
      call s:RenderToolResult(l:name, get(l:msg, 'content', ''), 1, {})
    endif
  endfor
  let s:hidden_dirty = 0
  call vimpi#ui#ShowPrompt()
endfunction

function! s:RenderUser(text) abort
  let l:g = s:G()
  let l:lines = split(a:text, "\n", 1)
  let l:out = []
  if empty(l:lines)
    let l:lines = ['']
  endif
  call add(l:out, l:g.user . ' ' . l:lines[0])
  let l:i = 1
  while l:i < len(l:lines)
    call add(l:out, '  ' . l:lines[l:i])
    let l:i += 1
  endwhile
  call add(l:out, '')
  call s:Append(l:out)
endfunction

function! s:RenderAssistant(text, calls) abort
  let l:g = s:G()
  if a:text !=# '' || empty(a:calls)
    let l:lines = split(a:text, "\n", 1)
    if empty(l:lines)
      let l:lines = ['']
    endif
    call add(l:lines, '')
    call l:lines[0] = l:g.assistant . ' ' . l:lines[0]
    call s:Append(l:lines)
  endif
  for l:call in a:calls
    let l:fn = get(l:call, 'function', {})
    let l:name = get(l:fn, 'name', '?')
    let l:args = {}
    try
      let l:args = vimpi#json#Decode(get(l:fn, 'arguments', '{}'))
    catch
    endtry
    if type(l:args) != type({})
      let l:args = {}
    endif
    call s:Append(['  ' . l:g.tool . ' ' . l:name . ' ' . vimpi#util#Shorten(vimpi#tools#Summary(l:name, l:args), 100)])
  endfor
endfunction

function! s:RenderToolResult(name, output, ok, details) abort
  let l:g = s:G()
  let l:limit = get(get(g:vimpi, 'cfg', {}), 'show_tool_output_lines', 16)
  let l:lines = split(a:output, "\n", 1)
  if !empty(l:lines) && l:lines[-1] ==# ''
    call remove(l:lines, -1)
  endif
  let l:total = len(l:lines)
  let l:shown = l:lines
  if l:total > l:limit
    let l:shown = l:lines[0 : l:limit - 1]
  endif
  let l:out = []
  for l:line in l:shown
    call add(l:out, '  ' . l:g.out . ' ' . l:line)
  endfor
  if l:total > l:limit
    call add(l:out, '  ' . l:g.note . ' … ' . (l:total - l:limit) . ' more lines (:PiToolOutput)')
  endif
  if empty(l:out)
    call add(l:out, '  ' . l:g.out . ' (no output)')
  endif
  call add(l:out, '')
  call s:Append(l:out)
  let s:last_tool_output = a:output
  let s:last_tool_name = a:name
endfunction

function! vimpi#ui#ShowPrompt() abort
  if s:buf == -1
    return
  endif
  let l:g = s:G()
  call s:Append([l:g.user . ' '])
  let s:input_line = s:LineCount()
  let s:hist_idx = len(s:history)
  call s:Modifiable(1)
  call s:Scroll()
  call vimpi#ui#FocusInput()
endfunction

" Reuse an existing prompt line after the chat tab was hidden, instead of
" stacking a second prompt on top of it.
function! vimpi#ui#EnsurePrompt() abort
  let l:g = s:G()
  let l:last = s:GetLine(s:LineCount())
  if l:last ==# l:g.user . ' ' || strpart(l:last, 0, strlen(l:g.user) + 1) ==# l:g.user . ' '
    let s:input_line = s:LineCount()
    let s:hist_idx = len(s:history)
    call s:Modifiable(1)
    call vimpi#ui#FocusInput()
  else
    call vimpi#ui#ShowPrompt()
  endif
endfunction

" ---------------------------------------------------------------------------
" agent callbacks
" ---------------------------------------------------------------------------

function! vimpi#ui#BeginAssistant() abort
  let l:g = s:G()
  call s:Modifiable(1)
  call s:Append([l:g.assistant . ' '])
  let s:stream_line = s:LineCount()
  let s:assistant_open = 1
  call s:Scroll()
endfunction

function! vimpi#ui#StreamText(text) abort
  if !s:assistant_open || s:stream_line <= 0
    return
  endif
  let l:parts = split(a:text, "\n", 1)
  call s:SetLine(s:stream_line, s:GetLine(s:stream_line) . l:parts[0])
  let l:i = 1
  while l:i < len(l:parts)
    call s:Append([l:parts[l:i]])
    let l:i += 1
  endwhile
  let s:stream_line = s:LineCount()
  call s:Scroll()
endfunction

function! vimpi#ui#EndAssistant(reason, usage) abort
  if !s:assistant_open
    return
  endif
  let s:assistant_open = 0
  let s:stream_line = 0
  call s:Append([''])
  call s:Scroll()
endfunction

function! vimpi#ui#ToolStart(name, summary, args) abort
  let l:g = s:G()
  call s:Modifiable(1)
  call s:Append(['  ' . l:g.tool . ' ' . a:name . ' ' . vimpi#util#Shorten(a:summary, 100)])
  call s:Scroll()
endfunction

function! vimpi#ui#ToolResult(name, output, ok, details) abort
  call s:RenderToolResult(a:name, a:output, a:ok, a:details)
  call s:Scroll()
endfunction

function! vimpi#ui#Notice(text) abort
  let l:g = s:G()
  call s:Append(['  ' . l:g.note . ' ' . a:text])
  call s:Scroll()
endfunction

function! vimpi#ui#Error(text) abort
  let l:g = s:G()
  let l:lines = split(a:text, "\n", 1)
  let l:out = []
  if empty(l:lines)
    let l:lines = ['']
  endif
  call add(l:out, l:g.err . ' ' . l:lines[0])
  let l:i = 1
  while l:i < len(l:lines)
    call add(l:out, '  ' . l:lines[l:i])
    let l:i += 1
  endwhile
  call add(l:out, '')
  call s:Append(l:out)
  call s:Modifiable(1)
  call s:Scroll()
endfunction

function! vimpi#ui#EndTurn() abort
  call s:Modifiable(1)
  let s:assistant_open = 0
  if s:GetLine(s:LineCount()) !=# ''
    call s:Append([''])
  endif
  let l:g = s:G()
  call s:Append([l:g.user . ' '])
  let s:input_line = s:LineCount()
  let s:hist_idx = len(s:history)
  call s:Modifiable(1)
  call s:Scroll()
  if bufnr('%') == s:buf
    call vimpi#ui#FocusInput()
  else
    call vimpi#util#Echo('ready')
  endif
  redrawstatus
endfunction

function! vimpi#ui#Status() abort
  redrawstatus
endfunction

function! vimpi#ui#Statusline() abort
  let l:cfg = get(g:vimpi, 'cfg', {})
  let l:model = substitute(get(l:cfg, 'model', '?'), '%', '%%', 'g')
  let l:state = get(g:vimpi, 'busy', 0) ? ' ⋯ ' : (get(g:vimpi, 'last_error', '') !=# '' ? ' ! ' : '   ')
  return ' pi ' . l:model . l:state . get(l:cfg, 'provider', '')
endfunction

" ---------------------------------------------------------------------------
" input handling
" ---------------------------------------------------------------------------

function! s:InputText() abort
  if s:input_line <= 0
    return ''
  endif
  let l:lines = getline(s:input_line, '$')
  if empty(l:lines)
    return ''
  endif
  let l:g = s:G()
  let l:first = l:lines[0]
  if strpart(l:first, 0, strlen(l:g.user) + 1) ==# l:g.user . ' '
    let l:first = strpart(l:first, strlen(l:g.user) + 1)
  endif
  let l:lines[0] = l:first
  return join(l:lines, "\n")
endfunction

function! s:ClearInput() abort
  if s:input_line <= 0
    return
  endif
  let l:m = &l:modifiable
  setlocal modifiable
  silent! execute s:input_line . ',$delete _'
  let &l:modifiable = l:m
  let s:input_line = 0
endfunction

function! vimpi#ui#Submit() abort
  if get(g:vimpi, 'busy', 0)
    call vimpi#util#EchoError('still working; <C-c> or :PiAbort to stop')
    return
  endif
  if s:input_line <= 0
    return
  endif
  let l:text = vimpi#ui#InputText()
  if vimpi#util#Trim(l:text) ==# ''
    return
  endif
  call s:ClearInput()
  if l:text =~# '^/\S'
    call s:Slash(l:text)
    return
  endif

  call add(s:history, l:text)
  let s:hist_idx = len(s:history)
  let s:assistant_open = 0
  call s:RenderUser(l:text)
  call s:Modifiable(0)
  stopinsert
  call vimpi#agent#Send(l:text)
endfunction

function! vimpi#ui#Ask(text) abort
  if get(g:vimpi, 'busy', 0)
    call vimpi#util#EchoError('still working')
    return
  endif
  call vimpi#ui#Focus()
  if s:input_line > 0
    call s:ClearInput()
  endif
  call add(s:history, a:text)
  let s:hist_idx = len(s:history)
  call s:RenderUser(a:text)
  call s:Modifiable(0)
  call vimpi#agent#Send(a:text)
endfunction

function! vimpi#ui#InputText() abort
  return s:InputText()
endfunction

function! s:SetInput(text) abort
  if s:input_line <= 0
    return
  endif
  let l:g = s:G()
  let l:lines = split(a:text, "\n", 1)
  if empty(l:lines)
    let l:lines = ['']
  endif
  let l:out = [l:g.user . ' ' . l:lines[0]]
  let l:i = 1
  while l:i < len(l:lines)
    call add(l:out, l:lines[l:i])
    let l:i += 1
  endwhile
  let l:m = &l:modifiable
  setlocal modifiable
  silent! execute s:input_line . ',$delete _'
  call append(s:input_line - 1, l:out)
  let &l:modifiable = l:m
  call cursor(line('$'), col([line('$'), '$']))
endfunction

function! vimpi#ui#History(dir) abort
  if s:input_line <= 0 || empty(s:history)
    return
  endif
  if s:hist_idx < 0
    let s:hist_idx = 0
  endif
  let s:hist_idx += a:dir
  if s:hist_idx < 0
    let s:hist_idx = 0
  endif
  if s:hist_idx > len(s:history)
    let s:hist_idx = len(s:history)
  endif
  if s:hist_idx == len(s:history)
    call s:SetInput('')
  else
    call s:SetInput(s:history[s:hist_idx])
  endif
  startinsert!
endfunction

" ---------------------------------------------------------------------------
" approval
" ---------------------------------------------------------------------------

function! vimpi#ui#Approve(name, summary) abort
  let l:old_tab = tabpagenr()
  let l:old_win = winnr()
  call vimpi#ui#Focus()
  redraw
  let l:prompt = 'Run ' . a:name . ': ' . vimpi#util#Shorten(a:summary, 60)
  let l:choice = inputlist([
        \ l:prompt,
        \ '1. Allow once',
        \ '2. Deny',
        \ '3. Allow all tools this session',
        \ ])
  if tabpagenr() != l:old_tab
    silent! execute 'tabnext ' . l:old_tab
    silent! execute l:old_win . 'wincmd w'
  endif
  if l:choice == 1
    return 'yes'
  elseif l:choice == 3
    return 'all'
  endif
  return 'no'
endfunction

" ---------------------------------------------------------------------------
" slash commands
" ---------------------------------------------------------------------------

function! s:Slash(text) abort
  let l:parts = split(a:text, '\s\+')
  let l:cmd = tolower(substitute(l:parts[0], '^/', '', ''))
  let l:arg = vimpi#util#Trim(substitute(a:text, '^\S\+\s*', '', ''))
  if l:cmd ==# 'help'
    call s:RenderUser(a:text)
    call vimpi#ui#Notice('commands: /help /new /sessions /model [name] /provider [name] /config /init /tools /yolo /abort /retry /export [path] /cd [dir] /quit')
    call vimpi#ui#ShowPrompt()
  elseif l:cmd ==# 'new' || l:cmd ==# 'clear'
    call vimpi#agent#NewSession()
    call vimpi#ui#RenderHistory()
    call vimpi#util#Echo('new session ' . g:vimpi.session.id)
  elseif l:cmd ==# 'sessions'
    call vimpi#ui#Sessions()
  elseif l:cmd ==# 'model'
    if l:arg ==# ''
      call s:RenderUser(a:text)
      call vimpi#ui#Notice('model: ' . g:vimpi.cfg.model . ' (' . g:vimpi.cfg.provider . ')')
      call vimpi#ui#ShowPrompt()
    else
      call vimpi#agent#SetModel(l:arg)
      call s:RenderUser(a:text)
      call vimpi#ui#Notice('model set to ' . g:vimpi.cfg.model)
      call vimpi#ui#ShowPrompt()
    endif
  elseif l:cmd ==# 'provider'
    call s:RenderUser(a:text)
    if l:arg ==# ''
      call vimpi#ui#Notice('provider: ' . g:vimpi.cfg.provider . ', base_url: ' . g:vimpi.cfg.base_url)
    else
      let l:r = vimpi#config#SetProvider(g:vimpi.cfg, l:arg)
      if !l:r.ok
        call vimpi#ui#Notice(l:r.error)
      else
        call vimpi#ui#Notice('provider set to ' . g:vimpi.cfg.provider . ' (' . g:vimpi.cfg.model . ')')
      endif
    endif
    call vimpi#ui#ShowPrompt()
  elseif l:cmd ==# 'config'
    call vimpi#ui#EditConfig()
  elseif l:cmd ==# 'init'
    call vimpi#ui#InitConfig()
  elseif l:cmd ==# 'tools'
    call s:RenderUser(a:text)
    call vimpi#ui#Notice('tools: ' . join(g:vimpi.cfg.tools, ', '))
    call vimpi#ui#Notice('auto approve: ' . (g:vimpi.cfg.auto_approve_all ? 'all' : (empty(g:vimpi.cfg.auto_approve) ? 'read-only' : join(g:vimpi.cfg.auto_approve, ', '))))
    call vimpi#ui#ShowPrompt()
  elseif l:cmd ==# 'yolo'
    let g:vimpi.cfg.auto_approve_all = !g:vimpi.cfg.auto_approve_all
    call s:RenderUser(a:text)
    call vimpi#ui#Notice('auto approve all: ' . (g:vimpi.cfg.auto_approve_all ? 'on' : 'off'))
    call vimpi#ui#ShowPrompt()
  elseif l:cmd ==# 'abort'
    if !vimpi#agent#Abort()
      call vimpi#ui#Notice('nothing to abort')
      call vimpi#ui#ShowPrompt()
    endif
  elseif l:cmd ==# 'retry'
    if !vimpi#agent#Retry()
      call vimpi#ui#ShowPrompt()
    endif
  elseif l:cmd ==# 'export'
    call vimpi#ui#Export(l:arg)
  elseif l:cmd ==# 'cd'
    if l:arg ==# ''
      call vimpi#ui#Notice('cwd: ' . getcwd())
    else
      try
        execute 'cd ' . fnameescape(expand(l:arg))
        call vimpi#agent#Init(getcwd())
        call vimpi#ui#RenderHistory()
        call vimpi#util#Echo('cwd: ' . getcwd())
      catch
        call vimpi#ui#Notice('cd failed: ' . v:exception)
        call vimpi#ui#ShowPrompt()
      endtry
    endif
  elseif l:cmd ==# 'quit' || l:cmd ==# 'q'
    call vimpi#ui#Close()
  else
    call s:RenderUser(a:text)
    call vimpi#ui#Notice('unknown command: /' . l:cmd . ' (try /help)')
    call vimpi#ui#ShowPrompt()
  endif
endfunction

" ---------------------------------------------------------------------------
" session picker
" ---------------------------------------------------------------------------

function! vimpi#ui#Sessions() abort
  let l:list = vimpi#session#List(get(g:vimpi, 'cwd', getcwd()))
  if empty(l:list)
    call vimpi#ui#Notice('no saved sessions')
    call vimpi#ui#ShowPrompt()
    return
  endif
  let l:lines = ['vimpi sessions — <CR> open, q close', '']
  let l:paths = ['', '']
  for l:s in l:list
    let l:title = l:s.title ==# '' ? '(untitled)' : l:s.title
    call add(l:lines, printf('%-20s  %-28s  %3d msgs  %s', l:s.updated, vimpi#util#Shorten(l:title, 28), l:s.messages, l:s.model))
    call add(l:paths, l:s.path)
  endfor
  execute 'botright new'
  let s:sessions_buf = bufnr('%')
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
  setlocal nonumber norelativenumber nowrap
  setlocal filetype=vimpi
  call setline(1, l:lines)
  let b:vimpi_session_paths = l:paths
  nnoremap <buffer> <silent> <CR> :call vimpi#ui#PickSession()<CR>
  nnoremap <buffer> <silent> q :call vimpi#ui#CloseSessions()<CR>
  call cursor(3, 1)
endfunction

function! vimpi#ui#CloseSessions() abort
  if s:sessions_buf > 0 && bufwinnr(s:sessions_buf) > 0
    execute bufwinnr(s:sessions_buf) . 'wincmd w'
    close
  endif
  call vimpi#ui#Focus()
  if s:input_line <= 0
    call vimpi#ui#ShowPrompt()
  else
    call vimpi#ui#FocusInput()
  endif
endfunction

function! vimpi#ui#PickSession() abort
  let l:paths = get(b:, 'vimpi_session_paths', [])
  let l:line = line('.')
  if l:line > len(l:paths)
    return
  endif
  let l:path = l:paths[l:line - 1]
  if l:path ==# ''
    return
  endif
  let l:r = vimpi#session#Load(l:path)
  if !l:r.ok
    call vimpi#util#EchoError(l:r.error)
    return
  endif
  close
  call vimpi#agent#UseSession(l:r.session, g:vimpi.cfg)
  call vimpi#ui#RenderHistory()
  call vimpi#util#Echo('loaded ' . l:r.session.id)
endfunction

" ---------------------------------------------------------------------------
" config / export
" ---------------------------------------------------------------------------

function! vimpi#ui#EditConfig() abort
  let l:path = vimpi#config#GlobalPath()
  if !filereadable(l:path)
    call vimpi#config#WriteExample(l:path)
  endif
  call vimpi#ui#Close()
  execute 'split ' . fnameescape(l:path)
endfunction

function! vimpi#ui#InitConfig() abort
  let l:path = vimpi#config#GlobalPath()
  if filereadable(l:path)
    call vimpi#ui#Notice('config already exists: ' . l:path)
  else
    call vimpi#config#WriteExample(l:path)
    call vimpi#ui#Notice('wrote ' . l:path)
  endif
  call vimpi#ui#ShowPrompt()
endfunction

function! vimpi#ui#Export(path) abort
  let l:path = a:path
  if l:path ==# ''
    let l:path = get(g:vimpi, 'cwd', getcwd()) . '/vimpi-session.md'
  else
    let l:path = vimpi#util#AbsPath(expand(l:path), get(g:vimpi, 'cwd', getcwd()))
  endif
  let l:text = vimpi#session#Export(g:vimpi.session)
  let l:r = vimpi#util#WriteText(l:path, l:text)
  if l:r.ok
    call vimpi#ui#Notice('exported ' . l:path)
  else
    call vimpi#ui#Notice('export failed: ' . l:r.error)
  endif
  call vimpi#ui#ShowPrompt()
endfunction

function! vimpi#ui#ShowLastToolOutput() abort
  if s:last_tool_output ==# ''
    call vimpi#util#EchoError('no tool output yet')
    return
  endif
  execute 'botright new'
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
  setlocal filetype=
  call setline(1, split(s:last_tool_output, "\n", 1))
  1
  call vimpi#util#Echo('last tool: ' . s:last_tool_name)
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
