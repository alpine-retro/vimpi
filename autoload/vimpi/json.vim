" vimpi/json.vim - JSON encode/decode with a pure Vim script fallback.
"
" Vim 8, Vim 9 and Neovim all ship json_encode()/json_decode().  Vim 7.4 builds
" without them (and some tiny builds) fall back to the hand written parser below.
" The fallback is intentionally dependency free and handles the subset of JSON
" used by chat completion APIs: objects, arrays, strings (with escapes and
" surrogate pairs), numbers, true/false and null.

let s:save_cpo = &cpo
set cpo&vim

" ---------------------------------------------------------------------------
" decoding
" ---------------------------------------------------------------------------

function! s:IsSpace(c) abort
  return a:c ==# ' ' || a:c ==# "\t" || a:c ==# "\n" || a:c ==# "\r"
endfunction

function! s:SkipSpace(st) abort
  while a:st.i < a:st.n
    let l:c = strpart(a:st.s, a:st.i, 1)
    if !s:IsSpace(l:c)
      break
    endif
    let a:st.i += 1
  endwhile
endfunction

function! s:ParseString(st) abort
  let l:s = a:st.s
  let l:n = a:st.n
  " skip opening quote
  let a:st.i += 1
  let l:out = ''
  while a:st.i < l:n
    let l:c = strpart(l:s, a:st.i, 1)
    if l:c ==# '"'
      let a:st.i += 1
      return l:out
    elseif l:c ==# '\'
      let l:e = strpart(l:s, a:st.i + 1, 1)
      if l:e ==# 'u'
        let l:hex = strpart(l:s, a:st.i + 2, 4)
        if strlen(l:hex) != 4 || l:hex !~# '^[0-9A-Fa-f]\{4}$'
          throw 'vimpi: bad \u escape'
        endif
        let l:cp = str2nr(l:hex, 16)
        let a:st.i += 6
        if l:cp >= 0xD800 && l:cp <= 0xDBFF && strpart(l:s, a:st.i, 2) ==# '\u'
          let l:hex2 = strpart(l:s, a:st.i + 2, 4)
          if strlen(l:hex2) == 4 && l:hex2 =~# '^[0-9A-Fa-f]\{4}$'
            let l:lo = str2nr(l:hex2, 16)
            if l:lo >= 0xDC00 && l:lo <= 0xDFFF
              let l:cp = 0x10000 + (l:cp - 0xD800) * 0x400 + (l:lo - 0xDC00)
              let a:st.i += 6
            endif
          endif
        endif
        let l:out .= nr2char(l:cp)
        continue
      endif
      if l:e ==# '"'
        let l:out .= '"'
      elseif l:e ==# '\'
        let l:out .= '\'
      elseif l:e ==# '/'
        let l:out .= '/'
      elseif l:e ==# 'b'
        let l:out .= nr2char(8)
      elseif l:e ==# 'f'
        let l:out .= nr2char(12)
      elseif l:e ==# 'n'
        let l:out .= "\n"
      elseif l:e ==# 'r'
        let l:out .= "\r"
      elseif l:e ==# 't'
        let l:out .= "\t"
      else
        throw 'vimpi: bad escape \' . l:e
      endif
      let a:st.i += 2
    else
      let l:out .= l:c
      let a:st.i += 1
    endif
  endwhile
  throw 'vimpi: unterminated string'
endfunction

function! s:ParseNumber(st) abort
  let l:rest = strpart(a:st.s, a:st.i)
  let l:m = matchstr(l:rest, '^-\?\d\+\%(\.\d\+\)\?\%([eE][-+]\?\d\+\)\?')
  if l:m ==# ''
    throw 'vimpi: bad number'
  endif
  let a:st.i += strlen(l:m)
  if l:m =~# '[.eE]'
    return str2float(l:m)
  endif
  return str2nr(l:m)
endfunction

function! s:ParseValue(st) abort
  call s:SkipSpace(a:st)
  if a:st.i >= a:st.n
    throw 'vimpi: unexpected end of input'
  endif
  let l:c = strpart(a:st.s, a:st.i, 1)
  if l:c ==# '{'
    let a:st.i += 1
    let l:dict = {}
    call s:SkipSpace(a:st)
    if strpart(a:st.s, a:st.i, 1) ==# '}'
      let a:st.i += 1
      return l:dict
    endif
    while 1
      call s:SkipSpace(a:st)
      if strpart(a:st.s, a:st.i, 1) !=# '"'
        throw 'vimpi: expected object key'
      endif
      let l:key = s:ParseString(a:st)
      call s:SkipSpace(a:st)
      if strpart(a:st.s, a:st.i, 1) !=# ':'
        throw 'vimpi: expected ":"'
      endif
      let a:st.i += 1
      let l:dict[l:key] = s:ParseValue(a:st)
      call s:SkipSpace(a:st)
      let l:c = strpart(a:st.s, a:st.i, 1)
      if l:c ==# ','
        let a:st.i += 1
        " allow trailing comma before the closing brace
        call s:SkipSpace(a:st)
        if strpart(a:st.s, a:st.i, 1) ==# '}'
          let a:st.i += 1
          return l:dict
        endif
        continue
      elseif l:c ==# '}'
        let a:st.i += 1
        return l:dict
      else
        throw 'vimpi: expected "," or "}"'
      endif
    endwhile
  elseif l:c ==# '['
    let a:st.i += 1
    let l:list = []
    call s:SkipSpace(a:st)
    if strpart(a:st.s, a:st.i, 1) ==# ']'
      let a:st.i += 1
      return l:list
    endif
    while 1
      call add(l:list, s:ParseValue(a:st))
      call s:SkipSpace(a:st)
      let l:c = strpart(a:st.s, a:st.i, 1)
      if l:c ==# ','
        let a:st.i += 1
        call s:SkipSpace(a:st)
        if strpart(a:st.s, a:st.i, 1) ==# ']'
          let a:st.i += 1
          return l:list
        endif
        continue
      elseif l:c ==# ']'
        let a:st.i += 1
        return l:list
      else
        throw 'vimpi: expected "," or "]"'
      endif
    endwhile
  elseif l:c ==# '"'
    return s:ParseString(a:st)
  elseif l:c ==# 't'
    if strpart(a:st.s, a:st.i, 4) ==# 'true'
      let a:st.i += 4
      return 1
    endif
    throw 'vimpi: bad literal'
  elseif l:c ==# 'f'
    if strpart(a:st.s, a:st.i, 5) ==# 'false'
      let a:st.i += 5
      return 0
    endif
    throw 'vimpi: bad literal'
  elseif l:c ==# 'n'
    if strpart(a:st.s, a:st.i, 4) ==# 'null'
      let a:st.i += 4
      return ''
    endif
    throw 'vimpi: bad literal'
  endif
  return s:ParseNumber(a:st)
endfunction

function! vimpi#json#DecodeFallback(text) abort
  let l:st = {'s': a:text, 'i': 0, 'n': strlen(a:text)}
  let l:val = s:ParseValue(l:st)
  call s:SkipSpace(l:st)
  if l:st.i < l:st.n
    throw 'vimpi: trailing characters at byte ' . l:st.i
  endif
  return l:val
endfunction

" Convert v:true / v:false / v:null (and nested values) to plain Vim values.
function! s:Normalize(v) abort
  let l:t = type(a:v)
  if exists('v:t_bool') && l:t == v:t_bool
    return a:v ? 1 : 0
  endif
  if exists('v:t_none') && l:t == v:t_none
    return ''
  endif
  if l:t == type([])
    let l:out = []
    for l:item in a:v
      call add(l:out, s:Normalize(l:item))
    endfor
    return l:out
  endif
  if l:t == type({})
    let l:out = {}
    for l:pair in items(a:v)
      let l:out[l:pair[0]] = s:Normalize(l:pair[1])
    endfor
    return l:out
  endif
  return a:v
endfunction

function! vimpi#json#Decode(text) abort
  if type(a:text) != type('')
    throw 'vimpi: JSON input must be a string'
  endif
  if !exists('*json_decode')
    return vimpi#json#DecodeFallback(a:text)
  endif
  try
    return s:Normalize(json_decode(a:text))
  catch
    " Some providers prefix SSE data with junk or emit a lone scalar; retry
    " with the tolerant parser before giving up.
    return vimpi#json#DecodeFallback(a:text)
  endtry
endfunction

" ---------------------------------------------------------------------------
" encoding
" ---------------------------------------------------------------------------

function! s:Quote(s) abort
  let l:out = '"'
  let l:n = strlen(a:s)
  let l:i = 0
  while l:i < l:n
    let l:c = strpart(a:s, l:i, 1)
    if l:c ==# '"'
      let l:out .= '\"'
    elseif l:c ==# '\'
      let l:out .= '\\'
    elseif l:c ==# "\n"
      let l:out .= '\n'
    elseif l:c ==# "\r"
      let l:out .= '\r'
    elseif l:c ==# "\t"
      let l:out .= '\t'
    elseif l:c ==# nr2char(8)
      let l:out .= '\b'
    elseif l:c ==# nr2char(12)
      let l:out .= '\f'
    elseif char2nr(l:c) < 32
      let l:out .= printf('\u%04x', char2nr(l:c))
    else
      let l:out .= l:c
    endif
    let l:i += 1
  endwhile
  return l:out . '"'
endfunction

function! s:EncodeValue(v) abort
  let l:t = type(a:v)
  if exists('v:t_bool') && l:t == v:t_bool
    return a:v ? 'true' : 'false'
  endif
  if exists('v:t_none') && l:t == v:t_none
    return 'null'
  endif
  if l:t == type('')
    return s:Quote(a:v)
  elseif l:t == type(0)
    return printf('%d', a:v)
  elseif l:t == type(0.0)
    let l:s = string(a:v)
    if l:s !~# '[.eE]'
      let l:s .= '.0'
    endif
    return l:s
  elseif l:t == type([])
    let l:parts = []
    for l:item in a:v
      call add(l:parts, s:EncodeValue(l:item))
    endfor
    return '[' . join(l:parts, ',') . ']'
  elseif l:t == type({})
    let l:parts = []
    for l:k in sort(keys(a:v))
      call add(l:parts, s:Quote(l:k) . ':' . s:EncodeValue(a:v[l:k]))
    endfor
    return '{' . join(l:parts, ',') . '}'
  endif
  return 'null'
endfunction

function! vimpi#json#EncodeFallback(value) abort
  return s:EncodeValue(a:value)
endfunction

function! vimpi#json#Encode(value) abort
  if exists('*json_encode')
    try
      return json_encode(a:value)
    catch
      return vimpi#json#EncodeFallback(a:value)
    endtry
  endif
  return vimpi#json#EncodeFallback(a:value)
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
