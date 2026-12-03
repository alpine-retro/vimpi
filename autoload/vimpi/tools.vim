" vimpi/tools.vim - coding tools ported from pi.
"
" Implemented: read, write, edit, bash, grep, find, ls.
" Every tool is synchronous and returns a dict:
"   {'ok': 0/1, 'output': 'text shown to the model', 'error': 'text', 'details': {}}
" Output is capped like pi: 2000 lines / 50KB (read, grep, find, ls, bash),
" grep lines at 500 characters, bash keeps the tail, the rest keep the head.

let s:save_cpo = &cpo
set cpo&vim

let s:MAX_LINES = 2000
let s:MAX_BYTES = 50 * 1024
let s:GREP_MAX_LINE = 500

let s:definitions = {
      \ 'read': {
      \   'description': 'Read the contents of a file. Text only (images are not attached by vimpi). Output is truncated to 2000 lines or 50KB. Use offset/limit for large files, and continue with offset until the file is complete.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'path': {'type': 'string', 'description': 'Path to the file to read (relative or absolute)'},
      \       'offset': {'type': 'number', 'description': 'Line number to start reading from (1-indexed)'},
      \       'limit': {'type': 'number', 'description': 'Maximum number of lines to read'},
      \     },
      \     'required': ['path'],
      \   },
      \ },
      \ 'bash': {
      \   'description': 'Execute a shell command in the current working directory. Returns stdout and stderr. Output is truncated to the last 2000 lines or 50KB; if truncated, the full output is saved to a temp file. Optionally provide a timeout in seconds.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'command': {'type': 'string', 'description': 'Shell command to execute'},
      \       'timeout': {'type': 'number', 'description': 'Timeout in seconds (optional, no default timeout)'},
      \     },
      \     'required': ['command'],
      \   },
      \ },
      \ 'edit': {
      \   'description': 'Edit a file with one or more exact text replacements. Each edits[].oldText must be unique in the original file and must not overlap another edit. Batch disjoint edits to the same file in one call.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'path': {'type': 'string', 'description': 'Path to the file to edit (relative or absolute)'},
      \       'edits': {
      \         'type': 'array',
      \         'description': 'One or more targeted replacements, matched against the original file.',
      \         'items': {
      \           'type': 'object',
      \           'properties': {
      \             'oldText': {'type': 'string', 'description': 'Exact text to replace; must be unique and non-overlapping.'},
      \             'newText': {'type': 'string', 'description': 'Replacement text.'},
      \           },
      \           'required': ['oldText', 'newText'],
      \         },
      \       },
      \     },
      \     'required': ['path', 'edits'],
      \   },
      \ },
      \ 'write': {
      \   'description': 'Write content to a file. Creates the file if it does not exist, overwrites it if it does, and creates parent directories.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'path': {'type': 'string', 'description': 'Path to the file to write (relative or absolute)'},
      \       'content': {'type': 'string', 'description': 'Content to write to the file'},
      \     },
      \     'required': ['path', 'content'],
      \   },
      \ },
      \ 'grep': {
      \   'description': 'Search file contents for a pattern. Returns matching lines with file paths and line numbers. Respects .gitignore when ripgrep is available. Output is truncated to 100 matches or 50KB; long lines are cut at 500 characters.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'pattern': {'type': 'string', 'description': 'Search pattern (regex or literal string)'},
      \       'path': {'type': 'string', 'description': 'Directory or file to search (default: current directory)'},
      \       'glob': {'type': 'string', 'description': "Filter files by glob relative to path, e.g. 'src/**/*.ts'; without '/' it matches file names at any depth"},
      \       'ignoreCase': {'type': 'boolean', 'description': 'Case-insensitive search (default: false)'},
      \       'literal': {'type': 'boolean', 'description': 'Treat pattern as a literal string (default: false)'},
      \       'context': {'type': 'number', 'description': 'Lines to show before and after each match (default: 0)'},
      \       'limit': {'type': 'number', 'description': 'Maximum number of matches (default: 100)'},
      \     },
      \     'required': ['pattern'],
      \   },
      \ },
      \ 'find': {
      \   'description': 'Search for files by glob pattern. Returns matching file paths relative to the search directory. Respects .gitignore when ripgrep is available. Output is truncated to 1000 results or 50KB.',
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'pattern': {'type': 'string', 'description': 'Glob pattern, e.g. **/*.vim or *.md'},
      \       'path': {'type': 'string', 'description': 'Directory to search in (default: current directory)'},
      \       'limit': {'type': 'number', 'description': 'Maximum number of results (default: 1000)'},
      \     },
      \     'required': ['pattern'],
      \   },
      \ },
      \ 'ls': {
      \   'description': "List directory contents. Returns entries sorted alphabetically, with a '/' suffix for directories. Includes dotfiles. Output is truncated to 500 entries or 50KB.",
      \   'parameters': {
      \     'type': 'object',
      \     'properties': {
      \       'path': {'type': 'string', 'description': 'Directory to list (default: current directory)'},
      \       'limit': {'type': 'number', 'description': 'Maximum number of entries (default: 500)'},
      \     },
      \     'required': [],
      \   },
      \ },
      \ }

function! vimpi#tools#Names() abort
  return ['read', 'bash', 'edit', 'write', 'grep', 'find', 'ls']
endfunction

function! vimpi#tools#Definitions(cfg) abort
  let l:out = []
  for l:name in a:cfg.tools
    if has_key(s:definitions, l:name)
      call add(l:out, {
            \ 'name': l:name,
            \ 'description': s:definitions[l:name].description,
            \ 'parameters': s:definitions[l:name].parameters,
            \ })
    endif
  endfor
  return l:out
endfunction

" Compact one-line description used by the UI and approval prompt.
function! vimpi#tools#Summary(name, args) abort
  if a:name ==# 'bash'
    return get(a:args, 'command', '')
  elseif a:name ==# 'read' || a:name ==# 'write' || a:name ==# 'edit' || a:name ==# 'ls'
    return get(a:args, 'path', '.')
  elseif a:name ==# 'grep'
    return get(a:args, 'pattern', '') . '  ' . get(a:args, 'path', '.')
  elseif a:name ==# 'find'
    return get(a:args, 'pattern', '') . '  ' . get(a:args, 'path', '.')
  endif
  return vimpi#json#Encode(a:args)
endfunction

" ---------------------------------------------------------------------------
" argument helpers
" ---------------------------------------------------------------------------

function! s:Get(args, key, default) abort
  return get(a:args, a:key, a:default)
endfunction

function! s:AsString(v) abort
  if type(a:v) == type('')
    return a:v
  elseif type(a:v) == type(0)
    return string(a:v)
  endif
  return ''
endfunction

function! s:AsNumber(v, default) abort
  if type(a:v) == type(0)
    return a:v
  elseif type(a:v) == type(0.0)
    return float2nr(a:v)
  elseif type(a:v) == type('') && a:v =~# '^-\?\d\+$'
    return str2nr(a:v)
  endif
  return a:default
endfunction

function! s:AsBool(v, default) abort
  if type(a:v) == type(0)
    return a:v ? 1 : 0
  elseif type(a:v) == type('')
    return a:v ==# 'true' || a:v ==# '1'
  endif
  return a:default
endfunction

function! s:Error(msg) abort
  return {'ok': 0, 'output': 'Error: ' . a:msg, 'error': a:msg, 'details': {}}
endfunction

function! s:Ok(output) abort
  return {'ok': 1, 'output': a:output, 'error': '', 'details': {}}
endfunction

" ---------------------------------------------------------------------------
" read
" ---------------------------------------------------------------------------

let s:image_mimes = {
      \ '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
      \ '.gif': 'image/gif', '.webp': 'image/webp', '.bmp': 'image/bmp',
      \ }

function! s:Read(args, cfg) abort
  let l:path_arg = s:AsString(s:Get(a:args, 'path', ''))
  if l:path_arg ==# ''
    return s:Error('read requires a path')
  endif
  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  if isdirectory(l:path)
    return s:Error('Path is a directory: ' . l:path)
  endif
  if !filereadable(l:path)
    return s:Error('File not found: ' . l:path)
  endif

  let l:ext = tolower(fnamemodify(l:path, ':e'))
  if has_key(s:image_mimes, '.' . l:ext)
    return s:Ok('Read image file [' . s:image_mimes['.' . l:ext] . "]\nImage attachments are not supported by vimpi; use the terminal pi for vision input.")
  endif

  try
    let l:lines = readfile(l:path)
  catch
    return s:Error('Could not read ' . l:path . ': ' . v:exception)
  endtry
  let l:total = len(l:lines)
  if l:total == 0
    return s:Ok('')
  endif

  let l:offset = s:AsNumber(s:Get(a:args, 'offset', 1), 1)
  if l:offset < 1
    let l:offset = 1
  endif
  if l:offset > l:total
    return s:Error('Offset ' . l:offset . ' is beyond end of file (' . l:total . ' lines total)')
  endif
  let l:limit = s:AsNumber(s:Get(a:args, 'limit', s:MAX_LINES), s:MAX_LINES)
  if l:limit < 1
    let l:limit = s:MAX_LINES
  endif
  let l:end = l:offset - 1 + l:limit
  if l:end > l:total
    let l:end = l:total
  endif
  let l:selected = l:lines[l:offset - 1 : l:end - 1]

  let l:t = vimpi#util#TruncateHead(l:selected, s:MAX_LINES, s:MAX_BYTES)
  if l:t.first_line_exceeds
    return s:Ok('[Line ' . l:offset . ' is larger than ' . vimpi#util#FormatSize(s:MAX_BYTES) . ". Use bash: sed -n '" . l:offset . "p' " . l:path_arg . ' | head -c ' . s:MAX_BYTES . ']')
  endif
  let l:out = join(l:t.lines, "\n")
  if l:t.truncated
    let l:shown_end = l:offset + l:t.output_lines - 1
    let l:next = l:shown_end + 1
    if l:t.output_lines < len(l:selected) || l:end < l:total
      let l:out .= "\n\n[Showing lines " . l:offset . '-' . l:shown_end . ' of ' . l:total . '. Use offset=' . l:next . ' to continue.]'
    endif
  endif
  return s:Ok(l:out)
endfunction

" ---------------------------------------------------------------------------
" write
" ---------------------------------------------------------------------------

function! s:Write(args, cfg) abort
  let l:path_arg = s:AsString(s:Get(a:args, 'path', ''))
  if l:path_arg ==# ''
    return s:Error('write requires a path')
  endif
  if !has_key(a:args, 'content')
    return s:Error('write requires content')
  endif
  let l:content = s:AsString(a:args.content)
  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  let l:r = vimpi#util#WriteText(l:path, l:content)
  if !l:r.ok
    return s:Error(l:r.error)
  endif
  return s:Ok('Successfully wrote to ' . l:path_arg)
endfunction

" ---------------------------------------------------------------------------
" edit
" ---------------------------------------------------------------------------

function! s:CountOccurrences(haystack, needle) abort
  if a:needle ==# ''
    return 0
  endif
  let l:count = 0
  let l:from = 0
  while 1
    let l:i = stridx(a:haystack, a:needle, l:from)
    if l:i < 0
      break
    endif
    let l:count += 1
    let l:from = l:i + strlen(a:needle)
  endwhile
  return l:count
endfunction

function! s:Edit(args, cfg) abort
  let l:path_arg = s:AsString(s:Get(a:args, 'path', ''))
  if l:path_arg ==# ''
    return s:Error('edit requires a path')
  endif

  let l:edits = s:Get(a:args, 'edits', [])
  if type(l:edits) != type([]) || empty(l:edits)
    " Accept pi's legacy single-edit shape too.
    if has_key(a:args, 'oldText')
      let l:edits = [{'oldText': a:args.oldText, 'newText': s:Get(a:args, 'newText', '')}]
    else
      return s:Error('edit requires a non-empty edits array')
    endif
  endif

  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  if isdirectory(l:path)
    return s:Error('Path is a directory: ' . l:path)
  endif
  let l:r = vimpi#util#ReadText(l:path)
  if !l:r.ok
    return s:Error('Could not edit file: ' . l:path_arg . '. ' . l:r.error)
  endif

  let l:original = l:r.content
  let l:crlf = l:original =~# "\r\n"
  let l:text = l:original
  if l:crlf
    let l:text = substitute(l:text, "\r\n", "\n", 'g')
  endif

  " Validate every edit against the original content and record positions.
  let l:spans = []
  let l:n = 0
  for l:edit in l:edits
    if type(l:edit) != type({})
      return s:Error('edits[' . l:n . '] must be an object')
    endif
    let l:old = s:AsString(s:Get(l:edit, 'oldText', ''))
    let l:new = s:AsString(s:Get(l:edit, 'newText', ''))
    let l:old = substitute(l:old, "\r\n", "\n", 'g')
    let l:new = substitute(l:new, "\r\n", "\n", 'g')
    if l:old ==# ''
      return s:Error('edits[' . l:n . '].oldText must not be empty')
    endif
    let l:count = s:CountOccurrences(l:text, l:old)
    if l:count == 0
      return s:Error('edits[' . l:n . '].oldText was not found in ' . l:path_arg)
    elseif l:count > 1
      return s:Error('edits[' . l:n . '].oldText is not unique in ' . l:path_arg . ' (' . l:count . ' matches); include more context')
    endif
    let l:pos = stridx(l:text, l:old)
    for l:span in l:spans
      let l:a = l:pos
      let l:b = l:pos + strlen(l:old)
      if l:a < l:span.end && l:b > l:span.start
        return s:Error('edits[' . l:n . '] overlaps another edit; merge nearby changes into one edit')
      endif
    endfor
    call add(l:spans, {'start': l:pos, 'end': l:pos + strlen(l:old), 'old': l:old, 'new': l:new, 'index': l:n})
    let l:n += 1
  endfor

  " Apply from the end so offsets stay valid.
  let l:sorted = sort(copy(l:spans), 's:ByStartDesc')
  for l:span in l:sorted
    let l:before = strpart(l:text, 0, l:span.start)
    let l:after = strpart(l:text, l:span.end)
    let l:text = l:before . l:span.new . l:after
  endfor
  if l:crlf
    let l:text = substitute(l:text, "\n", "\r\n", 'g')
  endif
  let l:wr = vimpi#util#WriteText(l:path, l:text)
  if !l:wr.ok
    return s:Error(l:wr.error)
  endif
  return s:Ok('Successfully replaced ' . len(l:edits) . ' block(s) in ' . l:path_arg . '.')
endfunction

function! s:ByStartDesc(a, b) abort
  if a:a.start == a:b.start
    return 0
  endif
  return a:a.start > a:b.start ? -1 : 1
endfunction

" ---------------------------------------------------------------------------
" bash
" ---------------------------------------------------------------------------

function! s:FindTimeoutBin() abort
  if executable('timeout')
    return 'timeout'
  elseif executable('gtimeout')
    return 'gtimeout'
  endif
  return ''
endfunction

function! s:Bash(args, cfg) abort
  let l:command = s:AsString(s:Get(a:args, 'command', ''))
  if l:command ==# ''
    return s:Error('bash requires a command')
  endif
  let l:timeout = s:AsNumber(s:Get(a:args, 'timeout', 0), 0)
  let l:cwd = a:cfg.cwd

  let l:cmd = l:command
  if l:timeout > 0
    let l:bin = s:FindTimeoutBin()
    if l:bin !=# ''
      let l:cmd = l:bin . ' ' . l:timeout . 's /bin/sh -c ' . shellescape(l:command)
    endif
  endif
  if has('win32')
    let l:full = 'cd /d ' . shellescape(l:cwd) . ' && (' . l:cmd . ') 2>&1'
  else
    let l:full = 'cd ' . shellescape(l:cwd) . ' && (' . l:cmd . ') 2>&1'
  endif

  let l:out = system(l:full)
  let l:status = v:shell_error
  let l:out = substitute(l:out, '\r\n', "\n", 'g')
  let l:lines = split(l:out, "\n", 1)
  if !empty(l:lines) && l:lines[-1] ==# ''
    call remove(l:lines, -1)
  endif

  let l:t = vimpi#util#TruncateTail(l:lines, s:MAX_LINES, s:MAX_BYTES)
  let l:text = join(l:t.lines, "\n")
  let l:details = {}
  if l:t.truncated
    let l:full_path = tempname()
    silent! call writefile(l:lines, l:full_path)
    let l:details.full_output_path = l:full_path
    let l:text = '[Output truncated: showing last ' . l:t.output_lines . ' of ' . l:t.total_lines . ' lines. Full output: ' . l:full_path . "]\n" . l:text
  endif
  if l:timeout > 0 && l:status == 124
    let l:text = (l:text ==# '' ? '' : l:text . "\n\n") . 'Command timed out after ' . l:timeout . ' seconds'
    let l:details.timed_out = 1
    return {'ok': 0, 'output': l:text, 'error': 'timeout', 'details': l:details}
  endif
  if l:status != 0
    let l:text = (l:text ==# '' ? '' : l:text . "\n\n") . 'Command exited with code ' . l:status
    return {'ok': 0, 'output': l:text, 'error': 'exit ' . l:status, 'details': l:details}
  endif
  return {'ok': 1, 'output': l:text, 'error': '', 'details': l:details}
endfunction

" ---------------------------------------------------------------------------
" grep
" ---------------------------------------------------------------------------

function! s:Grep(args, cfg) abort
  let l:pattern = s:AsString(s:Get(a:args, 'pattern', ''))
  if l:pattern ==# ''
    return s:Error('grep requires a pattern')
  endif
  let l:path_arg = s:AsString(s:Get(a:args, 'path', '.'))
  if l:path_arg ==# ''
    let l:path_arg = '.'
  endif
  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  if !filereadable(l:path) && !isdirectory(l:path)
    return s:Error('Path not found: ' . l:path)
  endif
  let l:limit = s:AsNumber(s:Get(a:args, 'limit', 100), 100)
  if l:limit < 1
    let l:limit = 1
  endif
  let l:ignore_case = s:AsBool(s:Get(a:args, 'ignoreCase', 0), 0)
  let l:literal = s:AsBool(s:Get(a:args, 'literal', 0), 0)
  let l:context = s:AsNumber(s:Get(a:args, 'context', 0), 0)
  let l:glob = s:AsString(s:Get(a:args, 'glob', ''))

  let l:search_arg = l:path
  if l:path ==# a:cfg.cwd
    let l:search_arg = '.'
  elseif vimpi#util#StartsWith(l:path, a:cfg.cwd . '/')
    let l:search_arg = strpart(l:path, strlen(a:cfg.cwd) + 1)
  endif

  let l:has_rg = executable('rg')
  let l:cmd = ''
  if l:has_rg
    let l:cmd = 'rg --line-number --no-heading --color never'
    if l:ignore_case
      let l:cmd .= ' -i'
    endif
    if l:literal
      let l:cmd .= ' --fixed-strings'
    endif
    if l:context > 0
      let l:cmd .= ' -C ' . l:context
    endif
    if l:glob !=# ''
      let l:cmd .= ' -g ' . shellescape(l:glob)
    endif
    let l:cmd .= ' -e ' . shellescape(l:pattern) . ' ' . shellescape(l:search_arg)
  else
    let l:cmd = 'grep -rn --exclude-dir=.git --exclude-dir=node_modules'
    if l:ignore_case
      let l:cmd .= ' -i'
    endif
    if l:literal
      let l:cmd .= ' -F'
    endif
    if l:context > 0
      let l:cmd .= ' -C ' . l:context
    endif
    if l:glob !=# '' && l:glob !~# '/'
      let l:cmd .= ' --include=' . shellescape(l:glob)
    endif
    let l:cmd .= ' -e ' . shellescape(l:pattern) . ' ' . shellescape(l:search_arg)
  endif
  if has('win32')
    let l:full = 'cd /d ' . shellescape(a:cfg.cwd) . ' && (' . l:cmd . ') 2>&1'
  else
    let l:full = 'cd ' . shellescape(a:cfg.cwd) . ' && (' . l:cmd . ') 2>&1'
  endif
  let l:out = system(l:full)
  let l:status = v:shell_error
  let l:lines = split(l:out, "\n", 1)
  if !empty(l:lines) && l:lines[-1] ==# ''
    call remove(l:lines, -1)
  endif
  if empty(l:lines)
    if l:status == 1
      return s:Ok('No matches found')
    endif
    return s:Error('grep failed: ' . (l:out ==# '' ? 'exit ' . l:status : l:out))
  endif

  let l:matched = []
  let l:truncated_line = 0
  let l:as_path = l:path_arg
  if l:as_path ==# ''
    let l:as_path = '.'
  endif
  for l:line in l:lines
    let l:line = substitute(l:line, '^\./', '', '')
    if strchars(l:line) > s:GREP_MAX_LINE
      let l:line = vimpi#util#Shorten(l:line, s:GREP_MAX_LINE)
      let l:truncated_line = 1
    endif
    call add(l:matched, l:line)
    if len(l:matched) >= l:limit
      break
    endif
  endfor
  let l:truncated_count = len(l:matched) >= l:limit && len(l:lines) > l:limit
  let l:t = vimpi#util#TruncateHead(l:matched, s:MAX_LINES, s:MAX_BYTES)
  let l:text = join(l:t.lines, "\n")
  if l:truncated_count
    let l:text .= "\n\n[Showing first " . len(l:t.lines) . ' matches (limit=' . l:limit . ').]'
  endif
  if l:truncated_line
    let l:text .= "\n\n[Some lines truncated to " . s:GREP_MAX_LINE . ' chars. Use read to see full lines.]'
  endif
  return s:Ok(l:text)
endfunction

" ---------------------------------------------------------------------------
" find
" ---------------------------------------------------------------------------

" Vim 7.4 before patch 7.4.1100 has no glob2regpat().  This is a small
" glob-to-regexp conversion for the subset find uses: *, **, ?, [] and [!].
function! s:GlobToRegexp(pat) abort
  let l:out = ''
  let l:i = 0
  let l:n = strlen(a:pat)
  while l:i < l:n
    let l:c = strpart(a:pat, l:i, 1)
    if l:c ==# '*'
      if strpart(a:pat, l:i, 2) ==# '**'
        let l:out .= '.*'
        let l:i += 2
      else
        let l:out .= '[^/]*'
        let l:i += 1
      endif
    elseif l:c ==# '?'
      let l:out .= '[^/]'
      let l:i += 1
    elseif l:c ==# '['
      let l:j = stridx(a:pat, ']', l:i + 2)
      if l:j < 0
        let l:out .= '\['
        let l:i += 1
      else
        let l:class = strpart(a:pat, l:i + 1, l:j - l:i - 1)
        if l:class =~# '^!'
          let l:class = '^' . strpart(l:class, 1)
        endif
        let l:out .= '[' . l:class . ']'
        let l:i = l:j + 1
      endif
    else
      let l:out .= escape(l:c, '\.^$~')
      let l:i += 1
    endif
  endwhile
  return '^' . l:out . '$'
endfunction

function! s:GlobMatch(pattern, relpath) abort
  let l:pat = a:pattern
  if l:pat =~# '^\./'
    let l:pat = strpart(l:pat, 2)
  endif
  if exists('*glob2regpat')
    let l:re = glob2regpat(l:pat)
  else
    let l:re = s:GlobToRegexp(l:pat)
  endif
  if l:pat =~# '/'
    return a:relpath =~# l:re
  endif
  " No slash: match the basename at any depth.
  return fnamemodify(a:relpath, ':t') =~# l:re
endfunction

function! s:Find(args, cfg) abort
  let l:pattern = s:AsString(s:Get(a:args, 'pattern', ''))
  if l:pattern ==# ''
    return s:Error('find requires a pattern')
  endif
  let l:path_arg = s:AsString(s:Get(a:args, 'path', '.'))
  if l:path_arg ==# ''
    let l:path_arg = '.'
  endif
  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  if !isdirectory(l:path)
    return s:Error('Path not found or not a directory: ' . l:path)
  endif
  let l:limit = s:AsNumber(s:Get(a:args, 'limit', 1000), 1000)
  if l:limit < 1
    let l:limit = 1
  endif

  if executable('rg')
    let l:cmd = 'rg --files'
  else
    let l:cmd = 'find . -type f'
  endif
  let l:full = 'cd ' . shellescape(l:path) . ' && (' . l:cmd . ') 2>/dev/null'
  let l:out = system(l:full)
  let l:files = split(l:out, "\n", 1)
  if !empty(l:files) && l:files[-1] ==# ''
    call remove(l:files, -1)
  endif

  let l:results = []
  let l:more = 0
  for l:rel in l:files
    let l:rel = substitute(l:rel, '^\./', '', '')
    if l:rel ==# ''
      continue
    endif
    if s:GlobMatch(l:pattern, l:rel)
      if len(l:results) >= l:limit
        let l:more = 1
        break
      endif
      call add(l:results, l:rel)
    endif
  endfor
  if empty(l:results)
    return s:Ok('No files found matching pattern')
  endif

  let l:t = vimpi#util#TruncateHead(sort(l:results), s:MAX_LINES, s:MAX_BYTES)
  let l:text = join(l:t.lines, "\n")
  if l:more || l:t.truncated
    let l:text .= "\n\n[Showing first " . len(l:t.lines) . ' results (limit=' . l:limit . ').]'
  endif
  return s:Ok(l:text)
endfunction

" ---------------------------------------------------------------------------
" ls
" ---------------------------------------------------------------------------

function! s:Ls(args, cfg) abort
  let l:path_arg = s:AsString(s:Get(a:args, 'path', '.'))
  if l:path_arg ==# ''
    let l:path_arg = '.'
  endif
  let l:path = vimpi#util#AbsPath(l:path_arg, a:cfg.cwd)
  if !isdirectory(l:path)
    return s:Error('Not a directory: ' . l:path)
  endif
  let l:limit = s:AsNumber(s:Get(a:args, 'limit', 500), 500)
  if l:limit < 1
    let l:limit = 1
  endif

  let l:entries = []
  let l:raw = glob(l:path . '/*', 1, 1) + glob(l:path . '/.*', 1, 1)
  for l:file in l:raw
    let l:name = fnamemodify(l:file, ':t')
    if l:name ==# '.' || l:name ==# '..'
      continue
    endif
    call add(l:entries, l:name . (isdirectory(l:file) ? '/' : ''))
  endfor
  let l:entries = sort(l:entries)
  let l:more = len(l:entries) > l:limit
  if l:more
    let l:entries = l:entries[0 : l:limit - 1]
  endif
  let l:t = vimpi#util#TruncateHead(l:entries, s:MAX_LINES, s:MAX_BYTES)
  let l:text = join(l:t.lines, "\n")
  if l:more || l:t.truncated
    let l:text .= "\n\n[Showing first " . len(l:t.lines) . ' entries (limit=' . l:limit . ').]'
  endif
  return s:Ok(l:text)
endfunction

" ---------------------------------------------------------------------------
" dispatch
" ---------------------------------------------------------------------------

function! vimpi#tools#Run(name, args, cfg) abort
  try
    if a:name ==# 'read'
      return s:Read(a:args, a:cfg)
    elseif a:name ==# 'write'
      return s:Write(a:args, a:cfg)
    elseif a:name ==# 'edit'
      return s:Edit(a:args, a:cfg)
    elseif a:name ==# 'bash'
      return s:Bash(a:args, a:cfg)
    elseif a:name ==# 'grep'
      return s:Grep(a:args, a:cfg)
    elseif a:name ==# 'find'
      return s:Find(a:args, a:cfg)
    elseif a:name ==# 'ls'
      return s:Ls(a:args, a:cfg)
    endif
    return s:Error('Unknown tool: ' . a:name)
  catch
    return s:Error(a:name . ' failed: ' . v:exception . ' (' . v:throwpoint . ')')
  endtry
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
