" vimpi/prompt.vim - system prompt construction.
"
" This follows pi's sectioned prompt: a short preamble, the tool catalogue,
" rules, optional project instructions (AGENTS.md), optional skills, then the
" working directory.  Sections are wrapped in XML-ish tags so the model can
" tell instructions apart from user content.

let s:save_cpo = &cpo
set cpo&vim

let s:snippets = {
      \ 'read': 'Read the contents of a file (text; images are not attached)',
      \ 'bash': 'Execute a shell command in the working directory',
      \ 'edit': 'Make precise edits by exact text replacement',
      \ 'write': 'Create or overwrite a file',
      \ 'grep': 'Search file contents for a pattern',
      \ 'find': 'Find files by glob pattern',
      \ 'ls': 'List directory contents',
      \ }

let s:guidelines = {
      \ 'read': [
      \   'Use read before editing a file. When a file is truncated, continue with offset.',
      \ ],
      \ 'bash': [
      \   'Use bash for commands that the dedicated tools do not cover. Quote paths and avoid destructive commands unless the user asked for them.',
      \ ],
      \ 'edit': [
      \   'Use edit for targeted changes. Each edits[].oldText must match the original file exactly and uniquely; batch disjoint edits to one file in a single call.',
      \ ],
      \ 'write': [
      \   'Use write for new files or complete rewrites. Prefer edit for small changes.',
      \ ],
      \ 'grep': [
      \   'Use grep to locate symbols before reading whole files.',
      \ ],
      \ 'find': [
      \   'Use find to discover files by name or glob.',
      \ ],
      \ 'ls': [
      \   'Use ls to inspect a directory before opening files.',
      \ ],
      \ }

function! vimpi#prompt#ToolSnippets() abort
  return copy(s:snippets)
endfunction

function! s:SkillMeta(path) abort
  let l:name = fnamemodify(a:path, ':t:r')
  let l:desc = ''
  let l:lines = []
  try
    let l:lines = readfile(a:path, '', 60)
  catch
    return {'name': l:name, 'description': '', 'path': a:path}
  endtry
  if !empty(l:lines) && vimpi#util#Trim(l:lines[0]) ==# '---'
    let l:i = 1
    while l:i < len(l:lines) && vimpi#util#Trim(l:lines[l:i]) !=# '---'
      let l:line = l:lines[l:i]
      if l:line =~# '^name:'
        let l:name = vimpi#util#Trim(substitute(l:line, '^name:', '', ''))
      elseif l:line =~# '^description:'
        let l:desc = vimpi#util#Trim(substitute(l:line, '^description:', '', ''))
      endif
      let l:i += 1
    endwhile
  endif
  if l:desc ==# ''
    for l:line in l:lines
      let l:t = vimpi#util#Trim(l:line)
      if l:t !=# '' && l:t !=# '---' && l:t !~# '^#'
        let l:desc = l:t
        break
      endif
    endfor
  endif
  return {
        \ 'name': substitute(l:name, '^["'']\|["'']$', '', 'g'),
        \ 'description': substitute(l:desc, '^["'']\|["'']$', '', 'g'),
        \ 'path': a:path,
        \ }
endfunction

function! vimpi#prompt#Skills(cfg) abort
  let l:skills = []
  let l:seen = {}
  for l:dir in a:cfg.skills_dirs
    let l:path = l:dir
    if l:path =~# '^\~'
      let l:path = expand(l:path)
    elseif l:path !~# '^/'
      let l:path = vimpi#util#PathJoin(a:cfg.cwd, l:path)
    endif
    if !isdirectory(l:path)
      continue
    endif
    for l:file in sort(glob(l:path . '/*.md', 1, 1))
      if has_key(l:seen, l:file)
        continue
      endif
      let l:seen[l:file] = 1
      call add(l:skills, s:SkillMeta(l:file))
    endfor
  endfor
  return l:skills
endfunction

function! s:ContextFiles(cfg) abort
  let l:out = []
  let l:seen = {}
  let l:candidates = copy(a:cfg.context_files)
  call add(l:candidates, '~/.vimpi/AGENTS.md')
  for l:rel in l:candidates
    let l:path = l:rel
    if l:path =~# '^\~'
      let l:path = expand(l:path)
    elseif l:path !~# '^/'
      let l:path = vimpi#util#PathJoin(a:cfg.cwd, l:path)
    endif
    let l:path = simplify(l:path)
    if has_key(l:seen, l:path) || !filereadable(l:path)
      continue
    endif
    let l:seen[l:path] = 1
    let l:r = vimpi#util#ReadText(l:path)
    if l:r.ok && vimpi#util#Trim(l:r.content) !=# ''
      call add(l:out, {'path': l:path, 'content': l:r.content})
    endif
  endfor
  return l:out
endfunction

function! s:Rules(tools) abort
  let l:rules = []
  let l:seen = {}
  for l:name in a:tools
    for l:rule in get(s:guidelines, l:name, [])
      let l:key = vimpi#util#Trim(l:rule)
      if !has_key(l:seen, l:key)
        let l:seen[l:key] = 1
        call add(l:rules, l:key)
      endif
    endfor
  endfor
  for l:rule in [
        \ 'Inspect the repository before making assumptions: read files and search for symbols instead of guessing.',
        \ 'Keep changes small and consistent with the surrounding code. Do not add unrelated refactors.',
        \ 'Run relevant tests or commands after editing when possible, and report failures honestly.',
        \ 'Be concise. Show file paths clearly when referring to files.',
        \ 'Do not claim a tool succeeded unless its output says so.',
        \ ]
    if !has_key(l:seen, l:rule)
      let l:seen[l:rule] = 1
      call add(l:rules, l:rule)
    endif
  endfor
  return l:rules
endfunction

function! vimpi#prompt#System(cfg) abort
  if a:cfg.system_prompt_override !=# ''
    return a:cfg.system_prompt_override
  endif

  let l:preamble = 'You are a coding assistant running inside vimpi, a Vim script port of pi, the minimal coding agent harness. You work inside the user''s running Vim or Neovim instance and help inspect files, run commands, and modify code.'

  let l:tool_lines = []
  for l:name in a:cfg.tools
    if has_key(s:snippets, l:name)
      call add(l:tool_lines, '- ' . l:name . ': ' . s:snippets[l:name])
    endif
  endfor

  let l:parts = [l:preamble]
  call add(l:parts, "<tools>\n" . join(l:tool_lines, "\n") . "\n</tools>")
  call add(l:parts, "<rules>\n" . join(map(s:Rules(a:cfg.tools), '"- " . v:val'), "\n") . "\n</rules>")

  let l:context = s:ContextFiles(a:cfg)
  if !empty(l:context)
    let l:blocks = []
    for l:file in l:context
      call add(l:blocks, '<project_instructions path="' . l:file.path . '">' . "\n" . l:file.content . "\n</project_instructions>")
    endfor
    call add(l:parts, "<project_context>\n" . join(l:blocks, "\n\n") . "\n</project_context>")
  endif

  let l:skills = vimpi#prompt#Skills(a:cfg)
  if !empty(l:skills)
    let l:skill_lines = [
          \ 'Skills are directories of extra instructions. When a task matches a skill, read its file with the read tool before acting.',
          \ ]
    for l:skill in l:skills
      call add(l:skill_lines, '- ' . l:skill.name . ': ' . l:skill.description . ' (' . l:skill.path . ')')
    endfor
    call add(l:parts, "<skills>\n" . join(l:skill_lines, "\n") . "\n</skills>")
  endif

  if a:cfg.system_prompt !=# ''
    call add(l:parts, "<additional_instructions>\n" . a:cfg.system_prompt . "\n</additional_instructions>")
  endif

  call add(l:parts, "<environment>\n- cwd: " . substitute(a:cfg.cwd, '\\', '/', 'g') . "\n- editor: " . (has('nvim') ? 'Neovim' : 'Vim') . "\n</environment>")

  return join(l:parts, "\n\n")
endfunction

let &cpo = s:save_cpo
unlet s:save_cpo
