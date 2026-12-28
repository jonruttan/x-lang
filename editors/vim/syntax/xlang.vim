" x-lang for Vim and Neovim.  The xConstruct, xBinder and xClassBinder
" alternations are written by tools/dev/editor-grammars.x from
" lib/x/constructs.x; the rest is edited by hand, in step with the grammars
" in editors/sublime, editors/vscode and editors/obsidian.
"
" Where two items match at one place the later one wins, so the plain atom
" comes first and the special cases after it.

if exists("b:current_syntax")
  finish
endif

let s:cpo_save = &cpo
set cpo&vim

syn case match
syn sync fromstart

syn cluster xCode contains=xAtom,xClass,xPrivate,xConstruct,xBinder,xClassBinder,xNumber,xBoolean,xQuote,xSymbol,xOpen,xClose,xCharacter,xRegexp,xString,xInterpolated,xComment

" An atom runs to a blank, a paren or a semicolon.  It does not start with a
" quote, a quasiquote or an unquote, and a } ends it so a #"...{expr}" hole
" closes.
syn match xAtom /\v[^[:space:]();"'`,}][^[:space:]();}]*/
syn match xClass /\v\u[^[:space:]();}]*/
syn match xPrivate /\v\%[^[:space:]();}]*/
syn match xConstruct /\v%(def|set!|fn|op|if|do|begin|let|match|cond|guard|def-class|def-record|def-generic|def-trait|and|or|lit|quasi|include|when|unless|import|provide|module|param|returns|example|sample|see|note|known-as)%([[:space:]();]|$)@=/
syn match xNumber /\v[+-]?%(0[xX]\x+|\d+%(\/\d+|%(\.\d+)?%([eE][+-]?\d+)?%([+-]\d+%(\.\d+)?i|i|d|q\d+)?))%([[:space:]();]|$)@=/
syn match xBoolean /\v#[tf]%([[:space:]();]|$)@=/
syn match xQuote /\v['`]|,\@?/
syn match xSymbol /\v'[^[:space:]();"'`,}][^[:space:]();}]*/

syn match xOpen /\v#?\(/
syn match xClose /)/

" The name after an opening paren and def, or def-class, is a definition.
" The paren is looked back at rather than matched, since a rainbow
" parentheses plugin takes it for an item of its own.
syn match xBinder /\v%(\(\s*)@<=%(def|def-generic|def-trait)%([[:space:]();]|$)@=/ nextgroup=xDefinition skipwhite skipempty
syn match xClassBinder /\v%(\(\s*)@<=%(def-class|def-record)%([[:space:]();]|$)@=/ nextgroup=xClassDefinition skipwhite skipempty
syn match xDefinition /\v[^[:space:]();"'`,}][^[:space:]();}]*/ contained
syn match xClassDefinition /\v[^[:space:]();"'`,}][^[:space:]();}]*/ contained

syn match xCharacter /\v#\\.[^[:space:]();}]*/
syn match xEscape /\v\\%(x\x{2}|.|$)/ contained
syn region xRegexp start=+#/+ end=+/+ contains=xEscape
syn region xString start=/"/ end=/"/ contains=xEscape,@Spell
syn region xInterpolated start=/#"/ end=/"/ contains=xHole,xBrace,xEscape,@Spell
syn region xHole matchgroup=xDelimiter start=/{/ end=/}/ contained contains=@xCode
syn match xBrace /{{\|}}/ contained
syn match xComment /;.*/ contains=xTodo,@Spell
syn keyword xTodo TODO FIXME XXX contained

hi def link xClass Type
hi def link xPrivate Identifier
hi def link xConstruct Keyword
hi def link xBinder Keyword
hi def link xClassBinder Keyword
hi def link xNumber Number
hi def link xBoolean Boolean
hi def link xQuote Operator
hi def link xSymbol Constant
hi def link xOpen Delimiter
hi def link xClose Delimiter
hi def link xDelimiter Delimiter
hi def link xDefinition Function
hi def link xClassDefinition Type
hi def link xCharacter Character
hi def link xEscape SpecialChar
hi def link xBrace SpecialChar
hi def link xRegexp String
hi def link xString String
hi def link xInterpolated String
hi def link xComment Comment
hi def link xTodo Todo

let b:current_syntax = "xlang"

let &cpo = s:cpo_save
unlet s:cpo_save
