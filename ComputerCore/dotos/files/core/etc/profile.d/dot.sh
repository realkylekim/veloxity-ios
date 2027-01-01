export PAGER=less EDITOR=vim LESS=-R UV_LINK_MODE=copy PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=
[ -d "$HOME/.local/bin" ] && PATH="$HOME/.local/bin:$PATH"
if [ -n "$BASH_VERSION" ]; then PS1='\[\e[38;5;173m\]\W\[\e[0m\] › '; else PS1='\W › '; fi
