" vimpi/http.vim - asynchronous HTTP through a background curl process.
"
" Vim 7.4 has no +job and Neovim's job API is not available in Vim script, so
" vimpi uses the one mechanism that exists everywhere: write the request to a
" temp file, launch `curl` in the background with :system(), and poll its
" output file with a timer.  This keeps the editor responsive while tokens
" stream in and works unchanged on Vim 7.4, Vim 8/9 and Neovim.
"
" If the build lacks +timers, Start() falls back to a blocking request and
" delivers the whole body in one pass.

let s:save_cpo = &cpo
set cpo&vim

let s:http = {}

function! vimpi#http#IsActive() abort
  return !empty(s:http) && !get(s:http, 'done', 0)
endfunction

function! s:ShQuote(s) abort
  return shellescape(a:s)
endfunction

function! s:BuildScript(req, paths) abort
  let l:lines = ['#!/bin/sh']
  let l:cmd = 'curl -sS -N --max-time ' . a:req.timeout
  let l:cmd .= ' -X POST'
  for l:pair in items(a:req.headers)
    let l:cmd .= ' -H ' . s:ShQuote(l:pair[0] . ': ' . l:pair[1])
  endfor
  let l:cmd .= ' --data-binary @' . s:ShQuote(a:paths.body)
  let l:cmd .= ' -o ' . s:ShQuote(a:paths.out)
  let l:cmd .= ' -w ''%{http_code}'''
  let l:cmd .= ' ' . s:ShQuote(a:req.url)
  call add(l:lines, l:cmd . ' > ' . s:ShQuote(a:paths.code) . ' 2> ' . s:ShQuote(a:paths.err) . ' &')
  call add(l:lines, 'cpid=$!')
  call add(l:lines, 'echo $cpid > ' . s:ShQuote(a:paths.curpid))
  call add(l:lines, 'wait $cpid')
  call add(l:lines, 'st=$?')
  call add(l:lines, 'echo $st > ' . s:ShQuote(a:paths.exit))
  return l:lines
endfunction

function! s:ReadAll(path) abort
  if !filereadable(a:path)
    return ''
  endif
  try
    return join(readfile(a:path, 'b'), "\n")
  catch
    return ''
  endtry
endfunction

function! s:ReadText(path) abort
  if !filereadable(a:path)
    return ''
  endif
  try
    return join(readfile(a:path), "\n")
  catch
    return ''
  endtry
endfunction

" Deliver every complete line currently in the output file.
function! s:Pump() abort
  if empty(s:http) || get(s:http, 'done', 0)
    return
  endif
  let l:all = s:ReadAll(s:http.paths.out)
  if strlen(l:all) <= s:http.consumed
    return
  endif
  let l:data = s:http.pending . strpart(l:all, s:http.consumed)
  let s:http.consumed = strlen(l:all)
  let l:parts = split(l:data, "\n", 1)
  if l:data =~# "\n$"
    let s:http.pending = ''
    if !empty(l:parts) && l:parts[-1] ==# ''
      call remove(l:parts, -1)
    endif
  else
    let s:http.pending = remove(l:parts, -1)
  endif
  for l:line in l:parts
    call call(s:http.on_line, [l:line])
  endfor
endfunction

function! s:Finish(code, exit_code, body, stderr) abort
  if empty(s:http) || get(s:http, 'done', 0)
    return
  endif
  let s:http.done = 1
  if get(s:http, 'timer', -1) != -1
    silent! call timer_stop(s:http.timer)
    let s:http.timer = -1
  endif
  let l:paths = s:http.paths
  " Keep the callbacks reachable while the callback runs, then clean up.
  let l:result = {
        \ 'code': a:code,
        \ 'exit': a:exit_code,
        \ 'body': a:body,
        \ 'stderr': a:stderr,
        \ 'aborted': get(s:http, 'aborted', 0),
        \ 'dir': l:paths.dir,
        \ }
  call call(s:http.on_done, [l:result])
  call s:Cleanup(l:paths.dir)
endfunction

function! s:Cleanup(dir) abort
  if a:dir ==# '' || !isdirectory(a:dir)
    return
  endif
  silent! call delete(a:dir, 'rf')
  if isdirectory(a:dir)
    " Old builds without 'rf': remove files then the directory.
    for l:f in glob(a:dir . '/*', 1, 1)
      silent! call delete(l:f)
    endfor
    for l:f in glob(a:dir . '/.*', 1, 1)
      silent! call delete(l:f)
    endfor
    silent! call delete(a:dir, 'd')
  endif
endfunction

function! s:Tick(timer) abort
  if empty(s:http) || get(s:http, 'done', 0)
    return
  endif
  call s:Pump()
  if filereadable(s:http.paths.exit)
    " One last pump for output written between the previous read and exit.
    call s:Pump()
    let l:code = vimpi#util#Trim(s:ReadText(s:http.paths.code))
    let l:exit_code = vimpi#util#Trim(s:ReadText(s:http.paths.exit))
    let l:body = s:ReadAll(s:http.paths.out)
    let l:stderr = s:ReadText(s:http.paths.err)
    call s:Finish(l:code ==# '' ? 0 : str2nr(l:code), l:exit_code ==# '' ? -1 : str2nr(l:exit_code), l:body, l:stderr)
  endif
endfunction

" Start a request.  req: {url, headers, body, timeout}
function! vimpi#http#Start(req, on_line, on_done) abort
  if vimpi#http#IsActive()
    call vimpi#util#EchoError('a request is already running; use :PiAbort first')
    return 0
  endif
  if !executable('curl')
    call call(a:on_done, [{'code': 0, 'exit': -1, 'body': '', 'stderr': 'curl is not executable', 'aborted': 0, 'dir': ''}])
    return 0
  endif
  if a:req.url ==# ''
    call call(a:on_done, [{'code': 0, 'exit': -1, 'body': '', 'stderr': 'no base_url configured', 'aborted': 0, 'dir': ''}])
    return 0
  endif

  let l:dir = tempname() . '-vimpi'
  if !vimpi#util#MkdirP(l:dir)
    call call(a:on_done, [{'code': 0, 'exit': -1, 'body': '', 'stderr': 'could not create temp dir ' . l:dir, 'aborted': 0, 'dir': ''}])
    return 0
  endif
  let l:paths = {
        \ 'dir': l:dir,
        \ 'body': l:dir . '/body.json',
        \ 'out': l:dir . '/out.txt',
        \ 'code': l:dir . '/code.txt',
        \ 'err': l:dir . '/err.txt',
        \ 'exit': l:dir . '/exit.txt',
        \ 'curpid': l:dir . '/curl.pid',
        \ 'script': l:dir . '/run.sh',
        \ }
  let l:wr = vimpi#util#WriteText(l:paths.body, a:req.body)
  if !l:wr.ok
    call s:Cleanup(l:dir)
    call call(a:on_done, [{'code': 0, 'exit': -1, 'body': '', 'stderr': l:wr.error, 'aborted': 0, 'dir': ''}])
    return 0
  endif
  call writefile(s:BuildScript(a:req, l:paths), l:paths.script)
  silent! call setfperm(l:paths.script, 'rwx------')

  let s:http = {
        \ 'paths': l:paths,
        \ 'on_line': a:on_line,
        \ 'on_done': a:on_done,
        \ 'consumed': 0,
        \ 'pending': '',
        \ 'timer': -1,
        \ 'done': 0,
        \ 'aborted': 0,
        \ }

  if !exists('*timer_start')
    " No timers: run in the foreground and deliver everything at once.
    let l:cmd = 'sh ' . shellescape(l:paths.script)
    call system(l:cmd)
    call s:Pump()
    if s:http.pending !=# ''
      call call(s:http.on_line, [s:http.pending])
      let s:http.pending = ''
    endif
    let l:code = vimpi#util#Trim(s:ReadText(s:http.paths.code))
    let l:exit_code = vimpi#util#Trim(s:ReadText(s:http.paths.exit))
    call s:Finish(l:code ==# '' ? 0 : str2nr(l:code), l:exit_code ==# '' ? -1 : str2nr(l:exit_code), s:ReadAll(l:paths.out), s:ReadText(l:paths.err))
    return 1
  endif

  " `sh script >/dev/null 2>&1 &` returns immediately; the script itself keeps
  " curl in the foreground and records its pid for :PiAbort.
  let l:pid = vimpi#util#Trim(system('sh ' . shellescape(l:paths.script) . ' >/dev/null 2>&1 & echo $!'))
  let s:http.shell_pid = l:pid
  let s:http.timer = timer_start(60, function('s:Tick'), {'repeat': -1})
  return 1
endfunction

function! vimpi#http#Debug() abort
  let l:d = {'keys': sort(keys(s:http)), 'empty': empty(s:http)}
  if !empty(s:http)
    let l:d.done = get(s:http, 'done', -1)
    let l:d.timer = get(s:http, 'timer', -1)
    let l:d.consumed = get(s:http, 'consumed', -1)
    let l:d.dir = get(get(s:http, 'paths', {}), 'dir', '')
    let l:d.on_line_type = type(get(s:http, 'on_line', 0))
    let l:d.on_done_type = type(get(s:http, 'on_done', 0))
  endif
  return l:d
endfunction

function! vimpi#http#Abort() abort
  if empty(s:http) || get(s:http, 'done', 0)
    return 0
  endif
  let s:http.aborted = 1
  let l:pid = vimpi#util#Trim(s:ReadText(s:http.paths.curpid))
  if l:pid ==# ''
    let l:pid = get(s:http, 'shell_pid', '')
  endif
  if l:pid !=# ''
    silent! call system('kill ' . shellescape(l:pid) . ' 2>/dev/null')
  endif
  return 1
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
