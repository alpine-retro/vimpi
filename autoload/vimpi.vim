" vimpi.vim - top level autoload entry points.
"
" Most functionality lives in the focused modules under autoload/vimpi/.
" These helpers are the stable surface for scripts and statuslines.

let s:save_cpo = &cpo
set cpo&vim

function! vimpi#version() abort
  return '0.1'
endfunction

function! vimpi#toggle(...) abort
  call call('vimpi#ui#Toggle', a:000)
endfunction

function! vimpi#ask(text) abort
  call vimpi#ui#Toggle(a:text)
endfunction

function! vimpi#abort() abort
  return vimpi#agent#Abort()
endfunction

function! vimpi#busy() abort
  return get(g:, 'vimpi', {}) == {} ? 0 : vimpi#agent#Busy()
endfunction

function! vimpi#statusline() abort
  return vimpi#ui#Statusline()
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
