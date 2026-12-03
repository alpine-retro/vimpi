" vimpi syntax: highlight the REPL transcript.
if exists('b:current_syntax')
  finish
endif

syntax match VimpiUser       /^❯.*$/ contains=VimpiInline
syntax match VimpiAssistant  /^⏺.*$/ contains=VimpiInline
syntax match VimpiTool       /^\s*⚙.*$/
syntax match VimpiToolOutput /^\s*│.*$/
syntax match VimpiError      /^✖.*$/
syntax match VimpiNotice     /^\s*·.*$/
syntax match VimpiRule       /^─\+$/
syntax match VimpiInline     /`[^`]*`/

" ASCII fallbacks for non-UTF-8 'encoding'.
syntax match VimpiUser       /^> .*$/
syntax match VimpiAssistant  /^\* .*$/
syntax match VimpiTool       /^\s*\$ .*$/
syntax match VimpiToolOutput /^\s*| .*$/
syntax match VimpiError      /^x .*$/
syntax match VimpiNotice     /^\s*- .*$/
syntax match VimpiRule       /^-\+$/

highlight default link VimpiUser       Identifier
highlight default link VimpiAssistant  Function
highlight default link VimpiTool       Type
highlight default link VimpiToolOutput Comment
highlight default link VimpiError      ErrorMsg
highlight default link VimpiNotice     Comment
highlight default link VimpiRule       NonText
highlight default link VimpiInline     String

let b:current_syntax = 'vimpi'
