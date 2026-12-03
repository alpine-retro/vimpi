" vimpi - a Vim script port of pi, the minimal coding agent harness.
" Runs on Vim 7.4, Vim 8/9 and Neovim without Lua, Vim9 script or external
" Python modules.  Requires curl and a POSIX shell for HTTP/tools.

if exists('g:loaded_vimpi')
  finish
endif
let g:loaded_vimpi = 1

if !exists('g:vimpi_debug')
  let g:vimpi_debug = 0
endif

function! s:Init() abort
  if empty(get(g:, 'vimpi', {}))
    call vimpi#agent#Init(getcwd())
  endif
endfunction

function! s:NewSession() abort
  call s:Init()
  call vimpi#agent#NewSession()
  if get(g:vimpi, 'ui_ready', 0)
    call vimpi#ui#RenderHistory()
  endif
  call vimpi#util#Echo('new session ' . g:vimpi.session.id)
endfunction

function! s:Sessions() abort
  call s:Init()
  call vimpi#ui#Open()
  call vimpi#ui#Sessions()
endfunction

function! s:Model(name) abort
  call s:Init()
  if a:name ==# ''
    call vimpi#util#Echo('model: ' . g:vimpi.cfg.model . ' (' . g:vimpi.cfg.provider . ')')
  else
    call vimpi#agent#SetModel(a:name)
    call vimpi#util#Echo('model: ' . g:vimpi.cfg.model)
    redrawstatus
  endif
endfunction

function! s:Provider(name) abort
  call s:Init()
  if a:name ==# ''
    call vimpi#util#Echo('provider: ' . g:vimpi.cfg.provider . '  base_url: ' . g:vimpi.cfg.base_url)
    return
  endif
  let l:r = vimpi#config#SetProvider(g:vimpi.cfg, a:name)
  if !l:r.ok
    call vimpi#util#EchoError(l:r.error)
  else
    call vimpi#util#Echo('provider: ' . g:vimpi.cfg.provider . '  model: ' . g:vimpi.cfg.model)
    redrawstatus
  endif
endfunction

function! s:Tools() abort
  call s:Init()
  for l:line in vimpi#config#Describe(g:vimpi.cfg)
    call vimpi#util#Echo(l:line)
  endfor
endfunction

function! s:Config() abort
  call vimpi#ui#EditConfig()
endfunction

function! s:Export(path) abort
  call s:Init()
  let l:path = a:path
  if l:path ==# ''
    let l:path = get(g:vimpi, 'cwd', getcwd()) . '/vimpi-session.md'
  endif
  let l:r = vimpi#util#WriteText(vimpi#util#AbsPath(l:path, get(g:vimpi, 'cwd', getcwd())), vimpi#session#Export(g:vimpi.session))
  if l:r.ok
    call vimpi#util#Echo('exported ' . l:path)
  else
    call vimpi#util#EchoError(l:r.error)
  endif
endfunction

function! s:Cd(dir) abort
  if a:dir ==# ''
    call vimpi#util#Echo(getcwd())
    return
  endif
  try
    execute 'cd ' . fnameescape(expand(a:dir))
  catch
    call vimpi#util#EchoError(v:exception)
    return
  endtry
  call vimpi#agent#Init(getcwd())
  if get(g:vimpi, 'ui_ready', 0)
    call vimpi#ui#RenderHistory()
  endif
  call vimpi#util#Echo('cwd: ' . getcwd())
endfunction

function! s:Reload() abort
  call vimpi#agent#Init(getcwd())
  if get(g:vimpi, 'ui_ready', 0)
    call vimpi#ui#RenderHistory()
  endif
  call vimpi#util#Echo('configuration reloaded (' . join(g:vimpi.cfg.loaded_files, ', ') . ')')
endfunction

function! s:Yolo() abort
  call s:Init()
  let g:vimpi.cfg.auto_approve_all = !g:vimpi.cfg.auto_approve_all
  call vimpi#util#Echo('auto approve all: ' . (g:vimpi.cfg.auto_approve_all ? 'on' : 'off'))
endfunction

function! s:Version() abort
  call vimpi#util#Echo('vimpi 0.1 (Vim script; Vim 7.4+/Neovim)')
endfunction

command! -nargs=* -bang -complete=dir Pi call s:Pi(<q-args>, <bang>0)
command! -nargs=+ PiAsk call vimpi#ui#Toggle(join([<f-args>], ' '))
command! -nargs=0 PiNew call s:NewSession()
command! -nargs=0 PiSessions call s:Sessions()
command! -nargs=? PiModel call s:Model(<q-args>)
command! -nargs=? -complete=customlist,vimpi#config#ProviderNames PiProvider call s:Provider(<q-args>)
command! -nargs=0 PiTools call s:Tools()
command! -nargs=0 PiConfig call s:Config()
command! -nargs=0 PiInit call vimpi#config#WriteExample(vimpi#config#GlobalPath())
command! -nargs=? -complete=file PiExport call s:Export(<q-args>)
command! -nargs=0 PiAbort call vimpi#agent#Abort()
command! -nargs=0 PiRetry call vimpi#agent#Retry()
command! -nargs=0 PiYolo call s:Yolo()
command! -nargs=? -complete=dir PiCd call s:Cd(<q-args>)
command! -nargs=0 PiReload call s:Reload()
command! -nargs=0 PiToolOutput call vimpi#ui#ShowLastToolOutput()
command! -nargs=0 PiVersion call s:Version()

" :Pi! starts a fresh session; :Pi [text] opens and optionally sends text.
function! s:Pi(args, bang) abort
  if a:bang
    call s:NewSession()
    return
  endif
  call vimpi#ui#Toggle(a:args)
endfunction

" Default highlight groups (syntax/vimpi.vim links to these).
highlight default link VimpiUser       Identifier
highlight default link VimpiAssistant  Function
highlight default link VimpiTool       Type
highlight default link VimpiToolOutput Comment
highlight default link VimpiError      ErrorMsg
highlight default link VimpiNotice     Comment
highlight default link VimpiRule       NonText
