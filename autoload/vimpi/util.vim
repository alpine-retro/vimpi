" vimpi/util.vim - small helpers that work on Vim 7.4, Vim 8/9 and Neovim.
" Everything here sticks to Vim 7.4 language features: no lambdas, no method
" calls, no :def, no optional dictionary access.

if exists('g:loaded_vimpi_util')
  finish
endif
let g:loaded_vimpi_util = 1

let s:save_cpo = &cpo
set cpo&vim

" ---------------------------------------------------------------------------
" strings
" ---------------------------------------------------------------------------

function! vimpi#util#Trim(s) abort
  return substitute(substitute(a:s, '^[ \t\r\n]\+', '', ''), '[ \t\r\n]\+$', '', '')
endfunction

function! vimpi#util#StartsWith(s, prefix) abort
  return strpart(a:s, 0, strlen(a:prefix)) ==# a:prefix
endfunction

function! vimpi#util#EndsWith(s, suffix) abort
  let l:n = strlen(a:suffix)
  if l:n == 0
    return 1
  endif
  if strlen(a:s) < l:n
    return 0
  endif
  return strpart(a:s, strlen(a:s) - l:n) ==# a:suffix
endfunction

function! vimpi#util#SplitLines(text) abort
  return split(a:text, "\n", 1)
endfunction

function! vimpi#util#JoinLines(lines) abort
  return join(a:lines, "\n")
endfunction

" Number of bytes in a string (strlen() always counts bytes in Vim script).
function! vimpi#util#Bytes(s) abort
  return strlen(a:s)
endfunction

function! vimpi#util#FormatSize(bytes) abort
  if a:bytes < 1024
    return a:bytes . 'B'
  elseif a:bytes < 1024 * 1024
    return printf('%.1fKB', a:bytes / 1024.0)
  else
    return printf('%.1fMB', a:bytes / 1024.0 / 1024.0)
  endif
endfunction

" Escape a string for use as a single-quoted POSIX shell word.
function! vimpi#util#ShellEscape(s) abort
  return shellescape(a:s)
endfunction

function! vimpi#util#SanitizeName(s) abort
  let l:s = substitute(a:s, '[^A-Za-z0-9._-]', '-', 'g')
  let l:s = substitute(l:s, '-\+', '-', 'g')
  return l:s
endfunction

" ---------------------------------------------------------------------------
" filesystem
" ---------------------------------------------------------------------------

function! vimpi#util#Home() abort
  if exists('$VIMPI_HOME') && $VIMPI_HOME !=# ''
    return substitute($VIMPI_HOME, '/\+$', '', '')
  endif
  return substitute(expand('~'), '/\+$', '', '')
endfunction

function! vimpi#util#DataDir() abort
  return vimpi#util#Home() . '/.vimpi'
endfunction

function! vimpi#util#PathJoin(a, b) abort
  let l:a = a:a
  let l:b = a:b
  if l:a ==# ''
    return l:b
  endif
  if l:b ==# ''
    return l:a
  endif
  if l:a =~# '[/\\]$'
    let l:a = substitute(l:a, '[/\\]\+$', '', '')
  endif
  if l:b =~# '^[/\\]'
    let l:b = substitute(l:b, '^[/\\]\+', '', '')
  endif
  return l:a . '/' . l:b
endfunction

function! vimpi#util#AbsPath(path, cwd) abort
  let l:p = a:path
  if l:p ==# ''
    let l:p = '.'
  endif
  if l:p =~# '^\~'
    let l:p = expand(l:p)
  elseif l:p =~# '^\$'
    let l:p = expand(l:p)
  endif
  if l:p !~# '^\%([A-Za-z]:[/\\]\|[/\\]\)'
    let l:p = vimpi#util#PathJoin(a:cwd, l:p)
  endif
  let l:p = simplify(l:p)
  if l:p =~# '/\.\.\?$'
    let l:p = fnamemodify(l:p, ':p')
  endif
  " fnamemodify(:p) adds a trailing slash for directories; keep files clean.
  if strlen(l:p) > 1 && l:p =~# '/$' && !isdirectory(l:p)
    let l:p = substitute(l:p, '/\+$', '', '')
  endif
  return l:p
endfunction

" Canonical directory path: absolute, simplified, symlinks resolved, no
" trailing slash.  macOS reports /private/var for getcwd() but tempname()
" returns /var, so comparisons need this.
function! vimpi#util#NormalizeDir(path) abort
  let l:p = a:path
  if l:p ==# ''
    let l:p = getcwd()
  elseif l:p =~# '^\~'
    let l:p = expand(l:p)
  endif
  let l:p = fnamemodify(l:p, ':p')
  let l:p = simplify(l:p)
  let l:p = substitute(l:p, '/\+$', '', '')
  if l:p ==# ''
    let l:p = '/'
  endif
  if isdirectory(l:p)
    let l:r = resolve(l:p)
    if l:r !=# ''
      let l:p = substitute(l:r, '/\+$', '', '')
      if l:p ==# ''
        let l:p = '/'
      endif
    endif
  endif
  return l:p
endfunction

function! vimpi#util#MkdirP(path) abort
  if isdirectory(a:path)
    return 1
  endif
  if exists('*mkdir')
    silent! call mkdir(a:path, 'p')
  endif
  if isdirectory(a:path)
    return 1
  endif
  " Old Vim versions may not support the 'p' flag: walk the components.
  let l:path = a:path
  let l:prefix = ''
  if l:path =~# '^/'
    let l:prefix = '/'
  endif
  let l:parts = split(l:path, '/')
  let l:cur = l:prefix
  for l:part in l:parts
    if l:part ==# ''
      continue
    endif
    if l:cur ==# '' || l:cur ==# '/'
      let l:cur = l:cur . l:part
    else
      let l:cur = l:cur . '/' . l:part
    endif
    if !isdirectory(l:cur)
      silent! call mkdir(l:cur)
    endif
  endfor
  return isdirectory(a:path)
endfunction

function! vimpi#util#ReadText(path) abort
  if !filereadable(a:path)
    return {'ok': 0, 'error': 'File not found: ' . a:path, 'content': ''}
  endif
  try
    let l:lines = readfile(a:path, 'b')
  catch
    return {'ok': 0, 'error': 'Could not read ' . a:path . ': ' . v:exception, 'content': ''}
  endtry
  return {'ok': 1, 'error': '', 'content': join(l:lines, "\n")}
endfunction

" Write text byte-for-byte, including a trailing newline when present.
function! vimpi#util#WriteText(path, content) abort
  let l:dir = fnamemodify(a:path, ':h')
  if l:dir !=# '' && !isdirectory(l:dir)
    call vimpi#util#MkdirP(l:dir)
  endif
  try
    call writefile(split(a:content, "\n", 1), a:path, 'b')
  catch
    return {'ok': 0, 'error': 'Could not write ' . a:path . ': ' . v:exception}
  endtry
  return {'ok': 1, 'error': ''}
endfunction

function! vimpi#util#FileSize(path) abort
  return getfsize(a:path)
endfunction

function! vimpi#util#ReadJson(path) abort
  if !filereadable(a:path)
    return {'ok': 0, 'error': 'not found', 'value': {}}
  endif
  let l:r = vimpi#util#ReadText(a:path)
  if !l:r.ok
    return {'ok': 0, 'error': l:r.error, 'value': {}}
  endif
  try
    let l:value = vimpi#json#Decode(l:r.content)
  catch
    return {'ok': 0, 'error': 'invalid JSON: ' . v:exception, 'value': {}}
  endtry
  return {'ok': 1, 'error': '', 'value': l:value}
endfunction

function! vimpi#util#WriteJson(path, value) abort
  let l:dir = fnamemodify(a:path, ':h')
  if l:dir !=# '' && !isdirectory(l:dir)
    call vimpi#util#MkdirP(l:dir)
  endif
  let l:tmp = a:path . '.tmp'
  let l:r = vimpi#util#WriteText(l:tmp, vimpi#json#Encode(a:value) . "\n")
  if !l:r.ok
    return l:r
  endif
  if rename(l:tmp, a:path) != 0
    " Windows cannot rename over an existing file; fall back to a copy.
    silent! call delete(a:path)
    if rename(l:tmp, a:path) != 0
      return {'ok': 0, 'error': 'Could not replace ' . a:path}
    endif
  endif
  return {'ok': 1, 'error': ''}
endfunction

" ---------------------------------------------------------------------------
" truncation (mirrors pi's head/tail truncation: lines first, then bytes)
" ---------------------------------------------------------------------------

function! vimpi#util#TruncateHead(lines, max_lines, max_bytes) abort
  let l:out = []
  let l:bytes = 0
  let l:i = 0
  let l:truncated = 0
  let l:first_exceeds = 0
  for l:line in a:lines
    if len(l:out) >= a:max_lines
      let l:truncated = 1
      break
    endif
    let l:size = strlen(l:line) + 1
    if l:bytes + l:size > a:max_bytes
      if empty(l:out)
        let l:first_exceeds = 1
      endif
      let l:truncated = 1
      break
    endif
    call add(l:out, l:line)
    let l:bytes += l:size
    let l:i += 1
  endfor
  return {
        \ 'lines': l:out,
        \ 'truncated': l:truncated,
        \ 'first_line_exceeds': l:first_exceeds,
        \ 'total_lines': len(a:lines),
        \ 'output_lines': len(l:out),
        \ 'output_bytes': l:bytes,
        \ }
endfunction

function! vimpi#util#TruncateTail(lines, max_lines, max_bytes) abort
  let l:total = len(a:lines)
  let l:start = l:total - a:max_lines
  if l:start < 0
    let l:start = 0
  endif
  let l:truncated_by_lines = l:start > 0
  let l:out = []
  let l:bytes = 0
  let l:i = l:total - 1
  while l:i >= l:start
    let l:size = strlen(a:lines[l:i]) + 1
    if l:bytes + l:size > a:max_bytes
      break
    endif
    call insert(l:out, a:lines[l:i])
    let l:bytes += l:size
    let l:i -= 1
  endwhile
  let l:start = l:i + 1
  return {
        \ 'lines': l:out,
        \ 'truncated': (l:start > 0),
        \ 'truncated_by_lines': l:truncated_by_lines,
        \ 'total_lines': l:total,
        \ 'output_lines': len(l:out),
        \ 'output_bytes': l:bytes,
        \ 'skipped_lines': l:start,
        \ }
endfunction

" ---------------------------------------------------------------------------
" misc
" ---------------------------------------------------------------------------

function! vimpi#util#Now() abort
  return strftime('%Y-%m-%dT%H:%M:%S')
endfunction

function! vimpi#util#UniqueId() abort
  let l:t = reltimestr(reltime())
  let l:t = substitute(l:t, '[^0-9]', '', 'g')
  return strftime('%Y%m%d-%H%M%S') . '-' . strpart(l:t, strlen(l:t) > 8 ? strlen(l:t) - 8 : 0, 8)
endfunction

function! vimpi#util#Shorten(s, width) abort
  if exists('*strchars') && exists('*strcharpart')
    if strchars(a:s) <= a:width
      return a:s
    endif
    let l:cut = strcharpart(a:s, 0, a:width > 3 ? a:width - 3 : a:width)
    return l:cut . '...'
  endif
  if strlen(a:s) <= a:width
    return a:s
  endif
  return strpart(a:s, 0, a:width > 3 ? a:width - 3 : a:width) . '...'
endfunction

function! vimpi#util#Echo(msg) abort
  echomsg '[vimpi] ' . a:msg
endfunction

function! vimpi#util#EchoError(msg) abort
  echohl ErrorMsg
  echomsg '[vimpi] ' . a:msg
  echohl None
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
