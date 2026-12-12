#compdef mbork-tasks
# * Completion of mbork-tasks commands, for zsh
# Enable it in ~/.zshrc, after compinit, with:
#
#   eval "$(mbork-tasks completion zsh)"
#
# This file is a template: `mbork-tasks completion zsh' fills in its
# lists of commands, options, fields and states from the Elisp, so
# source that command's output, not this file.
# Task IDs come from the headlines of the task files, read with sed, so
# that TAB never starts Emacs.

# * Finding the task files
# The same rule as the CLI's: the current directory when it holds the
# three files, else the root of the Git repository when it does, else
# tasks/ in the single *.local directory at that root (the D qualifier
# lets * match a leading dot, so .local counts).
_mbork_tasks_files=({{FILES}})

_mbork_tasks_has_files() {
	local file
	for file in $_mbork_tasks_files; do
		[[ -f $1/$file ]] || return 1
	done
}

_mbork_tasks_dir() {
	if _mbork_tasks_has_files $PWD; then
		print -r -- $PWD
		return
	fi
	local root
	local -a found
	root=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
	if _mbork_tasks_has_files $root; then
		print -r -- $root
		return
	fi
	found=($root/*.local(N/D))
	if (( $#found == 1 )) && [[ -d $found[1]/tasks ]]; then
		print -r -- $found[1]/tasks
	fi
}

_mbork_tasks_task_ids() {
	local dir
	local id_re={{ID_RE}}
	local -a ids
	dir=$(_mbork_tasks_dir)
	[[ -n $dir ]] || return 1
	ids=(${(f)"$(sed -nE "s/^\*\* [A-Z-]+ (\[#.\] )?($id_re).*/\2/p" \
		$dir/$^_mbork_tasks_files 2>/dev/null)"})
	_wanted -V task-ids expl 'task ID' compadd -a ids
}

# * Completing
_mbork_tasks() {
	local curcontext=$curcontext
	local -a commands=({{COMMANDS_DESCRIBED}})
	local -a add_flags=({{ADD_FLAGS}})
	local -a add_valued=({{ADD_VALUED}})
	local -a set_fields=({{SET_FIELDS}})
	local -a states=({{STATES}})
	local -a priorities=({{PRIORITIES}})
	local -a init_options=({{INIT_OPTIONS}})
	local -a shells=({{SHELLS}})
	local -a specs
	local option
	if (( CURRENT == 2 )); then
		_describe -t commands 'mbork-tasks command' commands
		return
	fi
	# From here on, words[1] is the command, as _arguments expects.
	shift words
	(( CURRENT-- ))
	curcontext=${curcontext%:*:*}:mbork-tasks-$words[1]:
	case $words[1] in
		(init)
			for option in $init_options; do
				specs+=("$option:${option#--}: ")
			done
			_arguments $specs '1:task directory:_directories'
			;;
		(add)
			specs=($add_flags)
			for option in $add_valued; do
				case $option in
					(--priority) specs+=("$option:priority:($priorities)") ;;
					(--blocked-by) specs+=("$option:blocking task ID:_mbork_tasks_task_ids") ;;
					(--body) specs+=("$option:description file:_files") ;;
					(*) specs+=("$option:${option#--}: ") ;;
				esac
			done
			_arguments $specs '*:title: '
			;;
		(show | body | promote | demote | resume)
			_arguments '1:task ID:_mbork_tasks_task_ids'
			;;
		(renumber)
			_arguments '1:task ID:_mbork_tasks_task_ids' '2:new ID: '
			;;
		(set-body | wrap)
			_arguments '1:task ID:_mbork_tasks_task_ids' '2:file:_files'
			;;
		(set)
			_arguments '1:task ID:_mbork_tasks_task_ids' "2:field:($set_fields)" '3:value: '
			;;
		(state)
			_arguments '1:task ID:_mbork_tasks_task_ids' "2:state:($states)" '*:note: '
			;;
		(next)
			_arguments '-n:number of tasks: ' '1:assignee: '
			;;
		(completion)
			_arguments "1:shell:($shells)"
			;;
	esac
}

compdef _mbork_tasks mbork-tasks
