# * Completing a command line in an interactive zsh, for the tests
# Usage: zsh -f completion-test.zsh SCRIPT LINE
# Starts an interactive zsh on a pseudo-terminal (zsh/zpty), loads
# compinit and SCRIPT, types LINE and a TAB, and prints the matches the
# completion added, one per line.  compadd is wrapped so that every match
# is printed as it is added; markers frame what the widget prints, since
# the terminal output around it holds the prompt and redisplay.

# * Setup
zmodload zsh/zpty || exit 2
script=$1
line=$2
setup=$(mktemp) || exit 2
trap 'zpty -d shell 2>/dev/null; rm -f $setup' EXIT
cat >$setup <<'EOF'
PROMPT=
unsetopt zle_bracketed_paste 2>/dev/null
autoload -Uz compinit
compinit -u -D
bindkey '^I' complete-word
_mbork_test_begin() { print -r -- '<<begin>>' }
_mbork_test_end() { print -r -- '<<end>>' }
compprefuncs=(_mbork_test_begin)
comppostfuncs=(_mbork_test_end)
compadd() {
	# Calls that only compute matches (-O, -A, -D) add nothing: pass them on.
	if [[ ${@[1,(i)(-|--)]} == *-(O|A|D)\ * ]]; then
		builtin compadd "$@"
		return
	fi
	local -a hits
	builtin compadd -O hits "$@"
	(( $#hits )) && print -rl -- '<<hit>>'${^hits}
	builtin compadd "$@"
}
print -r -- '<<ready>>'
EOF

# * Driving the shell
zpty shell zsh -f -i
zpty -w shell "source ${(q)setup}; source ${(q)script}"
while zpty -r shell output; do
	[[ $output == *'<<ready>>'* ]] && break
done
zpty -w -n shell "$line"$'\t'
started=0
while zpty -r shell output; do
	output=${output%$'\r'}
	output=${output%$'\n'}
	output=${output%$'\r'}
	if [[ $output == *'<<begin>>'* ]]; then
		started=1
	elif [[ $output == *'<<end>>'* ]]; then
		break
	elif (( started )) && [[ $output == *'<<hit>>'* ]]; then
		print -r -- ${output#*'<<hit>>'}
	fi
done
