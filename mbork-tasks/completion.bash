# * Completion of mbork-tasks commands, for bash and zsh
# Enable it in ~/.bashrc with:
#
#   eval "$(mbork-tasks completion bash)"
#
# In ~/.zshrc, load bash's completion system first:
#
#   autoload -U +X bashcompinit && bashcompinit
#   eval "$(mbork-tasks completion bash)"
#
# Task IDs come from the headlines of the task files, read with sed, so
# that TAB never starts Emacs.

# * Finding the task files
# The same rule as the CLI's: the current directory when it holds the
# three files, else the root of the Git repository when it does, else
# tasks/ in the single *.local directory at that root (find's * matches a
# leading dot, so .local counts).
_mbork_tasks_has_files() {
	[[ -f $1/TODO.org && -f $1/BACKLOG.org && -f $1/CLOSED.org ]]
}

_mbork_tasks_dir() {
	if _mbork_tasks_has_files "$PWD"; then
		printf '%s\n' "$PWD"
		return
	fi
	local root found
	root=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
	if _mbork_tasks_has_files "$root"; then
		printf '%s\n' "$root"
		return
	fi
	found=$(find "$root" -mindepth 1 -maxdepth 1 -type d -name '*.local' -print)
	if [[ -n $found && $found != *$'\n'* && -d $found/tasks ]]; then
		printf '%s\n' "$found/tasks"
	fi
}

_mbork_tasks_ids() {
	local dir
	dir=$(_mbork_tasks_dir)
	[[ -n $dir ]] || return 0
	sed -nE 's/^\*\* [A-Z-]+ (\[#.\] )?(T[0-9]+).*/\2/p' \
		"$dir/TODO.org" "$dir/BACKLOG.org" "$dir/CLOSED.org" 2>/dev/null
}

# * Completing
_mbork_tasks_reply() {
	mapfile -t COMPREPLY < <(compgen "$@")
}

_mbork_tasks() {
	local cur=${COMP_WORDS[COMP_CWORD]}
	local prev=${COMP_WORDS[COMP_CWORD-1]}
	local commands='init add show body set-body set state promote demote status next
		wrap resume lint commit renumber completion help'
	if ((COMP_CWORD == 1)); then
		_mbork_tasks_reply -W "$commands" -- "$cur"
		return
	fi
	local position=$((COMP_CWORD - 1))
	case ${COMP_WORDS[1]} in
		init)
			_mbork_tasks_reply -d -- "$cur"
			;;
		add)
			case $prev in
				--body) _mbork_tasks_reply -f -- "$cur" ;;
				--priority) _mbork_tasks_reply -W 'A B C' -- "$cur" ;;
				--blocked-by) _mbork_tasks_reply -W "$(_mbork_tasks_ids)" -- "$cur" ;;
				--assignee | --effort | --sloc | --tags) COMPREPLY=() ;;
				*)
					_mbork_tasks_reply -W '--todo --priority --assignee --effort --sloc
						--blocked-by --tags --body' -- "$cur"
					;;
			esac
			;;
		show | body | promote | demote | resume | renumber)
			if ((position == 1)); then
				_mbork_tasks_reply -W "$(_mbork_tasks_ids)" -- "$cur"
			fi
			;;
		set-body | wrap)
			if ((position == 1)); then
				_mbork_tasks_reply -W "$(_mbork_tasks_ids)" -- "$cur"
			elif ((position == 2)); then
				_mbork_tasks_reply -f -- "$cur"
			fi
			;;
		set)
			if ((position == 1)); then
				_mbork_tasks_reply -W "$(_mbork_tasks_ids)" -- "$cur"
			elif ((position == 2)); then
				_mbork_tasks_reply -W 'title priority tags scheduled deadline ASSIGNEE
					Effort SLOC BLOCKED_BY' -- "$cur"
			fi
			;;
		state)
			if ((position == 1)); then
				_mbork_tasks_reply -W "$(_mbork_tasks_ids)" -- "$cur"
			elif ((position == 2)); then
				_mbork_tasks_reply -W 'TODO STARTED IN-REVIEW WAITING DONE CANCELED' -- "$cur"
			fi
			;;
		next)
			if [[ $prev != -n ]]; then
				_mbork_tasks_reply -W '-n' -- "$cur"
			fi
			;;
		completion)
			_mbork_tasks_reply -W 'bash' -- "$cur"
			;;
	esac
}

complete -F _mbork_tasks mbork-tasks
