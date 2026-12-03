" End-to-end driver for test/e2e.sh.
"
" Environment:
"   VIMPI_HOME      data dir (config lives in $VIMPI_HOME/.vimpi/config.json)
"   VIMPI_E2E_WORK  working directory / project root
"   VIMPI_E2E_OUT   transcript output file
"   VIMPI_E2E_APPROVE  "1" to exercise the approval prompt (keys "1\n")

set nocompatible
set nomore
set shortmess+=I
let s:root = expand('<sfile>:p:h:h')
let &rtp = s:root . ',' . &rtp

let s:work = $VIMPI_E2E_WORK
let s:out = $VIMPI_E2E_OUT
let s:approve = $VIMPI_E2E_APPROVE ==# '1'

execute 'cd ' . fnameescape(s:work)
let g:vimpi = {}
call vimpi#agent#Init(s:work)

" Never let a prompt stall a headless run: fail loudly instead.
if s:approve
  let g:vimpi.cfg.auto_approve_all = 0
  call feedkeys("1\n", 't')
endif

call vimpi#ui#Open()
call vimpi#ui#Ask('say hi')

let s:waited = 0
while get(g:vimpi, 'busy', 0) && s:waited < 600
  sleep 50m
  let s:waited += 1
endwhile

" Give the last UI callback a moment to render.
sleep 100m
let s:lines = getline(1, '$')
call writefile(s:lines, s:out)

let s:text = join(s:lines, "\n")
let s:ok = 1
for s:needle in ['Hello from mock.', '⚙ bash echo tool-ok', 'tool-ok', 'All done.']
  if s:text !~# '\V' . escape(s:needle, '\')
    let s:ok = 0
    call add(s:lines, 'MISSING: ' . s:needle)
  endif
endfor
if get(g:vimpi, 'busy', 0)
  let s:ok = 0
  call add(s:lines, 'TIMEOUT: agent still busy')
endif
call writefile(s:lines, s:out)

if s:ok
  qall!
else
  cquit
endif
