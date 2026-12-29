# ward — adopted fish completion for `we`.
#
# Yours now: `ward shell adopt fish we` wrote it, and nothing in ward
# rewrites it unless you ask for we again by name. Track it, edit it,
# keep it. When ward's own definition moves on, `ward doctor` says so —
# `ward shell diff fish we` shows what changed, and re-running the
# adopt command takes ward's version.

complete -c we -w 'ward edit'
